package app.nearwire.nearwire

import android.content.Context
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

internal object AndroidReceiveFolder {
    private const val FLAGS =
        Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION

    private val delivery = Executors.newSingleThreadExecutor()

    private fun preferences(context: Context) =
        context.getSharedPreferences("nearwire-receive-folder", Context.MODE_PRIVATE)

    private fun selected(context: Context): Uri? =
        preferences(context).getString("uri", null)?.let(Uri::parse)

    private fun document(tree: Uri, id: String = DocumentsContract.getTreeDocumentId(tree)): Uri =
        DocumentsContract.buildDocumentUriUsingTree(tree, id)

    private data class Item(val name: String, val id: String, val directory: Boolean, val flags: Int)

    private val columns = arrayOf(
        Document.COLUMN_DISPLAY_NAME, Document.COLUMN_DOCUMENT_ID,
        Document.COLUMN_MIME_TYPE, Document.COLUMN_FLAGS
    )

    private fun item(cursor: Cursor) =
        Item(cursor.getString(0), cursor.getString(1), cursor.getString(2) == Document.MIME_TYPE_DIR, cursor.getInt(3))

    private fun read(context: Context, uri: Uri): Item =
        context.contentResolver.query(uri, columns, null, null, null).use { cursor ->
            check(cursor?.moveToFirst() == true) { "Android could not open this item." }
            item(cursor)
        }

    private fun list(context: Context, tree: Uri, id: String): List<Item> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        return context.contentResolver.query(children, columns, null, null, null).use { cursor ->
            check(cursor != null) { "Android could not list the receive folder." }
            buildList { while (cursor.moveToNext()) add(item(cursor)) }
        }
    }

    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        // Large copies use a separate worker from Android file sending.
        delivery.execute {
            try {
                val response = when (call.method) {
                    "receiveFolder" -> preferences(context).getString("name", null)
                    "receiveTarget" -> selected(context)?.let { tree ->
                        mapOf("tree" to tree.toString(), "label" to preferences(context).getString("name", "Receive folder"))
                    }
                    "clearReceiveFolder" -> {
                        val previous = selected(context)
                        check(preferences(context).edit().clear().commit()) { "Could not update the receive folder." }
                        previous?.let { release(context, it) }
                        null
                    }
                    else -> operate(context, call)
                }
                result.success(response)
            } catch (error: Exception) {
                result.error("receive_folder", error.message ?: "Android could not save to this folder.", null)
            }
        }
    }

    private fun operate(context: Context, call: MethodCall): Any? {
        val tree = Uri.parse(requireNotNull(call.argument<String>("tree")))
        val id = call.argument<String>("id") ?: DocumentsContract.getTreeDocumentId(tree)
        val parent = document(tree, id)
        if (call.method == "receiveChildren") {
            return list(context, tree, id).associate { it.name to it.directory }
        }
        val name = requireNotNull(call.argument<String>("name"))
        if (call.method == "receiveSubfolder") {
            val prior = list(context, tree, id).firstOrNull { it.name.equals(name, ignoreCase = true) }
            if (prior != null) {
                check(prior.directory) { "The folder name is in use." }
                return prior.id
            }
            return DocumentsContract.getDocumentId(
                createExact(context, parent, Document.MIME_TYPE_DIR, name)
            )
        }
        check(call.method == "receiveFile")
        val source = File(requireNotNull(call.argument<String>("source"))).canonicalFile
        val inbox = File(context.filesDir, "Received").canonicalFile
        check(source.path.startsWith(inbox.path + File.separator) && source.isFile) {
            "The received file is unavailable."
        }
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(File(name).extension.lowercase())
            ?: "application/octet-stream"
        if (call.argument<Boolean>("replace") == true) {
            val prior = list(context, tree, id).firstOrNull { it.name.equals(name, ignoreCase = true) }
            check(prior != null && !prior.directory && prior.flags and Document.FLAG_SUPPORTS_RENAME != 0) {
                "The file cannot be replaced."
            }
            replace(context, parent, document(tree, prior.id), source, prior.name)
        } else {
            writeNew(context, parent, source, type, name)
        }
        return null
    }

    private fun createExact(context: Context, parent: Uri, type: String, name: String): Uri {
        val resolver = context.contentResolver
        val target = DocumentsContract.createDocument(resolver, parent, type, name)
            ?: error("Android could not create $name.")
        try {
            check(read(context, target).name == name) { "Android changed the name $name." }
            return target
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, target) }
            throw error
        }
    }

    private fun copy(context: Context, source: File, target: Uri) {
        val output = context.contentResolver.openOutputStream(target)
            ?: error("Android could not save ${source.name}.")
        output.use { destination ->
            source.inputStream().use { input -> input.copyTo(destination, 256 * 1024) }
        }
    }

    private fun writeNew(context: Context, parent: Uri, source: File, type: String, name: String) {
        val resolver = context.contentResolver
        var target = createExact(context, parent, "application/octet-stream", ".nearwire-pending-${UUID.randomUUID()}")
        try {
            val canRename = read(context, target).flags and Document.FLAG_SUPPORTS_RENAME != 0
            if (canRename) {
                copy(context, source, target)
                target = DocumentsContract.renameDocument(resolver, target, name)
                    ?: error("Android could not save $name.")
                check(read(context, target).name == name) { "Android changed the name $name." }
            } else {
                DocumentsContract.deleteDocument(resolver, target)
                target = createExact(context, parent, type, name)
                copy(context, source, target)
            }
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, target) }
            throw error
        }
    }

    private fun replace(context: Context, parent: Uri, prior: Uri, source: File, name: String) {
        val resolver = context.contentResolver
        val pending = createExact(context, parent, "application/octet-stream", "Nearwire pending ${UUID.randomUUID()}")
        var backup: Uri? = null
        var current = pending
        try {
            copy(context, source, pending)
            val moved = DocumentsContract.renameDocument(resolver, prior, "Nearwire backup ${UUID.randomUUID()}")
                ?: error("Android could not replace $name.")
            backup = moved
            current = DocumentsContract.renameDocument(resolver, pending, name)
                ?: error("Android could not save $name.")
            check(read(context, current).name == name) { "Android changed the name $name." }
        } catch (error: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, current) }
            backup?.let { runCatching { DocumentsContract.renameDocument(resolver, it, name) } }
            throw error
        }
        backup?.let { runCatching { DocumentsContract.deleteDocument(resolver, it) } }
    }

    fun choose(context: Context, tree: Uri, flags: Int, remember: Boolean): Map<String, String> {
        val resolver = context.contentResolver
        check(flags and FLAGS == FLAGS) { "Allow Nearwire to write to the selected folder." }
        val folder = read(context, document(tree))
        check(folder.directory && folder.flags and Document.FLAG_DIR_SUPPORTS_CREATE != 0) {
            "Choose a folder that allows files to be saved."
        }
        if (remember) {
            val previous = selected(context)
            resolver.takePersistableUriPermission(tree, FLAGS)
            val saved = preferences(context).edit().putString("uri", tree.toString()).putString("name", folder.name).commit()
            if (!saved) {
                if (previous != tree) release(context, tree)
                error("Could not remember the selected folder.")
            }
            if (previous != null && previous != tree) release(context, previous)
        }
        return mapOf("tree" to tree.toString(), "label" to folder.name)
    }

    private fun release(context: Context, tree: Uri) {
        runCatching { context.contentResolver.releasePersistableUriPermission(tree, FLAGS) }
    }
}
