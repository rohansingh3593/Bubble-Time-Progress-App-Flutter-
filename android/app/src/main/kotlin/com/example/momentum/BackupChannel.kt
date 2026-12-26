package com.example.momentum

import android.app.Activity
import android.content.Intent
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

/** Local document picker. Plaintext stays in private cache and is never sent to the provider. */
internal class BackupChannel(private val activity: Activity) {
    private data class Request(
        val save: Boolean,
        val code: String,
        val directory: File,
        val reply: MethodChannel.Result,
    )

    private var pending: Request? = null
    private var active = false

    @Suppress("DEPRECATION")
    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "momentum/backup").setMethodCallHandler { call, reply ->
            try {
                when (call.method) {
                    "version" -> {
                        val info = activity.packageManager.getPackageInfo(activity.packageName, 0)
                        val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()
                        reply.success(info.versionName.orEmpty() + "+" + code)
                    }
                    "newKey" -> reply.success(PortableArchive.newKey())
                    "save", "open" -> {
                        if (pending != null || active) {
                            reply.error("busy", "Finish the current transfer first.", null)
                            return@setMethodCallHandler
                        }
                        val save = call.method == "save"
                        val code = requireNotNull(call.argument<String>("key"))
                        if (!code.matches(Regex("[A-Fa-f0-9]{64}"))) {
                            reply.error("invalid_backup", "Check the recovery code.", null)
                            return@setMethodCallHandler
                        }
                        val dir = File(requireNotNull(call.argument<String>("directory"))).canonicalFile
                        require(dir.parentFile == activity.cacheDir.canonicalFile &&
                            dir.name.startsWith("momentum_transfer_") && dir.isDirectory)
                        val picker = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = if (save) "application/octet-stream" else "*/*"
                            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                            if (save) putExtra(Intent.EXTRA_TITLE, "Momentum-" + System.currentTimeMillis() + ".mtb")
                        }
                        pending = Request(save, code, dir, reply)
                        activity.startActivityForResult(picker, REQUEST)
                    }
                    else -> reply.notImplemented()
                }
            } catch (_: Exception) {
                if (pending?.reply === reply) pending = null
                reply.error("backup_unavailable", "Cannot prepare a local transfer.", null)
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val request = pending ?: return true
        pending = null
        if (resultCode == Activity.RESULT_CANCELED) {
            request.reply.success(null)
            return true
        }
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || uri.scheme != "content") {
            request.reply.error("invalid_document", "Select a local document.", null)
            return true
        }
        active = true
        thread(name = "MomentumBackup") {
            var invalid = false
            val result: Any? = try {
                val provider = activity.contentResolver
                if (request.save) {
                    requireNotNull(provider.openOutputStream(uri, "wt")).use {
                        PortableArchive.save(request.directory, request.code, it)
                    }
                    requireNotNull(provider.openInputStream(uri)).use {
                        PortableArchive.verify(request.directory, request.code, it)
                    }
                    uri.toString()
                } else {
                    requireNotNull(provider.openInputStream(uri)).use {
                        PortableArchive.restore(request.directory, request.code, it)
                    }
                    true
                }
            } catch (_: PortableArchive.InvalidBackupException) {
                invalid = true
                null
            } catch (_: Exception) {
                null
            }
            activity.runOnUiThread {
                active = false
                if (invalid) {
                    request.reply.error("invalid_backup", "Check the recovery code and document.", null)
                } else if (result == null) {
                    request.reply.error("backup_failed", "Check file access and free space.", null)
                } else {
                    request.reply.success(result)
                }
            }
        }
        return true
    }

    private companion object {
        const val REQUEST = 4904
    }
}
