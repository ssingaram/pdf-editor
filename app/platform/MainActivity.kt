package sg.tsk.pdf_editor

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Receives PDFs from "Open with" (ACTION_VIEW) and "Share" (ACTION_SEND) and
// hands them to Flutter on the "pdf_editor/open" channel.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: Map<String, Any>? = null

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
                else -> result.notImplemented()
            }
        }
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
