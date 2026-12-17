package com.olimsys.cm_drive_wake

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.util.Log
import androidx.core.content.ContextCompat
import com.google.android.gms.location.ActivityTransition
import com.google.android.gms.location.ActivityTransitionResult
import com.google.android.gms.location.DetectedActivity
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingEvent

class DriveWakeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            // Google forgets the subscriptions on reboot and app update.
            // Keep the process alive (goAsync) until Google Play services confirms both
            // wake-ups (2026-12-06): returning at once let Android kill the process
            // before the parking fence was back, and after each Play update no trip
            // started until the driver opened the app.
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                if (!DriveWakeRegistrar.isArmed(context)) return
                val reason = if (intent.action == Intent.ACTION_BOOT_COMPLETED) "reboot" else "update"
                val pending = goAsync()
                val app = context.applicationContext
                Thread {
                    try {
                        LocationSwitch.check(app, reason)
                        DriveWakeRegistrar.rearmBlocking(app, reason)
                        DriveWakeRegistrar.scheduleCheck(app)
                    } catch (e: Exception) {
                        Log.w("CmDriveWake", "Re-arm after $reason failed: $e")
                    } finally {
                        pending.finish()
                    }
                }.start()
            }

            // The phone's location was switched off or on (or the slow request that
            // watches it got a position: nothing changed then).
            LocationSwitch.ACTION -> {
                if (!DriveWakeRegistrar.isArmed(context)) return
                val pending = goAsync()
                val app = context.applicationContext
                Thread {
                    try {
                        LocationSwitch.check(app, "android")
                    } catch (e: Exception) {
                        Log.w("CmDriveWake", "Location switch failed: $e")
                    } finally {
                        pending.finish()
                    }
                }.start()
            }

            // Android says the phone is in a vehicle (or left it).
            DriveWakeRegistrar.ACTION -> {
                if (!ActivityTransitionResult.hasResult(intent)) return
                val result = ActivityTransitionResult.extractResult(intent) ?: return
                if (!DriveWakeRegistrar.isArmed(context)) return
                // On foot: remember when (the event's own time, not when it arrived).
                val foot = result.transitionEvents.filter {
                    it.activityType == DetectedActivity.WALKING || it.activityType == DetectedActivity.RUNNING
                }.maxOfOrNull { it.elapsedRealTimeNanos }
                if (foot != null) {
                    val atMs = System.currentTimeMillis() -
                        (SystemClock.elapsedRealtimeNanos() - foot) / 1_000_000
                    val prefs = context.getSharedPreferences(DriveWakeRegistrar.PREFS, Context.MODE_PRIVATE)
                    if (atMs > prefs.getLong(DriveWakeRegistrar.KEY_FOOT_AT, 0L)) {
                        prefs.edit().putLong(DriveWakeRegistrar.KEY_FOOT_AT, atMs).apply()
                    }
                }
                val entered = result.transitionEvents.any {
                    it.activityType == DetectedActivity.IN_VEHICLE &&
                        it.transitionType == ActivityTransition.ACTIVITY_TRANSITION_ENTER
                }
                val left = result.transitionEvents.any {
                    it.activityType == DetectedActivity.IN_VEHICLE &&
                        it.transitionType == ActivityTransition.ACTIVITY_TRANSITION_EXIT
                }
                if (entered) wake(context, "vehicle")
                // The drive is over: the car is parked here, so the next exit fence goes here.
                if (left) DriveWakeRegistrar.refreshFenceHere(context)
            }

            // The phone left the fence around where it was parked.
            DriveWakeRegistrar.ACTION_FENCE -> {
                val event = GeofencingEvent.fromIntent(intent) ?: return
                if (event.hasError()) {
                    Log.w("CmDriveWake", "Fence error ${event.errorCode}")
                    return
                }
                if (event.geofenceTransition == Geofence.GEOFENCE_TRANSITION_EXIT &&
                    DriveWakeRegistrar.isArmed(context)
                ) {
                    wake(context, exitSource(context))
                }
            }
        }
    }

    /** An exit reported right after an old fence was put back does not say when the phone
     *  left: "outside", or "location" when the phone's location had been off. */
    private fun exitSource(context: Context): String {
        val prefs = context.getSharedPreferences(DriveWakeRegistrar.PREFS, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        if (now - prefs.getLong(DriveWakeRegistrar.KEY_REARM_AT, 0L) > OLD_FENCE_MS) return "fence"
        prefs.edit().putLong(DriveWakeRegistrar.KEY_OUTSIDE_AT, now).apply()
        return if (now - prefs.getLong(LocationSwitch.KEY_BACK_AT, 0L) < LOCATION_BACK_MS) "location" else "outside"
    }

    companion object {
        private const val OLD_FENCE_MS = 20_000L
        private const val LOCATION_BACK_MS = 10 * 60 * 1000L

        fun wake(context: Context, source: String) {
            Log.i("CmDriveWake", "Wake: $source")
            context.getSharedPreferences(DriveWakeRegistrar.PREFS, Context.MODE_PRIVATE)
                .edit().putString(DriveWakeRegistrar.KEY_WAKE_SOURCE, source).apply()
            try {
                // Allowed from the background because the start comes from an
                // activity-recognition transition or a geofence event. (For "location" Android
                // may refuse; the fence put back right after covers that.)
                ContextCompat.startForegroundService(context, Intent(context, DriveWakeService::class.java))
            } catch (e: Exception) {
                Log.w("CmDriveWake", "Could not start the wake service: $e")
            }
        }
    }
}
