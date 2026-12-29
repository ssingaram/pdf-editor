package sg.tsk.pdf_editor

import android.app.Activity
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

// Receives PDFs from "Open with" (ACTION_VIEW) and "Share" (ACTION_SEND) and
// hands them to Flutter on the "pdf_editor/open" channel. Also opens and saves
// documents through the system document picker, so files in Google Drive,
// OneDrive, Dropbox and other cloud apps can be edited where they are.
//
// Cloud files are downloaded while they are read, so all reading and writing
// happens on background threads (Android closes apps whose main thread waits),
// piece by piece through a temporary file (a large PDF doesn't fit in the
// memory Android gives this side of the app).
class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newCachedThreadPool()
    private var channel: MethodChannel? = null

    // files handed to the app: kept until Flutter asks for them the first time
    private var asked = false
    private var loading = 0
    private var pending: Map<String, Any?>? = null
    private var waiting: MethodChannel.Result? = null

    private var pickResult: MethodChannel.Result? = null
    private var createPath: String? = null
    @Volatile private var reading: CancellationSignal? = null

    companion object {
        const val OPEN_DOC = 4101
        const val CREATE_DOC = 4102
        val OPEN_TYPES = arrayOf("application/pdf", "application/epub+zip", "application/x-mobipocket-ebook", "application/vnd.amazon.ebook",
            "application/vnd.amazon.mobi8-ebook", "application/x-fictionbook+xml", "application/x-fictionbook", "application/x-cbz", "application/x-cbr",
            "application/vnd.comicbook+zip", "application/vnd.comicbook-rar", "image/vnd.djvu", "image/x-djvu", "application/vnd.rar", "application/x-rar-compressed", "application/x-7z-compressed", "application/zip", "application/octet-stream", "text/plain", "text/html", "text/xml", "application/xml")
    }

    private class Problem(message: String, val code: String = "read") : Exception(message)

    override fun onCreate(savedInstanceState: Bundle?) {
        createPath = savedInstanceState?.getString("createPath")
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString("createPath", createPath)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pdf_editor/open")
        channel = ch
        work.execute { cleanUp() }
        incoming(uriOf(intent))
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPending" -> {
                    asked = true
                    if (loading > 0) waiting = result
                    else { result.success(pending); pending = null }
                }
                "saveToUri" -> {
                    val uri = call.argument<String>("uri")
                    val path = call.argument<String>("path")
                    if (uri == null || path == null) result.success(false)
                    else work.execute {
                        val ok = writeUri(Uri.parse(uri), File(path))
                        main.post { result.success(ok) }
                    }
                }
                "openDocument" -> {
                    pickResult?.success(null)
                    pickResult = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        // e-books often have no type of their own, so let the picker show those files too
                        type = "*/*"
                        putExtra(Intent.EXTRA_MIME_TYPES, OPEN_TYPES)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    start(i, OPEN_DOC)
                }
                "createDocument" -> {
                    pickResult?.success(null)
                    pickResult = result
                    createPath = call.argument<String>("path")
                    val i = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = call.argument<String>("mime") ?: "application/pdf"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "document.pdf")
                    }
                    start(i, CREATE_DOC)
                }
                "readUri" -> {
                    val uri = call.argument<String>("uri")
                    if (uri == null) result.success(null) else fetch(Uri.parse(uri), result)
                }
                "cancelRead" -> { reading?.cancel(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(i: Intent, code: Int) {
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(i, code)
        } catch (e: Exception) {
            val r = pickResult
            pickResult = null
            r?.error("nopicker", e.message, null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != OPEN_DOC && requestCode != CREATE_DOC) return
        // null when Android closed the app to free memory while the picker was open
        val r = pickResult
        pickResult = null
        val from = createPath
        if (requestCode == CREATE_DOC) createPath = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { r?.success(null); return }
        if (requestCode == OPEN_DOC) {
            keep(uri)
            if (r != null) fetch(uri, r) else incoming(uri)
        } else {
            work.execute {
                keep(uri)
                val ok = from != null && writeUri(uri, File(from))
                val name = nameOf(uri)
                main.post {
                    if (ok) r?.success(mapOf("uri" to uri.toString(), "name" to name))
                    else r?.error("write", "The file couldn\u2019t be saved there. Check the internet connection and try again", null)
                }
            }
        }
    }

    // ---- reading ----

    private fun fetch(uri: Uri, result: MethodChannel.Result) {
        work.execute {
            try {
                val m = copyIn(uri)
                main.post { result.success(m) }
            } catch (e: Problem) {
                main.post { result.error(e.code, e.message, null) }
            }
        }
    }

    // a file handed to the app by another one
    private fun incoming(uri: Uri?) {
        if (uri == null) return
        loading++
        work.execute {
            val m: Map<String, Any?>? = try { copyIn(uri) } catch (e: Problem) { if (e.code == "cancelled") null else mapOf("error" to e.message) }
            main.post {
                loading--
                val w = waiting
                if (w != null) { waiting = null; w.success(m) }
                else if (!asked) pending = m
                else if (m != null) channel?.invokeMethod("openFile", m)
            }
        }
    }

    // Copies the document to a temporary file, which Flutter reads and deletes.
    private fun copyIn(uri: Uri): Map<String, Any?> {
        val signal = CancellationSignal()
        reading = signal
        var out: File? = null
        try {
            val (name, size) = infoOf(uri)
            val dir = File(cacheDir, "open").apply { mkdirs() }
            val file = File.createTempFile("doc", ".pdf", dir)
            out = file
            val fd = contentResolver.openAssetFileDescriptor(uri, "r", signal) ?: throw Problem("The app this file is in didn\u2019t hand it over")
            var done = 0L
            fd.use {
                it.createInputStream().use { input ->
                    file.outputStream().use { o ->
                        val buf = ByteArray(256 * 1024)
                        var told = 0L
                        while (true) {
                            signal.throwIfCanceled()
                            val n = input.read(buf)
                            if (n < 0) break
                            o.write(buf, 0, n)
                            done += n
                            val now = System.currentTimeMillis()
                            if (now - told > 200) {
                                told = now
                                val d = done
                                main.post { channel?.invokeMethod("progress", mapOf("done" to d, "total" to size)) }
                            }
                        }
                    }
                }
            }
            if (done == 0L) throw Problem("This file is empty, or its cloud app couldn\u2019t download it")
            return mapOf("name" to name, "path" to file.path, "uri" to uri.toString())
        } catch (e: Throwable) {
            out?.delete()
            if (signal.isCanceled) throw Problem("Cancelled", "cancelled")
            throw when (e) {
                is Problem -> e
                is SecurityException -> Problem("The app no longer has access to this file. Open it again with the Open button")
                is java.io.FileNotFoundException -> Problem("The file isn\u2019t there any more, or it needs an internet connection to download")
                else -> Problem("The file couldn\u2019t be downloaded. Check the internet connection and try again")
            }
        } finally {
            if (reading === signal) reading = null
        }
    }

    // files left behind if the app was closed half-way
    private fun cleanUp() {
        val old = System.currentTimeMillis() - 24 * 3600 * 1000L
        for (d in listOf("open", "save")) File(cacheDir, d).listFiles()?.forEach { if (it.lastModified() < old) it.delete() }
    }

    // keep access after restarts (so recent cloud files reopen and save in place)
    private fun keep(uri: Uri) {
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        } catch (_: Exception) {
            try { contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch (_: Exception) {}
        }
    }

    private fun Cursor.col(name: String): Int? = getColumnIndex(name).takeIf { it >= 0 && !isNull(it) }

    private fun infoOf(uri: Uri): Pair<String, Long> {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "document.pdf"
        var size = 0L
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    c.col(OpenableColumns.DISPLAY_NAME)?.let { name = c.getString(it) }
                    c.col(OpenableColumns.SIZE)?.let { size = c.getLong(it) }
                }
            }
        } catch (_: Exception) {}
        val type = try { contentResolver.getType(uri) } catch (_: Exception) { null }
        if (type == "application/pdf" && !name.lowercase().endsWith(".pdf") || !name.contains('.')) name += if (type == "application/epub+zip") ".epub" else ".pdf"
        return Pair(name, size)
    }

    private fun nameOf(uri: Uri): String {
        var name = "document"
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.col(OpenableColumns.DISPLAY_NAME)?.let { name = c.getString(it) }
            }
        } catch (_: Exception) {}
        return name
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        incoming(uriOf(intent))
    }

    private fun uriOf(i: Intent?): Uri? = when (i?.action) {
        Intent.ACTION_VIEW -> i.data
        Intent.ACTION_SEND ->
            if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else @Suppress("DEPRECATION") (i.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri)
        else -> null
    }

    // ---- writing ----

    private fun writeUri(uri: Uri, from: File): Boolean {
        // "t" empties the file first; some cloud apps only know one of the two spellings
        for (mode in listOf("wt", "rwt")) {
            try {
                val out = contentResolver.openOutputStream(uri, mode) ?: continue
                out.use { o -> from.inputStream().use { it.copyTo(o, 256 * 1024) } }
                return true
            } catch (_: Throwable) {
            }
        }
        return false
    }
}
