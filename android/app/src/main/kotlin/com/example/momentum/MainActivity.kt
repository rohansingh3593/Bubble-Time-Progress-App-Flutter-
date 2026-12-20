package com.example.momentum

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private data class ChecklistExport(val bytes: ByteArray, val reply: MethodChannel.Result)

    private var checklistExport: ChecklistExport? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "momentum/cloud_sync_credentials",
        ).setMethodCallHandler(CloudSyncCredentialStore(applicationContext))
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "momentum/checklist_export",
        ).setMethodCallHandler { call, reply ->
            if (call.method != "save") {
                reply.notImplemented()
                return@setMethodCallHandler
            }
            val name = call.argument<String>("name")
            val mime = call.argument<String>("mime")
            val bytes = call.argument<ByteArray>("bytes")
            if (name == null || mime == null || bytes == null) {
                reply.error("invalid_export", "Checklist file data is missing.", null)
                return@setMethodCallHandler
            }
            if (checklistExport != null) {
                reply.error("export_busy", "A checklist export is already in progress.", null)
                return@setMethodCallHandler
            }
            val picker = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, name)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            checklistExport = ChecklistExport(bytes, reply)
            try {
                startActivityForResult(picker, CHECKLIST_EXPORT_REQUEST)
            } catch (_: Exception) {
                checklistExport = null
                reply.error("picker_unavailable", "Could not open the local document picker.", null)
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != CHECKLIST_EXPORT_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val pending = checklistExport ?: return
        val destination = data?.data
        if (resultCode != Activity.RESULT_OK || destination == null) {
            checklistExport = null
            pending.reply.success(false)
            return
        }
        thread {
            val written = try {
                contentResolver.openOutputStream(destination, "wt")?.use { output ->
                    output.write(pending.bytes)
                } != null
            } catch (_: Exception) {
                false
            }
            runOnUiThread {
                checklistExport = null
                if (written) {
                    pending.reply.success(true)
                } else {
                    pending.reply.error("save_failed", "Could not write the checklist file.", null)
                }
            }
        }
    }

    companion object {
        private const val CHECKLIST_EXPORT_REQUEST = 4902
    }
}
