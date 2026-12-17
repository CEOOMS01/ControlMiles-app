package com.olimsys.cm_drive_wake

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat

/**
 * Notices when the phone's location is switched off or on, with the app closed too
 * (2026-12-15). With the location off Google Play services drops the parking fence, and
 * nobody was told that trips could not start.
 *
 * Android does not deliver its "location changed" broadcast to a closed app. Two things
 * stand in for it: a very slow location request that tells a [DriveWakeReceiver] when
 * its provider is switched (no GPS use), and the check every 15 minutes.
 *
 * With a trip open the Dart side (GpsWatchdog) does everything: pause, notices, resume.
 * With none, this tells the driver, and when the location is back it puts the wake-ups
 * back and has the app check whether the car is already moving.
 */
object LocationSwitch {
    const val ACTION = "com.olimsys.cm_drive_wake.LOCATION"
    /** When the location was last switched back on (ms). */
    const val KEY_BACK_AT = "loc_back_at"
    private const val KEY_STATE = "loc_state"
    private const val KEY_LOG = "loc_log"
    private const val TAG = "CmDriveWake"
    private const val WATCH_EVERY_MS = 12 * 60 * 60 * 1000L

    // Shared with notification_service.dart, so one notice replaces the other.
    private const val CHANNEL = "controlmiles_trip_alerts"
    private const val NOTICE_ID = 1046

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(DriveWakeRegistrar.PREFS, Context.MODE_PRIVATE)

    private fun manager(ctx: Context) = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager

    fun isOn(ctx: Context): Boolean = LocationManagerCompat.isLocationEnabled(manager(ctx))

    private fun watchIntent(ctx: Context): PendingIntent {
        val intent = Intent(ctx, DriveWakeReceiver::class.java).setAction(ACTION)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        // The system adds "provider enabled" to it.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags = flags or PendingIntent.FLAG_MUTABLE
        return PendingIntent.getBroadcast(ctx.applicationContext, 4713, intent, flags)
    }

    /** Asks Android to tell us when the location is switched. Survives the app's process. */
    @SuppressLint("MissingPermission")
    fun watch(ctx: Context) {
        if (ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) !=
            PackageManager.PERMISSION_GRANTED
        ) return
        try {
            val lm = manager(ctx)
            // The passive provider follows the switch and never turns anything on. The network
            // one is a second chance: it does not exist for Android when the driver has
            // Google's location accuracy off.
            for (provider in listOf(LocationManager.PASSIVE_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
                if (provider !in lm.allProviders) continue
                lm.requestLocationUpdates(provider, WATCH_EVERY_MS, 0f, watchIntent(ctx))
            }
        } catch (e: Exception) {
            Log.w(TAG, "Could not watch the location switch: $e")
        }
    }

    fun unwatch(ctx: Context) {
        try {
            manager(ctx).removeUpdates(watchIntent(ctx))
        } catch (e: Exception) {
            Log.w(TAG, "Could not stop watching the location switch: $e")
        }
        (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTICE_ID)
    }

    /** Looks at the switch now. While a trip is open the Dart side is the one that looks. */
    fun check(ctx: Context, by: String) {
        if (DriveWakeService.tripHeld) return
        changed(ctx, isOn(ctx), by, tripOpen = false)
    }

    /**
     * The one place that reacts to a change, whoever saw it first; a state already known
     * does nothing. May block for a few seconds: call it off the main thread.
     */
    fun changed(ctx: Context, on: Boolean, by: String, tripOpen: Boolean) {
        val p = prefs(ctx)
        synchronized(this) {
            val now = if (on) "on" else "off"
            val before = p.getString(KEY_STATE, null)
            if (before == now) return
            val edit = p.edit().putString(KEY_STATE, now)
            if (before == null && on) {
                // First look ever, and it is on: nothing changed.
                edit.commit()
                return
            }
            val at = System.currentTimeMillis()
            val log = (p.getString(KEY_LOG, "") ?: "").split(';').filter { it.isNotEmpty() } + "$now,$at,$by"
            edit.putString(KEY_LOG, log.takeLast(40).joinToString(";"))
            if (on) edit.putLong(KEY_BACK_AT, at)
            edit.commit()
        }
        Log.i(TAG, "Location ${if (on) "on" else "off"} (seen by $by, trip open: $tripOpen)")
        if (tripOpen || !DriveWakeRegistrar.isArmed(ctx)) return
        notice(ctx, on)
        if (on) {
            // First, while Android may still allow it: is the car already moving?
            DriveWakeReceiver.wake(ctx, "location")
            // If Android refused, the fence tells whether the phone left meanwhile.
            DriveWakeRegistrar.rearmBlocking(ctx, "location")
        }
    }

    /** "on|off,atMillis,by" per change, removed once read. */
    fun takeLog(ctx: Context): String? = synchronized(this) {
        val p = prefs(ctx)
        val v = p.getString(KEY_LOG, null)?.takeIf { it.isNotEmpty() } ?: return null
        p.edit().remove(KEY_LOG).commit()
        v
    }

    private fun notice(ctx: Context, on: Boolean) {
        val flutter = ctx.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        if (!flutter.getBoolean("flutter.notifications_enabled", true)) return
        val texts = TEXTS[flutter.getString("flutter.controlmiles_lang", "en")] ?: TEXTS.getValue("en")
        val (title, body) = if (on) texts[2] to texts[3] else texts[0] to texts[1]
        val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Trip alerts", NotificationManager.IMPORTANCE_HIGH)
        )
        val open = if (on) ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
        else Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val icon = ctx.resources.getIdentifier("ic_stat_tracking", "drawable", ctx.packageName)
            .takeIf { it != 0 } ?: android.R.drawable.ic_menu_mylocation
        val builder = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(icon)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
        if (open != null) {
            builder.setContentIntent(
                PendingIntent.getActivity(
                    ctx, if (on) 4715 else 4714, open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
            )
        }
        try {
            nm.notify(NOTICE_ID, builder.build())
        } catch (e: Exception) {
            Log.w(TAG, "Location notice failed: $e")
        }
    }

    // Off title, off body, on title, on body. Here and not in the app's texts because
    // the app may be closed.
    private val TEXTS = mapOf(
        "en" to listOf(
            "Location is off",
            "ControlMiles cannot record trips while your phone's location is off. Tap to turn it on.",
            "Location is back on",
            "ControlMiles is ready to record your trips again.",
        ),
        "es" to listOf(
            "La ubicación está apagada",
            "ControlMiles no puede registrar viajes con la ubicación del teléfono apagada. Toca para encenderla.",
            "La ubicación está encendida otra vez",
            "ControlMiles está listo para registrar tus viajes de nuevo.",
        ),
        "fr" to listOf(
            "La localisation est désactivée",
            "ControlMiles ne peut pas enregistrer de trajets tant que la localisation du téléphone est désactivée. Touchez pour l'activer.",
            "La localisation est réactivée",
            "ControlMiles est de nouveau prêt à enregistrer vos trajets.",
        ),
        "zh" to listOf(
            "位置信息已关闭",
            "手机位置信息关闭时，ControlMiles 无法记录行程。点按即可开启。",
            "位置信息已重新开启",
            "ControlMiles 已准备好继续记录您的行程。",
        ),
        "hi" to listOf(
            "लोकेशन बंद है",
            "फ़ोन की लोकेशन बंद होने पर ControlMiles यात्राएँ दर्ज नहीं कर सकता। चालू करने के लिए टैप करें।",
            "लोकेशन फिर से चालू है",
            "ControlMiles फिर से आपकी यात्राएँ दर्ज करने के लिए तैयार है।",
        ),
    )
}
