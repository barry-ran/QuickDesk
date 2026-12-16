package com.quickcoder.quickdesk_android

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import java.util.concurrent.Executors

/** Only user-selected SAF trees and the foreground Android clipboard. */
class TransferBridge(private val owner: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "quickdesk/transfer")
    private val worker = Executors.newSingleThreadExecutor()
    private val clipboard = owner.getSystemService(ClipboardManager::class.java)
    private var pending: MethodChannel.Result? = null
    private val maxImage = 4 * 1024 * 1024

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "chooseFolder" -> {
                    if (pending != null) {
                        result.error("BUSY", null, null)
                    } else {
                        pending = result
                        try {
                            owner.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), 7582)
                        } catch (_: Exception) {
                            pending = null
                            result.error("PICKER", null, null)
                        }
                    }
                }
                "readPng" -> {
                    val clip = clipboard?.primaryClip
                    val uri = if (clip != null && clip.itemCount > 0) clip.getItemAt(0).uri else null
                    if (uri == null || uri.scheme != "content") {
                        result.success(null)
                    } else {
                        run(result) {
                            val output = java.io.ByteArrayOutputStream()
                            requireNotNull(owner.contentResolver.openInputStream(uri)).use { input ->
                                val buffer = ByteArray(32768)
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    require(n + output.size() <= maxImage)
                                    output.write(buffer, 0, n)
                                }
                            }
                            output.toByteArray().also(::validatePng)
                        }
                    }
                }
                "copyPng" -> run(result) {
                    val bytes = call.arguments as ByteArray
                    validatePng(bytes)
                    val path = File(owner.cacheDir, "shared_images").apply { mkdirs() }
                    val file = File.createTempFile("image-", ".png", path)
                    file.writeBytes(bytes)
                    val uri = FileProvider.getUriForFile(owner, owner.packageName + ".images", file)
                    owner.runOnUiThread {
                        try {
                            if (!owner.hasWindowFocus() || clipboard == null) {
                                result.success(false)
                            } else {
                                clipboard.setPrimaryClip(ClipData.newUri(owner.contentResolver, "QuickDesk", uri))
                                result.success(true)
                            }
                        } catch (_: Exception) {
                            result.error("CLIPBOARD", null, null)
                        }
                    }
                    null // The foreground operation reports its own result.
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun validatePng(bytes: ByteArray) {
        require(bytes.size in 33..maxImage)
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        require(options.outMimeType == "image/png" && options.outWidth in 1..8192 &&
                options.outHeight in 1..8192 && options.outWidth.toLong() * options.outHeight <= 16777216)
    }

    private fun run(result: MethodChannel.Result, task: () -> Any?) {
        worker.execute {
            try {
                task()?.let { result.success(it) }
            } catch (_: Exception) {
                result.error("TRANSFER", null, null)
            }
        }
    }

    fun folderResult(request: Int, status: Int, data: Intent?): Boolean {
        if (request != 7582) return false
        val reply = pending ?: return true
        pending = null
        val tree = data?.data
        if (status != Activity.RESULT_OK || tree == null) reply.success(null)
        else run(reply) { makeArchive(tree) }
        return true
    }

    private fun makeArchive(tree: Uri): String {
        val resolver = owner.contentResolver
        val root = DocumentsContract.getTreeDocumentId(tree)
        fun checkName(name: String) {
            require(name.isNotBlank() && name != "." && name != ".." &&
                name.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() })
        }
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, root)
        val folder = requireNotNull(
            resolver.query(rootUri, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)
        ).use { cursor ->
            require(cursor.moveToFirst())
            cursor.getString(0).also(::checkName)
        }
        val archive = File.createTempFile("QuickDesk-", ".zip", owner.cacheDir)
        val seen = HashSet<String>()
        val fields = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
        var total = 0L
        val buffer = ByteArray(65536)
        try {
            ZipOutputStream(archive.outputStream().buffered()).use { zip ->
                fun add(id: String, parent: String, depth: Int) {
                    require(depth <= 32 && seen.size < 10000 && seen.add(id))
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
                    requireNotNull(resolver.query(children, fields, null, null, null)).use { rows ->
                        while (rows.moveToNext()) {
                            val child = rows.getString(0)
                            val name = rows.getString(1)
                            checkName(name)
                            val dir = rows.getString(2) == Document.MIME_TYPE_DIR
                            val path = parent + name + if (dir) "/" else ""
                            zip.putNextEntry(ZipEntry(path))
                            if (!dir) {
                                require(seen.size < 10000 && seen.add(child))
                                val uri = DocumentsContract.buildDocumentUriUsingTree(tree, child)
                                requireNotNull(resolver.openInputStream(uri)).use { input ->
                                    while (true) {
                                        check(!Thread.currentThread().isInterrupted)
                                        val n = input.read(buffer)
                                        if (n < 0) break
                                        total += n
                                        require(total <= 1024L * 1024 * 1024)
                                        zip.write(buffer, 0, n)
                                    }
                                }
                            }
                            zip.closeEntry()
                            if (dir) add(child, path, depth + 1)
                        }
                    }
                }
                // Preserve the selected directory even when completely empty.
                zip.putNextEntry(ZipEntry("$folder/"))
                zip.closeEntry()
                add(root, "$folder/", 0)
            }
            return archive.absolutePath
        } catch (error: Exception) {
            archive.delete()
            throw error
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pending?.success(null)
        pending = null
        worker.shutdownNow()
    }
}
