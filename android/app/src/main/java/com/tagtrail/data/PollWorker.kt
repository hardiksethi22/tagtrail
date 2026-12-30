package com.tagtrail.data

import android.content.Context
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import com.tagtrail.core.PollCoordinator
import com.tagtrail.core.PollPersistence
import com.tagtrail.core.SchedulingPolicy
import com.tagtrail.core.Sighting
import com.tagtrail.findhub.FindHubClient
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import kotlinx.coroutines.CancellationException
import java.util.concurrent.TimeUnit

/**
 * Periodic background poller running strictly in Live mode while respecting network availability,
 * persisted cooldowns, auth pauses, and per-device tracking flags.
 */
class PollWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {
    override suspend fun doWork(): Result {
        val prefs = applicationContext.getSharedPreferences(TagTrailRepository.PREFS_NAME, Context.MODE_PRIVATE)
        val isDemo = prefs.getBoolean(TagTrailRepository.KEY_DEMO_MODE, false)
        val onboardingComplete = prefs.getBoolean(TagTrailRepository.KEY_ONBOARDING_COMPLETE, false)
        if (isDemo || !onboardingComplete) return Result.success()

        val credentialStore = EncryptedCredentialStore(applicationContext)
        if (!credentialStore.hasCredentials()) return Result.success()

        val db = TagTrailDatabase.open(applicationContext, TagTrailDatabase.LIVE_DB_NAME)
        return try {
            val store = TagTrailStore(db)
            val accountState = store.accountState()
            if (accountState.authPaused) return Result.success()

            val coordinator = PollCoordinator()
            coordinator.restoreState(accountState.notBeforeMs, accountState.authPaused)
            if (coordinator.remainingCooldownMs() > 0L) return Result.success()

            val intervalMinutes = store.setting(TagTrailRepository.SETTING_POLL_INTERVAL)
                ?.toIntOrNull()
                ?.coerceAtLeast(15)
                ?: TagTrailRepository.DEFAULT_POLL_INTERVAL_MINUTES
            val devices = store.devices(FindHubClient.LIVE_PROFILE_ID)
            val eligible = SchedulingPolicy.eligibleDevices(
                devices = devices,
                nowMs = System.currentTimeMillis(),
                intervalMinutes = intervalMinutes,
            )
            val target = eligible.firstOrNull() ?: return Result.success()

            val client = FindHubClient(credentialStore)
            val persistence = object : PollPersistence {
                override suspend fun getNotBeforeMs(): Long = store.accountState().notBeforeMs
                override suspend fun setNotBeforeMs(notBeforeMs: Long) {
                    store.saveAccountState(notBeforeMs = notBeforeMs)
                }

                override suspend fun ingest(sightings: List<Sighting>): Int = store.ingest(sightings)

                override suspend fun recordPoll(
                    deviceId: String,
                    attemptMs: Long,
                    completedMs: Long,
                    classification: String,
                    insertedCount: Int,
                    errorCode: String?,
                ) {
                    store.recordPoll(deviceId, attemptMs, completedMs, classification, insertedCount, errorCode)
                }
            }

            try {
                coordinator.poll(target, persistence) {
                    client.pollDevice(target)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: FindHubFailure) {
                if (
                    e.code == FindHubFailureCode.AUTHENTICATION_REQUIRED ||
                    e.code == FindHubFailureCode.CREDENTIALS_LOCKED
                ) {
                    store.saveAccountState(authPaused = true)
                }
                // Respect persisted not_before_ms on subsequent periodic runs instead of tight retries.
                return Result.success()
            }

            val nowMs = System.currentTimeMillis()
            runCatching {
                TagTrailRepository.evaluateMovementAlerts(applicationContext, store, target, nowMs)
            }
            val retentionDays = store.setting(TagTrailRepository.SETTING_RETENTION_DAYS)
                ?.toIntOrNull()
                ?.coerceAtLeast(1)
                ?: TagTrailRepository.DEFAULT_RETENTION_DAYS
            store.retain(nowMs - retentionDays * 86_400_000L)
            Result.success()
        } finally {
            db.close()
        }
    }

    companion object {
        const val UNIQUE_WORK_NAME = "tagtrail_background_poll"

        fun schedule(context: Context, intervalMinutes: Int) {
            val minutes = intervalMinutes.coerceAtLeast(15).toLong()
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = PeriodicWorkRequestBuilder<PollWorker>(minutes, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .build()
            WorkManager.getInstance(context.applicationContext).enqueueUniquePeriodicWork(
                UNIQUE_WORK_NAME,
                ExistingPeriodicWorkPolicy.UPDATE,
                request,
            )
        }

        fun cancel(context: Context) {
            WorkManager.getInstance(context.applicationContext).cancelUniqueWork(UNIQUE_WORK_NAME)
        }
    }
}
