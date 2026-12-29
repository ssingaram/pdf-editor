package sg.tsk.pdf_editor

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Receives PDFs from "Open with" (ACTION_VIEW) and "Share" (ACTION_SEND) and
// hands them to Flutter on the "pdf_editor/open" channel. Also opens and saves
// documents through the system document picker, so files in Google Drive,
// OneDrive, Dropbox and other cloud apps can be edited where they are.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: Map<String, Any>? = null
    private var pickResult: MethodChannel.Result? = null
    private var createBytes: ByteArray? = null

    companion object {
        const val OPEN_DOC = 4101
        const val CREATE_DOC = 4102
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pdf_editor/open")
        channel = ch
        pending = readIntent(intent)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPending" -> { result.success(pending); pending = null }
                "saveToUri" -> {
                    val uri = call.argument<String>("uri")
                    val bytes = call.argument<ByteArray>("bytes")
                    result.success(if (uri != null && bytes != null) writeUri(Uri.parse(uri), bytes) else false)
                }
                "openDocument" -> {
                    pickResult?.success(null)
                    pickResult = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/pdf"
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    try { startActivityForResult(i, OPEN_DOC) } catch (e: Exception) { pickResult = null; result.error("nopicker", e.message, null) }
                }
                "createDocument" -> {
                    pickResult?.success(null)
                    pickResult = result
                    createBytes = call.argument<ByteArray>("bytes")
                    val i = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/pdf"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "document.pdf")
                    }
                    try { startActivityForResult(i, CREATE_DOC) } catch (e: Exception) { pickResult = null; result.error("nopicker", e.message, null) }
                }
                "readUri" -> {
                    val uri = call.argument<String>("uri")
                    result.success(if (uri == null) null else readUri(Uri.parse(uri)))
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != OPEN_DOC && requestCode != CREATE_DOC) return
        val r = pickResult ?: return
        pickResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { r.success(null); return }
        keep(uri)
        if (requestCode == OPEN_DOC) {
            r.success(readUri(uri))
        } else {
            val ok = createBytes?.let { writeUri(uri, it) } ?: false
            createBytes = null
            r.success(if (ok) mapOf("uri" to uri.toString(), "name" to nameOf(uri)) else null)
        }
    }

    // keep access after restarts (so recent cloud files reopen and save in place)
    private fun keep(uri: Uri) {
        try {
            contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        } catch (_: Exception) {
            try { contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch (_: Exception) {}
        }
    }

    private fun nameOf(uri: Uri): String {
        var name = uri.lastPathSegment?.substringAfterLast('/') ?: "document.pdf"
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0)?.let { name = it }
            }
        } catch (_: Exception) {}
        if (!name.lowercase().endsWith(".pdf")) name += ".pdf"
        return name
    }

    private fun readUri(uri: Uri): Map<String, Any>? = try {
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
        if (bytes == null) null else mapOf("name" to nameOf(uri), "bytes" to bytes, "uri" to uri.toString(), "provider" to (uri.authority ?: ""))
    } catch (e: Exception) {
        null
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val file = readIntent(intent) ?: return
        channel?.invokeMethod("openFile", file)
    }

    private fun readIntent(i: Intent?): Map<String, Any>? {
        if (i == null) return null
        val uri: Uri? = when (i.action) {
            Intent.ACTION_VIEW -> i.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= 33) i.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                else @Suppress("DEPRECATION") i.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            else -> null
        }
        if (uri == null) return null
        return try {
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return null
            var name = uri.lastPathSegment?.substringAfterLast('/') ?: "document.pdf"
            try {
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                    if (c.moveToFirst()) c.getString(0)?.let { name = it }
                }
            } catch (_: Exception) {}
            if (!name.lowercase().endsWith(".pdf")) name += ".pdf"
            mapOf("name" to name, "bytes" to bytes, "uri" to uri.toString())
        } catch (e: Exception) {
            null
        }
    }

    private fun writeUri(uri: Uri, bytes: ByteArray): Boolean = try {
        contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) } != null
    } catch (e: Exception) {
        false
    }
}
