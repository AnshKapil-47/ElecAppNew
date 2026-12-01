package com.elecsarthi.elecsarthi

import android.app.Activity
import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Opens WhatsApp / WhatsApp Business with a slip image. Nothing is sent by the
 * app: the worker sees the preview and taps Send. No network is used (the app has
 * no INTERNET permission); the intents only hand the image / link to WhatsApp.
 *
 * Methods (all take "package"):
 *  - installed                 -> list of installed WhatsApp packages
 *  - sendToChat (jid, path)    -> ACTION_SEND image + "jid" extra: opens that chat
 *  - sendImage (path)          -> ACTION_SEND image, the worker picks the chat
 *  - openLink (url)            -> ACTION_VIEW wa.me link inside that WhatsApp
 *  - openChat (url)            -> ACTION_VIEW click-to-chat link (any number)
 *  - openChatThenSend          -> timer for the jid image share, then the click-to-chat
 *  - scheduledState            -> none | fired | cancelled (reported once)
 */
class WhatsAppChannel(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "com.elecsarthi.elecsarthi/whatsapp"
        val PACKAGES = listOf("com.whatsapp", "com.whatsapp.w4b")
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler { call, result -> handle(call, result) }
    }

    private fun isInstalled(pkg: String): Boolean = try {
        @Suppress("DEPRECATION")
        activity.packageManager.getPackageInfo(pkg, 0)
        true
    } catch (e: PackageManager.NameNotFoundException) {
        false
    }

    /** The slip image as a content:// Uri; only files in cache/slips/ can be shared. */
    private fun slipUri(path: String): Uri {
        val file = File(path)
        return FileProvider.getUriForFile(activity, activity.packageName + ".slipprovider", file)
    }

    private fun sendIntent(pkg: String, path: String, jid: String?): Intent {
        val uri = slipUri(path)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = "image/png"
            setPackage(pkg)
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            if (jid != null) putExtra("jid", jid)
        }
        // Make sure the receiving WhatsApp may read the file.
        intent.clipData = android.content.ClipData.newRawUri("slip", uri)
        return intent
    }

    private fun chatIntent(pkg: String, url: String) =
        Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply { setPackage(pkg) }

    // ---- greeting, then the image by itself (mode B) ----
    //
    // Android 10+ blocks activity starts from the background. The image share is
    // started by a main-thread timer of THIS process a few seconds after the app
    // launched WhatsApp: the process is still alive and has just had its own
    // activity in front, which the system tolerates for a short grace period (about
    // 10 s). That is why the delay is limited to 2-5 s. It is not a guarantee on
    // every Android build: when it is blocked nothing happens and the worker uses
    // "Send slip image again" (or mode A). Coming back to the app before the timer
    // ran cancels it ("cancelled"), so the image is never shared twice.
    private val handler = Handler(Looper.getMainLooper())
    private var scheduled: Runnable? = null
    private var state = "none"

    init {
        activity.application.registerActivityLifecycleCallbacks(object :
            Application.ActivityLifecycleCallbacks {
            override fun onActivityResumed(a: Activity) {
                if (a === activity) {
                    scheduled?.let {
                        handler.removeCallbacks(it)
                        scheduled = null
                        state = "cancelled"
                    }
                }
            }
            override fun onActivityCreated(a: Activity, b: Bundle?) {}
            override fun onActivityStarted(a: Activity) {}
            override fun onActivityPaused(a: Activity) {}
            override fun onActivityStopped(a: Activity) {}
            override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
            override fun onActivityDestroyed(a: Activity) {}
        })
    }

    private fun openChatThenSend(call: MethodCall, pkg: String, result: MethodChannel.Result) {
        try {
            val url = call.argument<String>("url") ?: throw IllegalArgumentException("url")
            val path = call.argument<String>("path") ?: throw IllegalArgumentException("path")
            val jid = call.argument<String>("jid") ?: throw IllegalArgumentException("jid")
            val delay = (call.argument<Number>("delayMs")?.toLong() ?: 3000L).coerceIn(0L, 10000L)
            val image = sendIntent(pkg, path, jid).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            scheduled?.let { handler.removeCallbacks(it) }
            state = "none"
            val run = Runnable {
                scheduled = null
                try {
                    activity.applicationContext.startActivity(image)
                } catch (e: Exception) {
                    // blocked or WhatsApp gone: the worker uses "Send slip image again"
                }
                state = "fired"
            }
            scheduled = run
            // Scheduled BEFORE leaving the app; counted from the moment the greeting opens.
            handler.postDelayed(run, delay)
            activity.startActivity(chatIntent(pkg, url))
            result.success(null)
        } catch (e: Exception) {
            scheduled?.let { handler.removeCallbacks(it) }
            scheduled = null
            when (e) {
                is ActivityNotFoundException, is SecurityException ->
                    result.error("LAUNCH_FAILED", "WhatsApp could not be opened", null)
                is IllegalArgumentException ->
                    result.error("LAUNCH_FAILED", "Bad request: ${e.message}", null)
                else -> result.error("LAUNCH_FAILED", "WhatsApp could not be opened", null)
            }
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "scheduledState") {
            val st = state
            state = "none"
            result.success(st)
            return
        }
        if (call.method == "installed") {
            result.success(PACKAGES.filter { isInstalled(it) })
            return
        }
        val pkg = call.argument<String>("package")
        if (pkg == null || pkg !in PACKAGES) {
            result.error("BAD_ARGS", "Unknown WhatsApp package", null)
            return
        }
        if (!isInstalled(pkg)) {
            result.error("NOT_INSTALLED", "$pkg is not installed", null)
            return
        }
        if (call.method == "openChatThenSend") {
            openChatThenSend(call, pkg, result)
            return
        }
        try {
            val intent = when (call.method) {
                "sendToChat" -> sendIntent(
                    pkg,
                    call.argument<String>("path") ?: throw IllegalArgumentException("path"),
                    call.argument<String>("jid") ?: throw IllegalArgumentException("jid")
                )
                "sendImage" -> sendIntent(
                    pkg,
                    call.argument<String>("path") ?: throw IllegalArgumentException("path"),
                    null
                )
                "openChat" -> chatIntent(
                    pkg,
                    call.argument<String>("url") ?: throw IllegalArgumentException("url")
                )
                "openLink" -> Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse(call.argument<String>("url") ?: throw IllegalArgumentException("url"))
                ).apply { setPackage(pkg) }
                else -> {
                    result.notImplemented()
                    return
                }
            }
            activity.startActivity(intent)
            result.success(null)
        } catch (e: ActivityNotFoundException) {
            result.error("LAUNCH_FAILED", "WhatsApp could not be opened", null)
        } catch (e: SecurityException) {
            result.error("LAUNCH_FAILED", "WhatsApp could not be opened", null)
        } catch (e: IllegalArgumentException) {
            result.error("LAUNCH_FAILED", "Bad request: ${e.message}", null)
        }
    }
}
