package com.antigravity.antigravity_mobile

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel
import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val ENGINE_ID = "antigravity_work_engine"
        // Lives with the retained engine: a scan finishing in the background still moves files.
        private var organizer: MediaOrganizerBridge? = null
        // Same for the scan's wake/Wi-Fi locks: Dart releases them when the work ends, the process
        // dying releases them too. Releasing them with the Activity let the CPU sleep mid-scan.
        private var wakeLocks: WakeLockBridge? = null
    }
    private val security by lazy { SecurityBridge(this) }
    private var securityChannel: MethodChannel? = null
    private val backup by lazy { BackupBridge(this) }
    private var backupChannel: MethodChannel? = null
    private val mediaOrganizer by lazy {
        (organizer ?: MediaOrganizerBridge(applicationContext).also { organizer = it }).also { it.activity = this }
    }
    private val mediaPicker by lazy { MediaPickerBridge(this) }
    private var mediaPickerChannel: MethodChannel? = null
    private val mediaDelete by lazy { MediaDeleteBridge(this) }
    private var mediaDeleteChannel: MethodChannel? = null
    private val wakeLockBridge by lazy {
        wakeLocks ?: WakeLockBridge(applicationContext).also { wakeLocks = it }
    }
    // The foreground service protects the process; retain the actual Dart work
    // as well when Android removes the Activity (for example, a task swipe).
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        FlutterEngineCache.getInstance().get(ENGINE_ID)
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        FlutterEngineCache.getInstance().put(ENGINE_ID, flutterEngine)
        security.allowScreenCapture()
        securityChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/security").also {
            it.setMethodCallHandler(security::handle)
        }
        // Not removed in onDestroy: the engine (and its scan) outlives this Activity.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/media_organizer")
            .setMethodCallHandler(mediaOrganizer::handle)
        val appContext = applicationContext
        mediaPickerChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/media_picker").also {
            it.setMethodCallHandler(mediaPicker::handle)
        }
        mediaDeleteChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/media_delete").also {
            it.setMethodCallHandler(mediaDelete::handle)
        }
        backupChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/backup").also {
            it.setMethodCallHandler(backup::handle)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/network")
            .setMethodCallHandler(NetworkBridge(appContext)::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/video_scan")
            .setMethodCallHandler(VideoScanBridge(appContext)::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/crop_export")
            .setMethodCallHandler(CropExportBridge(appContext)::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/wakelock")
            .setMethodCallHandler(wakeLockBridge::handle)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/video_player")
            .setMethodCallHandler { call, result ->
                val method = call.method
                if (method != "playNativeVideo" && method != "openNativePlayer") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val uri = call.argument<String>("uri")?.let(Uri::parse)
                if (uri == null || uri.scheme !in setOf("content", "file")) {
                    result.error("no_uri", "A local video URI is required", null)
                    return@setMethodCallHandler
                }
                try {
                    if (method == "playNativeVideo") {
                        val position = call.argument<Number>("positionMs")?.toLong() ?: 0L
                        startActivity(NativePlaybackActivity.intent(this, uri, position))
                    } else {
                        val sharedUri = if (uri.scheme == "file") {
                            val path = requireNotNull(uri.path)
                            FileProvider.getUriForFile(this, "$packageName.fileprovider", File(path))
                        } else {
                            uri
                        }
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(sharedUri, "video/*")
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val title = call.argument<String>("title") ?: "Video"
                        startActivity(Intent.createChooser(intent, title))
                    }
                    result.success(true)
                } catch (e: Exception) {
                    result.error("launch_failed", e.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/lens")
            .setMethodCallHandler { call, result ->
                if (call.method != "searchImage") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path == null) {
                    result.error("no_path", "Image path is required", null)
                    return@setMethodCallHandler
                }
                val file = java.io.File(path)
                if (!file.exists()) {
                    result.error("not_found", "File not found", null)
                    return@setMethodCallHandler
                }
                try {
                    val uri: android.net.Uri = androidx.core.content.FileProvider.getUriForFile(
                        appContext,
                        "${appContext.packageName}.fileprovider",
                        file
                    )
                    val pm = appContext.packageManager

                    val lensIntent = Intent(Intent.ACTION_SEND).apply {
                        setPackage("com.google.ar.lens")
                        type = "image/*"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    if (lensIntent.resolveActivity(pm) != null) {
                        startActivity(lensIntent)
                        result.success("lens")
                        return@setMethodCallHandler
                    }

                    val gsaIntent = Intent(Intent.ACTION_SEND).apply {
                        setPackage("com.google.android.googlequicksearchbox")
                        type = "image/*"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    if (gsaIntent.resolveActivity(pm) != null) {
                        startActivity(gsaIntent)
                        result.success("google_app")
                        return@setMethodCallHandler
                    }

                    val chooser = Intent.createChooser(
                        Intent(Intent.ACTION_SEND).apply {
                            type = "image/*"
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        },
                        "Search with Google Lens"
                    ).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(chooser)
                    result.success("chooser")
                } catch (e: Exception) {
                    result.error("lens_failed", e.message, null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "antigravity/studio_notifications")
            .setMethodCallHandler { call, result ->
                if (call.method != "completed") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT >= 33 && appContext.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                    result.success(false)
                    return@setMethodCallHandler
                }
                val manager = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                val channelId = "antigravity_results"
                manager.createNotificationChannel(NotificationChannel(channelId,
                    call.argument<String>("channel") ?: "Private results", NotificationManager.IMPORTANCE_DEFAULT))
                val launch = appContext.packageManager.getLaunchIntentForPackage(appContext.packageName)
                val intent = PendingIntent.getActivity(appContext, 0, launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                val notification = Notification.Builder(appContext, channelId)
                    .setSmallIcon(android.R.drawable.ic_menu_gallery)
                    .setContentTitle(call.argument<String>("title"))
                    .setContentText(call.argument<String>("body"))
                    .setVisibility(Notification.VISIBILITY_PRIVATE)
                    .setAutoCancel(true)
                    .setContentIntent(intent)
                    .build()
                manager.notify((call.argument<String>("id") ?: "result").hashCode(), notification)
                result.success(true)
            }
    }

    override fun onResume() {
        super.onResume()
        mediaOrganizer.activity = this
        mediaOrganizer.onScreen = true
    }

    override fun onPause() {
        // Before super: a move that asks for permission from now on is cancelled instead of hanging.
        mediaOrganizer.onScreen = false
        super.onPause()
    }

    override fun onDestroy() {
        security.cancelPending()
        securityChannel?.setMethodCallHandler(null)
        securityChannel = null
        backup.cancelPendingSave()
        backupChannel?.setMethodCallHandler(null)
        backupChannel = null
        mediaOrganizer.detach(this)
        mediaPicker.close()
        mediaPickerChannel?.setMethodCallHandler(null)
        mediaPickerChannel = null
        mediaDelete.close()
        mediaDeleteChannel?.setMethodCallHandler(null)
        mediaDeleteChannel = null
        super.onDestroy()
    }

    @Deprecated("Android credential confirmation result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!mediaOrganizer.onActivityResult(requestCode, resultCode) &&
            !mediaPicker.onActivityResult(requestCode, resultCode, data) &&
            !mediaDelete.onActivityResult(requestCode, resultCode) &&
            !backup.onActivityResult(requestCode, resultCode, data) &&
            !security.onActivityResult(requestCode, resultCode)) super.onActivityResult(requestCode, resultCode, data)
    }
}
