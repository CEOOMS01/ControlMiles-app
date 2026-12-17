package com.olimsys.cm_drive_wake

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import com.google.android.gms.location.ActivityRecognition
import com.google.android.gms.location.ActivityTransition
import com.google.android.gms.location.ActivityTransitionRequest
import com.google.android.gms.location.DetectedActivity
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.android.gms.tasks.CancellationTokenSource
import com.google.android.gms.tasks.Tasks
import androidx.work.BackoffPolicy
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import java.util.concurrent.TimeUnit

/**
 * Two independent ways to learn that a drive is starting, neither of which keeps GPS
 * or a service running while nothing happens:
 *  1. Android's own "entered a vehicle" (Activity Recognition transitions).
 *  2. A small fence around where the phone was last parked: when the phone leaves it,
 *     Android wakes the app. This does not depend on how Android classifies the
 *     movement (a bus, a slow start, a phone lying on the seat), and the fence centre
 *     is the exact place the trip started.
 * Either one wakes [DriveWakeService]; the Dart side decides whether it is a trip.
 */
object DriveWakeRegistrar {
    const val PREFS = "cm_drive_wake"
    const val KEY_ARMED = "armed"
    const val KEY_FENCE_LAT = "fence_lat"
    const val KEY_FENCE_LNG = "fence_lng"
    const val KEY_FENCE_AT = "fence_at"
    const val KEY_WAKE_SOURCE = "wake_source"
    /** Wall-clock ms of the last walking or running event Android reported. A trip that
     *  starts after a walk away from the fence begins where the walk ended (2026-12-06). */
    const val KEY_FOOT_AT = "foot_at"
    /** Last re-arm worth reporting (after an update or reboot, or one that failed):
     *  "reason,atMillis,vehicle,fence". The app reads it into its diagnostics. */
    const val KEY_REARM_REPORT = "rearm_report"
    /** When an old fence was last put back with "tell me if I am already outside" (ms). */
    const val KEY_REARM_AT = "rearm_at"
    /** When that last found the phone outside (ms). */
    const val KEY_OUTSIDE_AT = "outside_at"
    private const val OUTSIDE_AGAIN_MS = 60 * 60 * 1000L
    private const val REARM_WORK = "cm_drive_wake_rearm"
    private const val RETRY_WORK = "cm_drive_wake_retry"
    const val RETRY = "retry"
    const val ACTION = "com.olimsys.cm_drive_wake.TRANSITION"
    const val ACTION_FENCE = "com.olimsys.cm_drive_wake.FENCE"
    // 2026-11-11: 100 m (was 150) and a 5 s notice (was up to 30 s) so the phone wakes
    // closer to where the car was parked: the stretch before the first GPS point has no
    // data and was drawn as a straight line across the block (186 to 434 m). 100 m is the
    // smallest radius Google recommends for a reliable exit.
    const val FENCE_RADIUS_M = 100f
    const val FENCE_RESPONSIVENESS_MS = 5_000
    private const val FENCE_ID = "parking"
    private const val TAG = "CmDriveWake"

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun isArmed(ctx: Context): Boolean = prefs(ctx).getBoolean(KEY_ARMED, false)

    fun hasPermission(ctx: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACTIVITY_RECOGNITION) ==
            PackageManager.PERMISSION_GRANTED

    private fun hasLocationPermission(ctx: Context): Boolean =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    private fun pendingIntent(ctx: Context): PendingIntent {
        val intent = Intent(ctx, DriveWakeReceiver::class.java).setAction(ACTION)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        // Google Play services must be able to add the transition result to it.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags = flags or PendingIntent.FLAG_MUTABLE
        return PendingIntent.getBroadcast(ctx.applicationContext, 4711, intent, flags)
    }

    private fun fencePendingIntent(ctx: Context): PendingIntent {
        val intent = Intent(ctx, DriveWakeReceiver::class.java).setAction(ACTION_FENCE)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags = flags or PendingIntent.FLAG_MUTABLE
        return PendingIntent.getBroadcast(ctx.applicationContext, 4712, intent, flags)
    }

    fun register(ctx: Context, done: ((Boolean) -> Unit)? = null) {
        if (!hasPermission(ctx)) {
            Log.w(TAG, "ACTIVITY_RECOGNITION not granted; cannot register")
            done?.invoke(false)
            return
        }
        ActivityRecognition.getClient(ctx.applicationContext)
            .requestActivityTransitionUpdates(transitionRequest(), pendingIntent(ctx))
            .addOnSuccessListener {
                Log.i(TAG, "Activity transitions registered")
                done?.invoke(true)
            }
            .addOnFailureListener {
                Log.w(TAG, "Activity transitions failed: $it")
                done?.invoke(false)
            }
        // The parking fence goes back up after a reboot / update too.
        restoreFence(ctx)
        scheduleCheck(ctx)
        LocationSwitch.watch(ctx)
    }

