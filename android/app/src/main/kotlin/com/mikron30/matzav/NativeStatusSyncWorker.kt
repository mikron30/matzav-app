package com.mikron30.matzav

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.google.android.gms.tasks.Tasks
import com.google.firebase.Timestamp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.firestore.SetOptions
import java.util.concurrent.TimeUnit

/**
 * Durable background reconciliation for native call/sleep overrides.
 *
 * WorkManager survives process death and retries after transient network errors.
 * After the higher-priority call/sleep state is settled, pending driving state
 * is resumed so an EXIT cannot remain deferred indefinitely.
 */
class NativeStatusSyncWorker(
    context: Context,
    parameters: WorkerParameters,
) : Worker(context, parameters) {
    companion object {
        private const val NATIVE_PREFS = "matzav_automatic_status_v20"
        private const val FLUTTER_PREFS = "FlutterSharedPreferences"
        private const val FLUTTER_PREVIOUS_ACTIVITY_KEY =
            "flutter.automatic_status_previous_activity_v1"
        private const val BUSY_PREVIOUS_AVAILABILITY =
            "busyAvailabilityPrevious"
        private const val WORK_PREFIX = "matzav-native-status-sync-"

        private const val KEY_SYNC_RESULT = "override_sync_result"
        private const val KEY_SYNC_AT = "override_sync_at"
        private const val KEY_SYNC_ERROR = "override_sync_error"
        private const val KEY_SYNC_DESIRED = "override_sync_desired"

        fun schedule(context: Context) {
            val appContext = context.applicationContext
            val user = FirebaseAuth.getInstance().currentUser ?: return
            val request = OneTimeWorkRequestBuilder<NativeStatusSyncWorker>()
                .setInputData(workDataOf("owner" to user.uid))
                .setConstraints(
                    Constraints.Builder()
                        .setRequiredNetworkType(NetworkType.CONNECTED)
                        .build(),
                )
                .setBackoffCriteria(
                    BackoffPolicy.EXPONENTIAL,
                    10,
                    TimeUnit.SECONDS,
                )
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.S) {
                request.setExpedited(
                    OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST,
                )
            }
            try {
                WorkManager.getInstance(appContext).enqueueUniqueWork(
                    WORK_PREFIX + user.uid,
                    ExistingWorkPolicy.REPLACE,
                    request.build(),
                )
            } catch (_: IllegalStateException) {
                // Can happen during ContentProvider startup before WorkManager's
                // own initializer has run. The provider posts another sync after
                // startup, so failing closed here avoids a launch crash.
            }
        }
    }

    override fun doWork(): Result {
        val owner = inputData.getString("owner") ?: return Result.success()
        val user = FirebaseAuth.getInstance().currentUser ?: return Result.retry()
        if (user.uid != owner) return Result.success()

        val prefs = applicationContext.getSharedPreferences(
            NATIVE_PREFS,
            Context.MODE_PRIVATE,
        )
        // When a call ends while Flutter is not running, the persisted call
        // flag may still be true. Reconcile against the actual phone/audio
        // state so the following transaction does not re-publish "onCall".
        try {
            AutomaticStatusMonitor.reconcileNow(applicationContext)
        } catch (_: Exception) {
            // Keep retry semantics; never fail the whole sync on a platform
            // that cannot supply live telephony state.
        }
        val desired = desiredOverride(prefs)
        recordResult(prefs, "running", desired)

        val flutterPrevious = applicationContext
            .getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)
            .getString(FLUTTER_PREVIOUS_ACTIVITY_KEY, null)

        val ref = FirebaseFirestore.getInstance()
            .collection("profiles")
            .document(owner)

        return try {
            val syncSummary = Tasks.await(
                FirebaseFirestore.getInstance().runTransaction { transaction ->
                    val snapshot = transaction.get(ref)
                    if (!snapshot.exists()) return@runTransaction "profile_missing"

                    val data = HashMap<String, Any>(snapshot.data ?: emptyMap())
                    val currentActivity = data["activity"] as? String ?: "home"
                    val nativeOverride = data["automaticNativeOverride"] as? String
                    val storedPrevious = data["automaticPreviousActivity"] as? String
                    val updates = hashMapOf<String, Any>()
                    var resultingActivity = currentActivity

                    if (desired != "none") {
                        if (nativeOverride.isNullOrEmpty() || nativeOverride == "none") {
                            val previous = when {
                                currentActivity != "onCall" &&
                                    currentActivity != "sleeping" -> currentActivity
                                !storedPrevious.isNullOrEmpty() -> storedPrevious
                                !flutterPrevious.isNullOrEmpty() -> flutterPrevious
                                else -> "home"
                            }
                            updates["automaticPreviousActivity"] = previous
                        }

                        resultingActivity = desired
                        updates["activity"] = desired
                        updates["automaticNativeOverride"] = desired
                        forceBusyAvailability(data, updates)
                    } else if (!nativeOverride.isNullOrEmpty() && nativeOverride != "none") {
                        var restore = storedPrevious ?: flutterPrevious ?: "home"

                        if (restore == "meeting") {
                            val endsAt = data["activityTimerEndsAt"] as? Timestamp
                            if (
                                endsAt != null &&
                                endsAt.toDate().time <= System.currentTimeMillis()
                            ) {
                                restore =
                                    data["activityTimerPrevious"] as? String ?: "home"
                                updates["activityTimerEndsAt"] = FieldValue.delete()
                                updates["activityTimerPrevious"] = FieldValue.delete()
                            }
                        }

                        // An old call/sleep override may remember "driving"
                        // even though Android already accepted vehicle EXIT.
                        // Do not resurrect that old trip after the call ends.
                        if (restore == "driving" &&
                            !NativeDrivingMonitor.isDrivingActive(applicationContext)) {
                            restore = NativeDrivingMonitor.returnActivity(applicationContext)
                                ?.takeIf { DrivingStatusPolicy.stable(it) }
                                ?: "home"
                        }

                        resultingActivity = restore
                        updates["activity"] = restore
                        updates["automaticNativeOverride"] = FieldValue.delete()
                        updates["automaticPreviousActivity"] = FieldValue.delete()

                        if (isBusyActivity(restore)) {
                            forceBusyAvailability(data, updates)
                        } else {
                            restoreBusyAvailability(data, updates)
                        }
                    } else if (
                        (currentActivity == "sleeping" || currentActivity == "onCall") &&
                        !flutterPrevious.isNullOrEmpty()
                    ) {
                        val restore = if (flutterPrevious == "driving" &&
                            !NativeDrivingMonitor.isDrivingActive(applicationContext)) {
                            NativeDrivingMonitor.returnActivity(applicationContext)
                                ?.takeIf { DrivingStatusPolicy.stable(it) }
                                ?: "home"
                        } else {
                            flutterPrevious
                        }
                        resultingActivity = restore
                        updates["activity"] = restore
                        updates["automaticNativeOverride"] = FieldValue.delete()
                        updates["automaticPreviousActivity"] = FieldValue.delete()

                        if (isBusyActivity(restore)) {
                            forceBusyAvailability(data, updates)
                        } else {
                            restoreBusyAvailability(data, updates)
                        }
                    } else {
                        if (isBusyActivity(resultingActivity)) {
                            forceBusyAvailability(data, updates)
                        } else {
                            restoreBusyAvailability(data, updates)
                        }
                    }

                    if (updates.isNotEmpty()) {
                        updates["updatedAt"] = FieldValue.serverTimestamp()
                        transaction.set(ref, updates, SetOptions.merge())
                    }
                    val afterActivity = updates["activity"] as? String ?: currentActivity
                    "before=$currentActivity after=$afterActivity " +
                        "cloudOverride=${nativeOverride ?: "-"} " +
                        "restoredFrom=${storedPrevious ?: flutterPrevious ?: "-"} " +
                        "writes=${updates.keys.sorted().joinToString(",")}"
                },
                20,
                TimeUnit.SECONDS,
            )

            recordResult(prefs, "applied", desired)
            recordOverrideHistory("applied", desired, syncSummary)
            NativeDrivingMonitor.scheduleStatusSync(applicationContext)
            Result.success()
        } catch (error: Exception) {
            if (error is InterruptedException) Thread.currentThread().interrupt()
            recordResult(
                prefs,
                "error_retry",
                desired,
                error.message ?: error.javaClass.simpleName,
            )
            recordOverrideHistory("error_retry", desired, error.javaClass.simpleName)
            Result.retry()
        }
    }

    private fun recordOverrideHistory(result: String, desired: String, detail: String) {
        val prefs = applicationContext.getSharedPreferences(
            FLUTTER_PREFS, Context.MODE_PRIVATE,
        )
        val key = "flutter.matzav_native_override_history_v72"
        val line = "${System.currentTimeMillis()} overrideSync result=$result " +
            "desired=$desired nativeDriving=${NativeDrivingMonitor.isDrivingActive(applicationContext)} " +
            detail.replace("\n", " ").take(350)
        synchronized(NativeStatusSyncWorker::class.java) {
            val old = prefs.getString(key, "").orEmpty()
            val rows = if (old.isBlank()) mutableListOf() else old.lines().toMutableList()
            rows.add(line)
            while (rows.size > 120) rows.removeAt(0)
            prefs.edit().putString(key, rows.joinToString("\n")).commit()
        }
    }

    private fun desiredOverride(
        prefs: android.content.SharedPreferences,
    ): String {
        val enabled = prefs.getBoolean("enabled", false)
        val callEnabled = prefs.getBoolean("call_enabled", false)
        val sleepEnabled = prefs.getBoolean("sleep_enabled", false)
        return when {
            !enabled -> "none"
            callEnabled && prefs.getBoolean("call_active", false) -> "onCall"
            sleepEnabled && prefs.getBoolean("sleep_active", false) -> "sleeping"
            else -> "none"
        }
    }

    private fun isBusyActivity(activity: String): Boolean {
        return activity == "meeting" ||
            activity == "onCall" ||
            activity == "sleeping"
    }

    private fun forceBusyAvailability(
        data: Map<String, Any>,
        updates: HashMap<String, Any>,
    ) {
        val current = DrivingStatusPolicy.normalizeAvailability(data["availability"])
        val previous = data[BUSY_PREVIOUS_AVAILABILITY] as? String

        if (previous.isNullOrEmpty()) {
            val hasTimer = data["availabilityTimerEndsAt"] != null
            val value = if (current == "doNotDisturb" && !hasTimer) {
                "freeToTalk"
            } else {
                current
            }
            updates[BUSY_PREVIOUS_AVAILABILITY] = value
        }

        if (current != "doNotDisturb") {
            updates["availability"] = "doNotDisturb"
        }
    }

    private fun restoreBusyAvailability(
        data: Map<String, Any>,
        updates: HashMap<String, Any>,
    ) {
        val previous = data[BUSY_PREVIOUS_AVAILABILITY] as? String ?: return
        var restore = DrivingStatusPolicy.normalizeAvailability(previous)

        if (restore == "doNotDisturb") {
            val end = data["availabilityTimerEndsAt"] as? Timestamp
            if (end != null && end.toDate().time <= System.currentTimeMillis()) {
                restore = DrivingStatusPolicy.normalizeAvailability(data["availabilityTimerPrevious"])
                updates["availabilityTimerEndsAt"] = FieldValue.delete()
                updates["availabilityTimerPrevious"] = FieldValue.delete()
            }
        }

        updates["availability"] = restore
        updates[BUSY_PREVIOUS_AVAILABILITY] = FieldValue.delete()
    }

    private fun recordResult(
        prefs: android.content.SharedPreferences,
        result: String,
        desired: String,
        error: String? = null,
    ) {
        val editor = prefs.edit()
            .putString(KEY_SYNC_RESULT, result)
            .putString(KEY_SYNC_DESIRED, desired)
            .putLong(KEY_SYNC_AT, System.currentTimeMillis())

        if (error == null) {
            editor.remove(KEY_SYNC_ERROR)
        } else {
            editor.putString(KEY_SYNC_ERROR, error.take(400))
        }
        editor.apply()
    }
}
