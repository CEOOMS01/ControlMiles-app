package com.olimsys.cm_drive_wake

import android.content.Context
import androidx.work.Worker
import androidx.work.WorkerParameters

/**
 * Every 15 minutes, looks at the phone's location switch and puts the two wake-ups back
 * (2026-12-06; hourly until 2026-12-15). Google Play services can drop
 * them (an app update, a reboot, its own update or data reset), and then no trip
 * starts until the driver opens the app. Re-adding them is cheap: no GPS, the fence
 * goes back around the saved parking spot.
 */
class DriveWakeCheckWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        if (DriveWakeRegistrar.isArmed(applicationContext)) {
            if (inputData.getBoolean(DriveWakeRegistrar.RETRY, false)) {
                val line = DriveWakeRegistrar.rearmBlocking(applicationContext, DriveWakeRegistrar.RETRY)
                return if (line.endsWith(",failed") && runAttemptCount < 5) Result.retry() else Result.success()
            }
            LocationSwitch.check(applicationContext, "check")
            DriveWakeRegistrar.rearmBlocking(applicationContext, "check")
        }
        return Result.success()
    }
}
