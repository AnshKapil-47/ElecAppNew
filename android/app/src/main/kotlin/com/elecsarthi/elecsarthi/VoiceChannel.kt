package com.elecsarthi.elecsarthi

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.speech.RecognizerIntent
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Voice search through Android's own voice input (RecognizerIntent, shown and handled by another
 * app, normally the Google app). Because the recogniser lives in ANOTHER app, this app needs
 * neither RECORD_AUDIO nor INTERNET.
 *
 * Dart decides the fallback chain (VoiceRunner); this class makes exactly ONE attempt per call:
 *  - available                      -> bool
 *  - recognizers                    -> package names of every app that handles the intent
 *  - listen(language, preferOffline, package?) -> {status, text, code}
 *        status = ok | cancelled | no_match | network | unavailable | error
 *        EXTRA_PREFER_OFFLINE is only set when [preferOffline] is true.
 *  - open(kind)                     -> bool: google_app_settings | voice_settings | google_app_store
 */
class VoiceChannel(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "com.elecsarthi.elecsarthi/voice"
        const val REQUEST = 7311
        const val GOOGLE_APP = "com.google.android.googlequicksearchbox"
    }

    private var pending: MethodChannel.Result? = null

    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "available" -> result.success(
                    recognizerIntent("en-IN", false, null).resolveActivity(activity.packageManager) != null
                )
                "recognizers" -> result.success(recognizerPackages())
                "listen" -> listen(
                    call.argument<String>("language") ?: "hi-IN",
                    call.argument<Boolean>("preferOffline") ?: false,
                    call.argument<String>("package"),
                    result
                )
                "open" -> result.success(open(call.argument<String>("kind") ?: ""))
                else -> result.notImplemented()
            }
        }
    }

    private fun recognizerIntent(language: String, preferOffline: Boolean, pkg: String?) =
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, language)
            putExtra(RecognizerIntent.EXTRA_ONLY_RETURN_LANGUAGE_PREFERENCE, true)
            if (preferOffline) putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            if (pkg != null) setPackage(pkg)
        }

    private fun recognizerPackages(): List<String> = try {
        activity.packageManager
            .queryIntentActivities(Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH), 0)
            .map { it.activityInfo.packageName }
            .distinct()
    } catch (e: Exception) {
        emptyList()
    }

    private fun listen(language: String, preferOffline: Boolean, pkg: String?, result: MethodChannel.Result) {
        if (pending != null) {
            result.success(mapOf("status" to "error", "text" to "", "code" to null))
            return
        }
        pending = result
        try {
            activity.startActivityForResult(recognizerIntent(language, preferOffline, pkg), REQUEST)
        } catch (e: ActivityNotFoundException) {
            pending = null
            result.success(mapOf("status" to "unavailable", "text" to "", "code" to null))
        } catch (e: Exception) {
            pending = null
            result.success(mapOf("status" to "error", "text" to "", "code" to null))
        }
    }

    private fun start(intent: Intent): Boolean = try {
        activity.startActivity(intent)
        true
    } catch (e: Exception) {
        false
    }

    private fun open(kind: String): Boolean = when (kind) {
        // the Google app's own settings page (Permissions -> Microphone)
        "google_app_settings" -> start(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$GOOGLE_APP"))
        )
        // Google's voice settings (offline speech packs), else Android's voice input settings,
        // else the Google app's settings page
        "voice_settings" ->
            start(Intent().setComponent(ComponentName(GOOGLE_APP,
                "com.google.android.apps.gsa.settingsui.VoiceSearchPreferences"))) ||
                start(Intent(Settings.ACTION_VOICE_INPUT_SETTINGS)) ||
                open("google_app_settings")
        "google_app_store" ->
            start(Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$GOOGLE_APP"))) ||
                start(Intent(Intent.ACTION_VIEW,
                    Uri.parse("https://play.google.com/store/apps/details?id=$GOOGLE_APP")))
        else -> false
    }

    /** Called from MainActivity.onActivityResult. Returns true when the result was ours. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending ?: return true
        pending = null
        val status: String
        var text = ""
        when (resultCode) {
            Activity.RESULT_OK -> {
                text = data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    ?.firstOrNull() ?: ""
                status = "ok"
            }
            Activity.RESULT_CANCELED -> status = "cancelled"
            RecognizerIntent.RESULT_NO_MATCH -> status = "no_match"
            RecognizerIntent.RESULT_NETWORK_ERROR, RecognizerIntent.RESULT_SERVER_ERROR ->
                status = "network"
            else -> status = "error"
        }
        result.success(mapOf("status" to status, "text" to text, "code" to resultCode))
        return true
    }
}
