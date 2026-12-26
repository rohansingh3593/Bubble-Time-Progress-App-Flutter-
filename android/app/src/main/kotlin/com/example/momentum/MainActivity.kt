package com.example.momentum

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private data class ChecklistExport(val bytes: ByteArray, val reply: MethodChannel.Result)

    private val backups = BackupChannel(this)
    private var checklistExport: ChecklistExport? = null
    private var permissionReply: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        backups.register(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "momentum/policy",
        ).setMethodCallHandler { call, reply ->
            if (call.method != "open") {
                reply.notImplemented()
                return@setMethodCallHandler
            }
            val url = (call.arguments as? String)?.let { Uri.parse(it) }
            if (url == null || url.scheme != "https" || url.host.isNullOrBlank() ||
                url.userInfo != null || url.toString().any { it.isWhitespace() || it == '\\' }
            ) {
                reply.success(false)
                return@setMethodCallHandler
            }
            try {
                startActivity(Intent(Intent.ACTION_VIEW, url).addCategory(Intent.CATEGORY_BROWSABLE))
                reply.success(true)
            } catch (_: android.content.ActivityNotFoundException) {
                reply.success(false)
            } catch (_: SecurityException) {
                reply.success(false)
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "momentum/local_web",
        ).setMethodCallHandler { call, reply ->
            when (call.method) {
                // An AVD Wi-Fi address belongs to the emulator's virtual router.
                // A physical device on an identically numbered LAN must still work.
                "isEmulator" -> reply.success(
                    Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish" ||
                        Build.PRODUCT.startsWith("sdk_gphone") ||
                        Build.MODEL.startsWith("Android SDK built for"),
                )
                "requestAccess" -> {
                    if (Build.VERSION.SDK_INT < 37 || applicationInfo.targetSdkVersion < 37 ||
                        checkSelfPermission(LAN_PERMISSION) == PackageManager.PERMISSION_GRANTED
                    ) {
                        reply.success(true)
                    } else if (permissionReply != null) {
                        reply.success(false)
                    } else {
                        permissionReply = reply
                        requestPermissions(arrayOf(LAN_PERMISSION), LAN_REQUEST)
                    }
                }
                "setKeepScreenOn" -> {
                    val keepOn = call.arguments as? Boolean
                    if (keepOn == null) {
                        reply.error("invalid_argument", "Expected a screen state.", null)
                        return@setMethodCallHandler
                    }
                    val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (keepOn) window.addFlags(flag) else window.clearFlags(flag)
                    reply.success(null)
                }
                "interfaces" -> {
                    // Include Wi-Fi client and tethering interfaces only. Never
                    // fall back to a wildcard bind, mobile data or a VPN.
                    try {
                        val values = NetworkInterface.getNetworkInterfaces()
                            ?.toList().orEmpty()
                            .filter { WIFI_INTERFACE.matches(it.name) && it.isUp }
                            .flatMap { net ->
                                net.interfaceAddresses.mapNotNull { entry ->
                                    val ip = entry.address
                                    if (ip !is Inet4Address || !ip.isSiteLocalAddress) {
                                        return@mapNotNull null
                                    }
                                    mapOf(
                                        "name" to net.name,
                                        "address" to ip.hostAddress,
                                        "prefix" to entry.networkPrefixLength.toInt(),
                                    )
                                }
                            }
                        reply.success(values)
                    } catch (_: Exception) {
                        reply.error("network_unavailable", "Cannot read the Wi-Fi address.", null)
                    }
                }
                else -> reply.notImplemented()
            }
        }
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

    override fun onRequestPermissionsResult(
        requestCode: Int, permissions: Array<out String>, grantResults: IntArray,
    ) {
        if (requestCode != LAN_REQUEST) {
            super.onRequestPermissionsResult(requestCode, permissions, grantResults)
            return
        }
        val reply = permissionReply
        permissionReply = null
        reply?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (backups.onActivityResult(requestCode, resultCode, data)) return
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
        private const val LAN_REQUEST = 4903
        private const val LAN_PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
        private val WIFI_INTERFACE =
            Regex("^(?:wlan|swlan|softap|wifi|ap|br[_-]?(?:ap|wlan|softap))[0-9_]*$")
    }
}
