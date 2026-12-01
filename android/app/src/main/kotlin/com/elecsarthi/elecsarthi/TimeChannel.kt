package com.elecsarthi.elecsarthi

import android.app.Activity
import android.content.Intent
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Trusted time: reads "Automatic date & time" (Settings.Global.AUTO_TIME, readable by every app,
 * no permission) and opens the Date & time settings page. Nothing is written, no network.
 *
 *  - autoTime         -> bool (true = the clock is set by the network)
 *  - openDateSettings -> bool (false = the page could not be opened)
 */
class TimeChannel(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "com.elecsarthi.elecsarthi/time"
    }

    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "autoTime" -> result.success(
                    try {
                        Settings.Global.getInt(activity.contentResolver, Settings.Global.AUTO_TIME, 0) == 1
                    } catch (e: Exception) {
                        true
                    }
                )
                "openDateSettings" -> result.success(
                    try {
                        activity.startActivity(Intent(Settings.ACTION_DATE_SETTINGS))
                        true
                    } catch (e: Exception) {
                        false
                    }
                )
                else -> result.notImplemented()
            }
        }
    }
}