    // In a vehicle wakes the app; walking and running only say the phone was on foot
    // (2026-12-06), so a walk away from the fence is never counted as driven miles.
    private fun transitionRequest(): ActivityTransitionRequest = ActivityTransitionRequest(
        listOf(DetectedActivity.IN_VEHICLE, DetectedActivity.WALKING, DetectedActivity.RUNNING).flatMap { type ->
            listOf(
                ActivityTransition.ACTIVITY_TRANSITION_ENTER,
                ActivityTransition.ACTIVITY_TRANSITION_EXIT,
            ).map {
                ActivityTransition.Builder()
                    .setActivityType(type)
                    .setActivityTransition(it)
                    .build()
            }
        }
    )

    // [tellIfOutside] (2026-12-15): a fence put up when the phone has already left it
    // never reported an exit, so the drive went unnoticed (a trip ended while the car was
    // moving: 7.6 mi lost). With it Android reports the exit at once.
    private fun fenceRequest(lat: Double, lng: Double, tellIfOutside: Boolean): GeofencingRequest = GeofencingRequest.Builder()
        .setInitialTrigger(if (tellIfOutside) GeofencingRequest.INITIAL_TRIGGER_EXIT else 0)
        .addGeofence(
            Geofence.Builder()
                .setRequestId(FENCE_ID)
                .setCircularRegion(lat, lng, FENCE_RADIUS_M)
                .setExpirationDuration(Geofence.NEVER_EXPIRE)
                .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_EXIT)
                .setNotificationResponsiveness(FENCE_RESPONSIVENESS_MS)
                .build()
        )
        .build()

    /**
     * Puts both wake-ups back and waits for Google Play services to confirm them
     * (2026-12-06). Runs off the main thread: from [DriveWakeReceiver] after an app
     * update or a reboot (inside goAsync, so Android keeps the process alive until it
     * is done) and from [DriveWakeCheckWorker] every 15 minutes. Before, the update path
     * returned at once and Android killed the process before the fence was added back:
     * after each Play update no trip started until the driver opened the app.
     * Adding the fence with the same id replaces the old one, so nothing is removed
     * first and a drive that starts meanwhile still leaves a fence.
     */
    @SuppressLint("MissingPermission")
    fun rearmBlocking(ctx: Context, reason: String): String {
        val app = ctx.applicationContext
        LocationSwitch.watch(app)
        // Nothing can be put back with the location off; LocationSwitch does it when it is on.
        if (!LocationSwitch.isOn(app)) return "$reason,location_off"
        val vehicle = if (!hasPermission(app)) "no_permission" else try {
            Tasks.await(
                ActivityRecognition.getClient(app).requestActivityTransitionUpdates(transitionRequest(), pendingIntent(app)),
                4, TimeUnit.SECONDS,
            )
            "ok"
        } catch (e: Exception) {
            Log.w(TAG, "Re-arm ($reason): activity transitions failed: $e")
            "failed"
        }
        val p = prefs(app)
        val fence = when {
            !p.contains(KEY_FENCE_LAT) -> "none"
            !hasLocationPermission(app) -> "no_permission"
            else -> try {
                val lat = java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LAT, 0L))
                val lng = java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LNG, 0L))
                val now = System.currentTimeMillis()
                // Not during a trip, and a routine check does not insist more than hourly.
                val tell = !DriveWakeService.tripHeld &&
                    (reason != "check" || now - p.getLong(KEY_OUTSIDE_AT, 0L) > OUTSIDE_AGAIN_MS)
                if (tell) p.edit().putLong(KEY_REARM_AT, now).commit()
                Tasks.await(
                    LocationServices.getGeofencingClient(app).addGeofences(fenceRequest(lat, lng, tell), fencePendingIntent(app)),
                    4, TimeUnit.SECONDS,
                )
                "ok"
            } catch (e: Exception) {
                Log.w(TAG, "Re-arm ($reason): parking fence failed: $e")
                "failed"
            }
        }
        val line = "$reason,${System.currentTimeMillis()},$vehicle,$fence"
        Log.i(TAG, "Re-armed: $line")
        val failed = vehicle != "ok" || (fence != "ok" && fence != "none")
        if (reason != "check" || failed) p.edit().putString(KEY_REARM_REPORT, line).commit()
        if (fence == "failed" && reason != RETRY) retrySoon(app)
        return line
    }

    /** Check every 15 minutes (the shortest Android allows; hourly until 2026-12-15) that
     *  both wake-ups are still there and the location is on. WorkManager survives updates
     *  and reboots; UPDATE moves phones that have the hourly one. */
    fun scheduleCheck(ctx: Context) {
        try {
            WorkManager.getInstance(ctx.applicationContext).enqueueUniquePeriodicWork(
                REARM_WORK,
                ExistingPeriodicWorkPolicy.UPDATE,
                PeriodicWorkRequestBuilder<DriveWakeCheckWorker>(15, TimeUnit.MINUTES).build(),
            )
        } catch (e: Exception) {
            Log.w(TAG, "Could not schedule the periodic check: $e")
        }
    }

    /** Google Play services refuses the fence for a while after the location is switched on
     *  or the phone restarts: try every 30 seconds or so instead of in 15 minutes. */
    private fun retrySoon(ctx: Context) {
        try {
            WorkManager.getInstance(ctx).enqueueUniqueWork(
                RETRY_WORK,
                ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<DriveWakeCheckWorker>()
                    .setInitialDelay(20, TimeUnit.SECONDS)
                    .setBackoffCriteria(BackoffPolicy.LINEAR, 30, TimeUnit.SECONDS)
                    .setInputData(workDataOf(RETRY to true))
                    .build(),
            )
        } catch (e: Exception) {
            Log.w(TAG, "Could not schedule the retry: $e")
        }
    }

    fun cancelCheck(ctx: Context) {
        try {
            WorkManager.getInstance(ctx.applicationContext).cancelUniqueWork(REARM_WORK)
            WorkManager.getInstance(ctx.applicationContext).cancelUniqueWork(RETRY_WORK)
        } catch (e: Exception) {
            Log.w(TAG, "Could not cancel the periodic check: $e")
        }
    }

    /** The last re-arm report, removed once read. */
    fun takeRearmReport(ctx: Context): String? {
        val p = prefs(ctx)
        val v = p.getString(KEY_REARM_REPORT, null) ?: return null
        p.edit().remove(KEY_REARM_REPORT).apply()
        return v
    }

    fun unregister(ctx: Context) {
        ActivityRecognition.getClient(ctx.applicationContext)
            .removeActivityTransitionUpdates(pendingIntent(ctx))
            .addOnCompleteListener { Log.i(TAG, "Activity transitions removed") }
        LocationServices.getGeofencingClient(ctx.applicationContext).removeGeofences(fencePendingIntent(ctx))
        cancelCheck(ctx)
        LocationSwitch.unwatch(ctx)
    }

    /** Puts the exit fence around [lat],[lng] (replacing the previous one). */
    @SuppressLint("MissingPermission")
    fun setFence(ctx: Context, lat: Double, lng: Double, tellIfOutside: Boolean = true) {
        if (!hasLocationPermission(ctx)) return
        prefs(ctx).edit()
            .putLong(KEY_FENCE_LAT, java.lang.Double.doubleToRawLongBits(lat))
            .putLong(KEY_FENCE_LNG, java.lang.Double.doubleToRawLongBits(lng))
            .putLong(KEY_FENCE_AT, System.currentTimeMillis())
            .apply()
        val request = fenceRequest(lat, lng, tellIfOutside)
        val client = LocationServices.getGeofencingClient(ctx.applicationContext)
        val pi = fencePendingIntent(ctx)
        client.removeGeofences(pi).addOnCompleteListener {
            client.addGeofences(request, pi)
                .addOnSuccessListener { Log.i(TAG, "Parking fence set ($lat, $lng, ${FENCE_RADIUS_M.toInt()} m)") }
                .addOnFailureListener { Log.w(TAG, "Parking fence failed: $it") }
        }
    }

    /** Re-creates the saved fence (Android forgets fences on reboot and update). */
    fun restoreFence(ctx: Context) {
        val p = prefs(ctx)
        if (!p.contains(KEY_FENCE_LAT)) return
        setFence(
            ctx,
            java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LAT, 0L)),
            java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LNG, 0L)),
            tellIfOutside = false,
        )
    }

    /** Fence around where the phone is right now (a quick, single, low-power fix). */
    @SuppressLint("MissingPermission")
    fun refreshFenceHere(ctx: Context, done: ((Boolean) -> Unit)? = null) {
        if (!hasLocationPermission(ctx)) {
            done?.invoke(false)
            return
        }
        val client = LocationServices.getFusedLocationProviderClient(ctx.applicationContext)
        val cts = CancellationTokenSource()
        // One precise fix (2026-11-11): a low-power one can be off by more than the 100 m
        // fence itself.
        client.getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, cts.token)
            .addOnSuccessListener { loc ->
                if (loc != null && isSimulated(loc)) {
                    // A faked position must never become the start of a trip.
                    Log.w(TAG, "Ignoring a simulated position for the parking fence")
                    done?.invoke(false)
                } else if (loc != null) {
                    setFence(ctx, loc.latitude, loc.longitude)
                    done?.invoke(true)
                } else {
                    client.lastLocation.addOnSuccessListener { last ->
                        val usable = last != null && !isSimulated(last)
                        if (usable) setFence(ctx, last!!.latitude, last.longitude)
                        done?.invoke(usable)
                    }.addOnFailureListener { done?.invoke(false) }
                }
            }
            .addOnFailureListener {
                Log.w(TAG, "Could not get a position for the fence: $it")
                done?.invoke(false)
            }
    }

    @Suppress("DEPRECATION")
    private fun isSimulated(loc: android.location.Location): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) loc.isMock else loc.isFromMockProvider

    /** Where the last fence was set: [lat, lng, atMillis], or null. */
    fun anchor(ctx: Context): DoubleArray? {
        val p = prefs(ctx)
        if (!p.contains(KEY_FENCE_LAT)) return null
        return doubleArrayOf(
            java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LAT, 0L)),
            java.lang.Double.longBitsToDouble(p.getLong(KEY_FENCE_LNG, 0L)),
            p.getLong(KEY_FENCE_AT, 0L).toDouble(),
        )
    }
}
