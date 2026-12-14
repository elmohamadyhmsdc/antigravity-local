package com.antigravity.antigravity_mobile

import android.app.Activity
import android.content.ContentUris
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Trash, permanent-delete, and batch MediaStore file-size queries over `antigravity/media_delete`. */
class MediaDeleteBridge(private val activity: Activity) {
    companion object {
        private const val REQUEST_CODE_TRASH = 18848
        private const val REQUEST_CODE_DELETE = 18849
        private const val QUERY_CHUNK_SIZE = 400
    }

    private data class PendingDelete(
        val ids: List<String>,
        val result: MethodChannel.Result,
        val requestCode: Int,
    )

    private val resolver = activity.applicationContext.contentResolver
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pending: PendingDelete? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "trashMedia" -> handleDeleteRequest(call, result, permanent = false)
            "deleteMediaPermanently" -> handleDeleteRequest(call, result, permanent = true)
            "queryMediaSizes" -> handleQueryMediaSizes(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleDeleteRequest(
        call: MethodCall,
        result: MethodChannel.Result,
        permanent: Boolean,
    ) {
        val ids = call.argument<List<String>>("ids")
        val kinds = call.argument<List<String>>("kinds")
        if (ids == null || kinds == null || ids.size != kinds.size) {
            result.error("invalid_args", "ids and kinds lists of equal length are required.", null)
            return
        }
        if (ids.isEmpty()) {
            result.success(mapOf("deletedIds" to emptyList<String>(), "cancelled" to false))
            return
        }
        if (pending != null) {
            result.error("delete_busy", "A media delete confirmation is already active.", null)
            return
        }
        val uris = try {
            buildUris(ids, kinds)
        } catch (e: Exception) {
            result.error("invalid_args", e.message, null)
            return
        }
        if (!permanent && Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            result.error(
                "trash_unsupported",
                "Moving media to Trash requires Android 11 or newer. Use permanent delete instead.",
                null,
            )
            return
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val requestCode = if (permanent) REQUEST_CODE_DELETE else REQUEST_CODE_TRASH
            val request = PendingDelete(ids = ids, result = result, requestCode = requestCode)
            pending = request
            worker.execute {
                try {
                    val pendingIntent = if (permanent) {
                        MediaStore.createDeleteRequest(resolver, uris)
                    } else {
                        MediaStore.createTrashRequest(resolver, uris, true)
                    }
                    main.post {
                        if (pending !== request) return@post
                        if (activity.isFinishing || activity.isDestroyed) {
                            pending = null
                            request.result.success(
                                mapOf("deletedIds" to emptyList<String>(), "cancelled" to true),
                            )
                            return@post
                        }
                        try {
                            activity.startIntentSenderForResult(
                                pendingIntent.intentSender,
                                requestCode,
                                null,
                                0,
                                0,
                                0,
                            )
                        } catch (e: Exception) {
                            if (pending === request) {
                                pending = null
                                request.result.error(
                                    "delete_failed",
                                    e.message ?: "Could not show Android delete confirmation.",
                                    null,
                                )
                            }
                        }
                    }
                } catch (e: Exception) {
                    main.post {
                        if (pending === request) {
                            pending = null
                            request.result.error(
                                "delete_failed",
                                e.message ?: "Could not prepare media delete request.",
                                null,
                            )
                        }
                    }
                }
            }
            return
        }

        worker.execute {
            val deletedIds = ArrayList<String>(ids.size)
            for (i in ids.indices) {
                try {
                    if (resolver.delete(uris[i], null, null) > 0) {
                        deletedIds.add(ids[i])
                    }
                } catch (_: SecurityException) {
                    // Best-effort on pre-Android 11 devices; skip denied items.
                } catch (_: Exception) {
                    // Skip missing or already removed items.
                }
            }
            main.post {
                result.success(mapOf("deletedIds" to deletedIds, "cancelled" to false))
            }
        }
    }

    private fun handleQueryMediaSizes(call: MethodCall, result: MethodChannel.Result) {
        val ids = call.argument<List<String>>("ids")
        val kinds = call.argument<List<String>>("kinds")
        if (ids == null || kinds == null || ids.size != kinds.size) {
            result.error("invalid_args", "ids and kinds lists of equal length are required.", null)
            return
        }
        if (ids.isEmpty()) {
            result.success(emptyMap<String, Long>())
            return
        }
        worker.execute {
            val photoIds = ArrayList<Long>()
            val videoIds = ArrayList<Long>()
            for (i in ids.indices) {
                val numericId = ids[i].toLongOrNull() ?: continue
                if (numericId <= 0) continue
                when (kinds[i]) {
                    "video" -> videoIds.add(numericId)
                    else -> photoIds.add(numericId)
                }
            }
            val sizes = HashMap<String, Long>(photoIds.size + videoIds.size)
            try {
                if (photoIds.isNotEmpty()) {
                    queryCollectionSizes(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, photoIds, sizes)
                }
                if (videoIds.isNotEmpty()) {
                    queryCollectionSizes(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, videoIds, sizes)
                }
                main.post { result.success(sizes) }
            } catch (e: Exception) {
                main.post {
                    result.error("query_sizes_failed", e.message ?: "Could not query media sizes.", null)
                }
            }
        }
    }

    private fun queryCollectionSizes(
        collection: Uri,
        ids: List<Long>,
        out: MutableMap<String, Long>,
    ) {
        val projection = arrayOf(
            MediaStore.MediaColumns._ID,
            MediaStore.MediaColumns.SIZE,
        )
        for (start in ids.indices step QUERY_CHUNK_SIZE) {
            val end = minOf(start + QUERY_CHUNK_SIZE, ids.size)
            val chunk = ids.subList(start, end)
            val placeholders = chunk.joinToString(",") { "?" }
            val selection = "${MediaStore.MediaColumns._ID} IN ($placeholders)"
            val selectionArgs = chunk.map { it.toString() }.toTypedArray()
            resolver.query(collection, projection, selection, selectionArgs, null)?.use { cursor ->
                val idCol = cursor.getColumnIndex(MediaStore.MediaColumns._ID)
                val sizeCol = cursor.getColumnIndex(MediaStore.MediaColumns.SIZE)
                if (idCol < 0 || sizeCol < 0) return@use
                while (cursor.moveToNext()) {
                    val id = cursor.getLong(idCol).toString()
                    val size = if (cursor.isNull(sizeCol)) 0L else cursor.getLong(sizeCol)
                    if (size >= 0L) {
                        out[id] = size
                    }
                }
            }
        }
    }

    private fun buildUris(ids: List<String>, kinds: List<String>): List<Uri> {
        val uris = ArrayList<Uri>(ids.size)
        for (i in ids.indices) {
            val numericId = ids[i].toLongOrNull()
                ?: throw IllegalArgumentException("Unsupported asset id: ${ids[i]}")
            if (numericId <= 0) {
                throw IllegalArgumentException("Unsupported asset id: ${ids[i]}")
            }
            val collection = when (kinds[i]) {
                "photo" -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                else -> throw IllegalArgumentException("Unsupported media kind: ${kinds[i]}")
            }
            uris.add(ContentUris.withAppendedId(collection, numericId))
        }
        return uris
    }

    fun onActivityResult(requestCode: Int, resultCode: Int): Boolean {
        if (requestCode != REQUEST_CODE_TRASH && requestCode != REQUEST_CODE_DELETE) return false
        val request = pending ?: return true
        if (request.requestCode != requestCode) return true
        pending = null
        if (resultCode == Activity.RESULT_OK) {
            request.result.success(
                mapOf(
                    "deletedIds" to request.ids,
                    "cancelled" to false,
                ),
            )
        } else {
            request.result.success(
                mapOf(
                    "deletedIds" to emptyList<String>(),
                    "cancelled" to true,
                ),
            )
        }
        return true
    }

    fun close() {
        pending?.result?.success(
            mapOf(
                "deletedIds" to emptyList<String>(),
                "cancelled" to true,
            ),
        )
        pending = null
        worker.shutdownNow()
    }
}
