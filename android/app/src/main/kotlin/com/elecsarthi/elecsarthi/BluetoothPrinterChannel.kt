package com.elecsarthi.elecsarthi

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Classic Bluetooth (SPP / RFCOMM) link to a thermal printer, plus the helpers the printer
 * screen needs (permission state, settings screens, diagnostics).
 *
 * Deliberately dependency free: only the Bluetooth permissions, no location, no network.
 * Dart decides the ORDER in which connection methods are tried (so it can be unit tested);
 * this class tries exactly the one method it is told to, with a timeout, and always closes
 * what it opened. Bonded devices are listed WITHOUT any filtering: cheap printers report a
 * wrong or empty device class, so a filter would hide them.
 */
class BluetoothPrinterChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var socket: BluetoothSocket? = null
    private var out: OutputStream? = null
    private var pendingPermission: MethodChannel.Result? = null
    private val prefs = activity.getSharedPreferences("printer_permission", Context.MODE_PRIVATE)

    init {
        MethodChannel(messenger, "com.elecsarthi.elecsarthi/printer").setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(adapter() != null)
                "permissionState" -> result.success(permissionState())
                "requestPermission" -> requestPermission(result)
                "bluetoothEnabled" -> result.success(adapter()?.isEnabled == true)
                "openAppSettings" -> result.success(openAppSettings())
                "openBluetoothSettings" -> result.success(openBluetoothSettings())
                "pairedDevices" -> pairedDevices(result)
                "diagnostics" -> result.success(diagnostics())
                "open" -> {
                    val address = call.argument<String>("address")
                    val method = call.argument<String>("method") ?: "secure"
                    if (address == null) result.error("BAD_ARGS", "address is required", null)
                    else open(address, method, result)
                }
                "write" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes == null) result.error("BAD_ARGS", "bytes are required", null)
                    else write(bytes, result)
                }
                "close" -> {
                    worker.execute { closeQuietly(); main.post { result.success(null) } }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun adapter(): BluetoothAdapter? =
        (activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    // ------------------------------------------------------------------ permission

    /** The permissions this app needs on this Android version (none before Android 12). */
    private fun neededPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= 31)
            arrayOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_SCAN)
        else emptyArray()

    private fun granted(p: String) =
        activity.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    /** CONNECT is the one that matters; SCAN is only used to cancel a running discovery. */
    private fun hasConnect() =
        Build.VERSION.SDK_INT < 31 || granted(Manifest.permission.BLUETOOTH_CONNECT)

    /** "granted" | "denied" (can still be asked) | "permanentlyDenied" (only app settings help). */
    private fun permissionState(): String {
        if (hasConnect()) return "granted"
        val asked = prefs.getBoolean("asked", false)
        val canAsk = activity.shouldShowRequestPermissionRationale(Manifest.permission.BLUETOOTH_CONNECT)
        return if (asked && !canAsk) "permanentlyDenied" else "denied"
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (hasConnect()) {
            result.success("granted")
            return
        }
        pendingPermission?.success(permissionState())
        pendingPermission = result
        activity.requestPermissions(neededPermissions(), REQUEST_CODE)
    }

    /** Called from MainActivity.onRequestPermissionsResult. */
    fun onPermissionResult(requestCode: Int, grantResults: IntArray) {
        if (requestCode != REQUEST_CODE) return
        prefs.edit().putBoolean("asked", true).apply()
        pendingPermission?.success(permissionState())
        pendingPermission = null
    }

    private fun openAppSettings(): Boolean = try {
        activity.startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${activity.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    } catch (e: Throwable) { false }

    private fun openBluetoothSettings(): Boolean = try {
        activity.startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    } catch (e: Throwable) { false }

    // ------------------------------------------------------------------ devices

    /** Null (after replying with an error) when Bluetooth cannot be used right now. */
    private fun usableAdapter(result: MethodChannel.Result): BluetoothAdapter? {
        val a = adapter()
        if (a == null) {
            result.error("NO_BLUETOOTH", "This phone has no Bluetooth", null)
            return null
        }
        if (!hasConnect()) {
            result.error("NO_PERMISSION", permissionState(), null)
            return null
        }
        if (!a.isEnabled) {
            result.error("BT_OFF", "Bluetooth is off", null)
            return null
        }
        return a
    }

    private fun typeName(type: Int) = when (type) {
        BluetoothDevice.DEVICE_TYPE_CLASSIC -> "classic"
        BluetoothDevice.DEVICE_TYPE_LE -> "LE"
        BluetoothDevice.DEVICE_TYPE_DUAL -> "dual"
        else -> "unknown"
    }

    @SuppressLint("MissingPermission")
    private fun describe(d: BluetoothDevice): Map<String, Any?> {
        val cls = try { d.bluetoothClass } catch (e: Throwable) { null }
        val uuids = try { d.uuids?.map { it.toString() } ?: emptyList() } catch (e: Throwable) { emptyList() }
        return mapOf(
            "name" to (try { d.name } catch (e: Throwable) { null } ?: ""),
            "address" to d.address,
            "type" to typeName(try { d.type } catch (e: Throwable) { 0 }),
            "majorClass" to (cls?.majorDeviceClass ?: -1),
            "deviceClass" to (cls?.deviceClass ?: -1),
            "bondState" to when (d.bondState) {
                BluetoothDevice.BOND_BONDED -> "bonded"
                BluetoothDevice.BOND_BONDING -> "bonding"
                else -> "none"
            },
            "hasSpp" to uuids.any { it.equals(SPP.toString(), ignoreCase = true) },
            "uuidCount" to uuids.size,
        )
    }

    /** EVERY bonded device, no filtering by class, name or type. */
    @SuppressLint("MissingPermission")
    private fun pairedDevices(result: MethodChannel.Result) {
        val a = usableAdapter(result) ?: return
        try {
            result.success(a.bondedDevices.orEmpty().map { describe(it) })
        } catch (e: SecurityException) {
            result.error("NO_PERMISSION", permissionState(), null)
        }
    }

    @SuppressLint("MissingPermission")
    private fun diagnostics(): Map<String, Any?> {
        val a = adapter()
        var bonded: List<Map<String, Any?>> = emptyList()
        var error = ""
        if (a != null && hasConnect()) {
            try { bonded = a.bondedDevices.orEmpty().map { describe(it) } }
            catch (e: Throwable) { error = e.toString() }
        }
        return mapOf(
            "androidRelease" to Build.VERSION.RELEASE,
            "sdk" to Build.VERSION.SDK_INT,
            "phone" to "${Build.MANUFACTURER} ${Build.MODEL}",
            "supported" to (a != null),
            "enabled" to (a?.isEnabled == true),
            "permission" to permissionState(),
            "connectGranted" to hasConnect(),
            "scanGranted" to (Build.VERSION.SDK_INT < 31 || granted(Manifest.permission.BLUETOOTH_SCAN)),
            "bonded" to bonded,
            "error" to error,
        )
    }

    // ------------------------------------------------------------------ connection

    /**
     * Opens ONE connection attempt with [method]:
     *   secure     createRfcommSocketToServiceRecord(SPP)
     *   insecure   createInsecureRfcommSocketToServiceRecord(SPP)
     *   reflection createRfcommSocket(1)   (channel 1: many cheap printers need it)
     * Cancels a running discovery first and gives up after [CONNECT_TIMEOUT_MS].
     */
    @SuppressLint("MissingPermission")
    private fun open(address: String, method: String, result: MethodChannel.Result) {
        val a = usableAdapter(result) ?: return
        worker.execute {
            closeQuietly()
            var s: BluetoothSocket? = null
            try {
                // may need BLUETOOTH_SCAN on Android 12+: just skip it when we do not have it
                try { a.cancelDiscovery() } catch (e: SecurityException) { }
                val device = a.getRemoteDevice(address) // works for any address; bonded or not
                s = when (method) {
                    "insecure" -> device.createInsecureRfcommSocketToServiceRecord(SPP)
                    "reflection" -> device.javaClass
                        .getMethod("createRfcommSocket", Int::class.javaPrimitiveType)
                        .invoke(device, 1) as BluetoothSocket
                    else -> device.createRfcommSocketToServiceRecord(SPP)
                }
                connectWithTimeout(s)
                socket = s
                out = s.outputStream
                main.post { result.success(method) }
            } catch (e: SecurityException) {
                closeSocket(s)
                main.post { result.error("NO_PERMISSION", permissionState(), null) }
            } catch (e: Throwable) {
                closeSocket(s)
                val why = (e.cause ?: e).let { "${it.javaClass.simpleName}: ${it.message}" }
                main.post { result.error("CONNECT_FAILED", "$method: $why", null) }
            }
        }
    }

    /** connect() can block for a very long time on a printer that is off: close it after the timeout. */
    private fun connectWithTimeout(s: BluetoothSocket) {
        val killer = Runnable { closeSocket(s) }
        main.postDelayed(killer, CONNECT_TIMEOUT_MS)
        try {
            s.connect()
        } finally {
            main.removeCallbacks(killer)
        }
    }

    private fun write(bytes: ByteArray, result: MethodChannel.Result) {
        worker.execute {
            val stream = out
            if (stream == null) {
                main.post { result.error("WRITE_FAILED", "Not connected", null) }
                return@execute
            }
            try {
                stream.write(bytes)
                stream.flush()
                main.post { result.success(null) }
            } catch (e: Throwable) {
                closeQuietly()
                main.post { result.error("WRITE_FAILED", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun closeSocket(s: BluetoothSocket?) {
        try { s?.close() } catch (_: Throwable) {}
    }

    private fun closeQuietly() {
        try { out?.flush() } catch (_: Throwable) {}
        closeSocket(socket)
        out = null
        socket = null
    }

    companion object {
        private const val REQUEST_CODE = 4711
        private const val CONNECT_TIMEOUT_MS = 7_000L
        private val SPP: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    }
}
