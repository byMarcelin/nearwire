package app.nearwire.nearwire

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import android.view.WindowManager
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.InputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val storage = Executors.newSingleThreadExecutor()
    private val streams = mutableMapOf<Int, InputStream>()
    private var nextStreamId = 0
    private var pendingPicker: Pick? = null

    private data class Pick(
        val method: String,
        val result: MethodChannel.Result,
        val source: String?
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nearwire/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "deviceName" -> result.success(Build.MODEL)
                    "keepAwake" -> {
                        if (call.argument<Boolean>("enabled") == true) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        }
                        result.success(null)
                    }
                    "pickFiles", "pickFolder", "export" -> openPicker(call, result)
                    "openRead", "read", "closeRead" -> work(result) { read(call) }
                    else -> result.notImplemented()
                }
            }
    }

    private fun openPicker(call: MethodCall, result: MethodChannel.Result) {
        if (pendingPicker != null) {
            result.error("picker_busy", "Finish the open file picker first.", null)
            return
        }
        val intent = if (call.method == "pickFiles") {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
        }
        try {
            pendingPicker = Pick(call.method, result, call.argument("source"))
            startActivityForResult(intent, PICK_REQUEST)
        } catch (_: Exception) {
            pendingPicker = null
            result.error("picker", "The Android file picker could not open.", null)
        }
    }

    @Deprecated("FlutterActivity handles activity results through this callback.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_REQUEST) return
        val pick = pendingPicker ?: return
        pendingPicker = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            pick.result.success(null)
            return
        }
        work(pick.result) {
            when (pick.method) {
                "pickFiles" -> {
                    val clip = data.clipData
                    val uris = if (clip != null) {
                        (0 until clip.itemCount).map { clip.getItemAt(it).uri }
                    } else {
                        listOfNotNull(data.data)
                    }
                    require(uris.size <= MAX_ENTRIES) { "Choose up to 10,000 files." }
                    uris.distinct().map { describe(it) }
                }
                "pickFolder" -> readTree(requireNotNull(data.data))
                else -> {
                    export(File(requireNotNull(pick.source)), requireNotNull(data.data))
                    true
                }
            }
        }
    }

    private fun describe(uri: Uri): Map<String, Any> {
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        contentResolver.query(uri, columns, null, null, null).use { cursor ->
            check(cursor != null && cursor.moveToFirst()) { "Android could not read the selected file." }
            val name = cursor.getString(0) ?: error("A selected file has no name.")
            return item(name, uri, if (cursor.isNull(1)) null else cursor.getLong(1), false)
        }
    }

    private fun item(path: String, uri: Uri, size: Long?, directory: Boolean): Map<String, Any> {
        val bytes = if (directory) 0L else size?.takeIf { it >= 0 }
            ?: contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize }?.takeIf { it >= 0 }
            ?: error("Android could not determine the size of ${path.substringAfterLast('/')}.")
        return mapOf("path" to path, "uri" to uri.toString(), "size" to bytes, "directory" to directory)
    }

    private fun readTree(tree: Uri): List<Map<String, Any>> {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        val rootName = contentResolver.query(root, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)
            .use { cursor -> if (cursor?.moveToFirst() == true) cursor.getString(0) else null }
            ?: error("Android could not open this folder.")
        val entries = mutableListOf(item(rootName, root, 0, true))
        val visited = mutableSetOf(rootId)
        val folders = ArrayDeque<Triple<String, String, Int>>()
        folders.add(Triple(rootId, rootName, 1))
        val projection = arrayOf(
            Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE
        )
        while (folders.isNotEmpty()) {
            val (parentId, parentPath, depth) = folders.removeFirst()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parentId)
            contentResolver.query(children, projection, null, null, null).use { cursor ->
                check(cursor != null) { "Android could not list the selected folder." }
                while (cursor.moveToNext()) {
                    check(entries.size < MAX_ENTRIES && depth < 64) { "This folder contains too many items or levels." }
                    val id = cursor.getString(0) ?: error("A folder item could not be opened.")
                    val name = cursor.getString(1) ?: error("A folder item has no name.")
                    val uri = DocumentsContract.buildDocumentUriUsingTree(tree, id)
                    val path = "$parentPath/$name"
                    val directory = cursor.getString(2) == Document.MIME_TYPE_DIR
                    entries.add(item(path, uri, if (cursor.isNull(3)) null else cursor.getLong(3), directory))
                    if (directory) {
                        check(visited.add(id)) { "The folder contains a repeated directory." }
                        folders.add(Triple(id, path, depth + 1))
                    }
                }
            }
        }
        return entries
    }

    private fun read(call: MethodCall): Any? = when (call.method) {
        "openRead" -> {
            val uri = Uri.parse(requireNotNull(call.argument<String>("uri")))
            check(uri.scheme == "content") { "Choose a file from the Android picker." }
            val input = contentResolver.openInputStream(uri) ?: error("Android could not open this file.")
            (++nextStreamId).also { streams[it] = input }
        }
        "read" -> {
            val stream = streams[call.argument<Int>("id")] ?: error("This file is closed.")
            val buffer = ByteArray(512 * 1024)
            val count = stream.read(buffer)
            if (count < 0) null else if (count == buffer.size) buffer else buffer.copyOf(count)
        }
        else -> {
            streams.remove(call.argument<Int>("id"))?.close()
            null
        }
    }

    private fun export(source: File, tree: Uri) {
        val receivedRoot = File(filesDir, "Received").canonicalFile
        val directory = source.canonicalFile
        check(directory.parentFile == receivedRoot && directory.isDirectory) { "This transfer is no longer available." }
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val target = DocumentsContract.createDocument(contentResolver, parent, Document.MIME_TYPE_DIR, directory.name)
            ?: error("Android could not create the destination folder.")
        try {
            copyChildren(directory, target)
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(contentResolver, target) }
            throw error
        }
    }

    private fun copyChildren(source: File, parent: Uri) {
        for (child in source.listFiles() ?: error("Android could not open the received folder.")) {
            val type = if (child.isDirectory) Document.MIME_TYPE_DIR
                else MimeTypeMap.getSingleton().getMimeTypeFromExtension(child.extension.lowercase())
                    ?: "application/octet-stream"
            val target = DocumentsContract.createDocument(contentResolver, parent, type, child.name)
                ?: error("Android could not create ${child.name}.")
            if (child.isDirectory) {
                copyChildren(child, target)
            } else {
                val output = contentResolver.openOutputStream(target) ?: error("Android could not save ${child.name}.")
                output.use { destination ->
                    child.inputStream().use { input -> input.copyTo(destination, 256 * 1024) }
                }
            }
        }
    }

    private fun work(result: MethodChannel.Result, operation: () -> Any?) {
        storage.execute {
            try {
                result.success(operation())
            } catch (error: Exception) {
                result.error("storage", error.message ?: "Android could not access the selected files.", null)
            }
        }
    }

    override fun onDestroy() {
        storage.execute {
            streams.values.forEach { stream -> runCatching { stream.close() } }
            streams.clear()
        }
        storage.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val PICK_REQUEST = 774
        private const val MAX_ENTRIES = 10_000
    }
}
