package com.elecsarthi.elecsarthi

import android.os.Build
import android.os.Bundle
import android.os.StatFs
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors

private class NoSpaceException(message: String) : IOException(message)

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var printer: BluetoothPrinterChannel? = null
    private var whatsApp: WhatsAppChannel? = null
    private var voice: VoiceChannel? = null
    private var timeChannel: TimeChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Voter data must never reach a screenshot, screen recording or the
        // recent-apps thumbnail. FLAG_SECURE covers all three.
        window.setFlags(
            WindowManager.LayoutParams.FLAG_SECURE,
            WindowManager.LayoutParams.FLAG_SECURE
        )
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 33) {
            setRecentsScreenshotEnabled(false)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        printer = BluetoothPrinterChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        whatsApp = WhatsAppChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        voice = VoiceChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        timeChannel = TimeChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.elecsarthi.elecsarthi/bundled"
        )
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "copyAsset" -> {
                    val asset = call.argument<String>("asset")
                    val dest = call.argument<String>("dest")
                    if (asset == null || dest == null) {
                        result.error("BAD_ARGS", "asset and dest are required", null)
                    } else {
                        copyAsset(channel, asset, dest, result)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: android.content.Intent?) {
        if (voice?.onActivityResult(requestCode, resultCode, data) == true) return
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        printer?.onPermissionResult(requestCode, grantResults)
    }

    /**
     * Streams a bundled asset to [dest] in small chunks (never the whole file in
     * memory), reporting progress to Dart. The bytes are copied as they are: the
     * file stays SQLCipher-encrypted. Written to "<dest>.part" first and renamed
     * only when complete, so an interrupted copy never looks like a finished one.
     */
    private fun copyAsset(
        channel: MethodChannel,
        asset: String,
        dest: String,
        result: MethodChannel.Result
    ) {
        worker.execute {
            val part = File("$dest.part")
            try {
                val lookup = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
                // Uncompressed assets (see noCompress in build.gradle.kts) report their size.
                val total: Long = try {
                    assets.openFd(lookup).use { it.length }
                } catch (e: FileNotFoundException) {
                    -1L
                }
                part.parentFile?.mkdirs()
                part.delete()
                if (total > 0) {
                    // Not enough room: say so plainly instead of failing half-way.
                    // (The search indexes made at the first login need as much again.)
                    val needed = total * 22 / 10 + 8L * 1024 * 1024
                    val free = StatFs((part.parentFile ?: filesDir).path).availableBytes
                    if (free < needed) {
                        val mb = (needed + 1024 * 1024 - 1) / (1024 * 1024)
                        throw NoSpaceException(
                            "Need about $mb MB free space. " +
                                "Please free some space and reopen the app."
                        )
                    }
                }
                var copied = 0L
                var lastReported = 0L
                assets.open(lookup).use { input ->
                    FileOutputStream(part).use { output ->
                        val buffer = ByteArray(256 * 1024)
                        while (true) {
                            val n = input.read(buffer)
                            if (n < 0) break
                            output.write(buffer, 0, n)
                            copied += n
                            if (copied - lastReported >= 1024 * 1024) {
                                lastReported = copied
                                val done = copied
                                mainHandler.post {
                                    channel.invokeMethod(
                                        "progress", mapOf("copied" to done, "total" to total)
                                    )
                                }
                            }
                        }
                        output.fd.sync()
                    }
                }
                if (total >= 0 && copied != total) {
                    throw IOException("Copied $copied of $total bytes")
                }
                val target = File(dest)
                if (!part.renameTo(target)) {
                    throw IOException("Could not move the copied file into place")
                }
                mainHandler.post { result.success(copied) }
            } catch (e: Throwable) {
                part.delete()
                val code = when (e) {
                    is FileNotFoundException -> "NO_ASSET"
                    is NoSpaceException -> "NO_SPACE"
                    else -> "COPY_FAILED"
                }
                mainHandler.post { result.error(code, e.message ?: e.toString(), null) }
            }
        }
    }
}
