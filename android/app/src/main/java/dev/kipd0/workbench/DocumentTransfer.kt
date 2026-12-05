package dev.kipd0.workbench

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import org.json.JSONArray
import java.util.UUID

internal class DocumentTransfer(private val resolver: ContentResolver, private val backend: TermuxBackend) {
    private data class Document(val uri: Uri, val name: String, val mime: String)
    private val columns = arrayOf(Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE, Doc.COLUMN_DOCUMENT_ID)

    private fun document(uri: Uri): Document =
        resolver.query(uri, columns.copyOfRange(0, 2), null, null, null)?.use {
            require(it.moveToFirst()) { "Document is unavailable." }
            Document(uri, it.getString(0), it.getString(1) ?: "application/octet-stream")
        } ?: error("Document is unavailable.")

    private fun childPath(parent: String, name: String): String {
        require(name.isNotBlank() && name != "." && name != ".." && !name.startsWith(".kipd0-") &&
            name.none { it in "/\\*?[]" || it.isISOControl() }) { "Unsupported document name." }
        return if (parent.isEmpty()) name else "$parent/$name"
    }

    private fun staged(parent: String, name: String, write: (String) -> Unit) {
        val target = childPath(parent, name)
        val temporary = if (parent.isEmpty()) ".kipd0-import-${UUID.randomUUID()}"
            else "$parent/.kipd0-import-${UUID.randomUUID()}"
        try {
            write(temporary)
            backend.rename(temporary, target)
        } finally {
            backend.cleanupTransfer(temporary)
        }
    }

    fun importFile(uri: Uri, parent: String) {
        val file = document(uri)
        staged(parent, file.name) { path ->
            resolver.openInputStream(uri)?.use { backend.upload(path, it) }
                ?: error("Cannot read ${file.name}.")
        }
    }

    fun importTree(tree: Uri, parent: String) {
        val root = document(Docs.buildDocumentUriUsingTree(tree, Docs.getTreeDocumentId(tree)))
        fun copy(item: Document, path: String, depth: Int) {
            require(depth <= 64) { "Folder nesting exceeds the transfer limit." }
            if (item.mime != Doc.MIME_TYPE_DIR) {
                resolver.openInputStream(item.uri)?.use { backend.upload(path, it) }
                    ?: error("Cannot read ${item.name}.")
                return
            }
            backend.create(path, true)
            val children = Docs.buildChildDocumentsUriUsingTree(tree, Docs.getDocumentId(item.uri))
            resolver.query(children, columns, null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    val child = Document(Docs.buildDocumentUriUsingTree(tree, cursor.getString(2)),
                        cursor.getString(0), cursor.getString(1) ?: "application/octet-stream")
                    copy(child, childPath(path, child.name), depth + 1)
                }
            } ?: error("Cannot list ${item.name}.")
        }
        staged(parent, root.name) { copy(root, it, 0) }
    }

    fun export(path: String, tree: Uri) {
        require(path.isNotEmpty() && !path.startsWith(".kipd0-trash")) { "Select a project, folder or file." }
        val root = Docs.buildDocumentUriUsingTree(tree, Docs.getTreeDocumentId(tree))
        fun copy(source: String, parent: Uri, folder: Boolean, depth: Int) {
            require(depth <= 64) { "Folder nesting exceeds the transfer limit." }
            val name = source.substringAfterLast('/')
            val mime = if (folder) Doc.MIME_TYPE_DIR else
                android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
                    ?: "application/octet-stream"
            val target = Docs.createDocument(resolver, parent, mime, name) ?: error("Cannot create $name.")
            try {
                if (folder) {
                    val children: JSONArray = backend.list(source)
                    for (index in 0 until children.length()) {
                        val child = children.getJSONObject(index)
                        copy("$source/${child.getString("name")}", target, child.getBoolean("folder"), depth + 1)
                    }
                } else {
                    resolver.openOutputStream(target, "w")?.use { backend.download(source, it) }
                        ?: error("Cannot write $name.")
                }
            } catch (e: Exception) {
                try { Docs.deleteDocument(resolver, target) } catch (_: Exception) {}
                throw e
            }
        }
        val parent = path.substringBeforeLast('/', "")
        val entries = backend.list(parent)
        val item = (0 until entries.length()).map { entries.getJSONObject(it) }
            .firstOrNull { it.getString("name") == path.substringAfterLast('/') }
            ?: error("Item is no longer available.")
        copy(path, root, item.getBoolean("folder"), 0)
    }
}
