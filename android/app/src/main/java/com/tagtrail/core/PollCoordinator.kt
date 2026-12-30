package com.tagtrail.core

import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlin.math.max
import kotlin.math.min
import kotlin.random.Random

data class PollExecutionOutcome(
    val insertedCount: Int,
    val rejectedCount: Int,
    val classification: String,
)

data class DevicePollBatch(
    val sightings: List<Sighting>,
    val rejectedCount: Int,
)

interface PollPersistence {
    suspend fun getNotBeforeMs(): Long?
    suspend fun setNotBeforeMs(notBeforeMs: Long)
    suspend fun ingest(sightings: List<Sighting>): Int
    suspend fun recordPoll(
        deviceId: String,
        attemptMs: Long,
        completedMs: Long,
        classification: String,
        insertedCount: Int,
        errorCode: String?,
    )
}

object SchedulingPolicy {
    fun eligibleDevices(
        devices: List<TrackerDevice>,
        nowMs: Long,
        intervalMinutes: Int,
    ): List<TrackerDevice> {
        if (intervalMinutes <= 0) return emptyList()
        val intervalMs = max(5, intervalMinutes).toLong() * 60_000L
        return devices
            .filter { device ->
                if (!device.trackingEnabled) return@filter false
                val lastAttemptMs = device.lastAttemptMs ?: return@filter true
                if (lastAttemptMs > nowMs + 86_400_000L) return@filter true
                nowMs - lastAttemptMs >= intervalMs
            }
            .sortedWith(compareBy<TrackerDevice> { it.lastAttemptMs ?: 0L }.thenBy { it.id })
    }
}

/**
 * Pure-Kotlin coordinator enforcing TagTrail's shared 60s account cooldown,
 * persisted `not_before_ms`, exponential backoff + jitter, Retry-After support,
 * auth pause, per-device pause, and clean Demo <-> Live reset isolation.
 */
class PollCoordinator(
    private val nowMs: () -> Long = { System.currentTimeMillis() },
    private val jitterMs: (Long) -> Long = { max -> if (max <= 0L) 0L else Random.nextLong(0L, max + 1L) },
) {
    private val mutex = Mutex()
    private var nextAccountRequestMs: Long = 0L
    private var running: Boolean = false
    private var pausedForAuthentication: Boolean = false
    private val pausedDevices = mutableSetOf<String>()
    private val retryCounts = mutableMapOf<String, Int>()
    private var suspended: Boolean = false

    suspend fun poll(
        device: TrackerDevice,
        persistence: PollPersistence,
        execute: suspend () -> DevicePollBatch,
    ): PollExecutionOutcome {
        val attemptMs = mutex.withLock {
            if (running) {
                throw FindHubFailure(
                    FindHubFailureCode.RATE_LIMITED,
                    retryAfterMs = max(1_000L, nextAccountRequestMs - nowMs()),
                )
            }
            if (suspended) throw CancellationException("Poll coordinator suspended")
            if (pausedForAuthentication) {
                throw FindHubFailure(FindHubFailureCode.AUTHENTICATION_REQUIRED)
            }
            if (device.id in pausedDevices) {
                throw FindHubFailure(FindHubFailureCode.UNSUPPORTED_DEVICE)
            }
            val current = nowMs()
            if (current < nextAccountRequestMs) {
                throw FindHubFailure(
                    FindHubFailureCode.RATE_LIMITED,
                    retryAfterMs = nextAccountRequestMs - current,
                )
            }
            running = true
            nextAccountRequestMs = current + ACCOUNT_COOLDOWN_MS
            current
        }

        val initialNotBefore = attemptMs + ACCOUNT_COOLDOWN_MS
        try {
            persistence.setNotBeforeMs(initialNotBefore)
            val batch = execute()
            val inserted = persistence.ingest(batch.sightings)
            val completedMs = nowMs()
            val classification = when {
                batch.rejectedCount > 0 -> "partial-validity"
                inserted == 0 -> "no-new-data"
                else -> "success"
            }
            val nextNotBefore = completedMs + ACCOUNT_COOLDOWN_MS
            persistence.recordPoll(
                deviceId = device.id,
                attemptMs = attemptMs,
                completedMs = completedMs,
                classification = classification,
                insertedCount = inserted,
                errorCode = null,
            )
            persistence.setNotBeforeMs(nextNotBefore)
            mutex.withLock {
                nextAccountRequestMs = nextNotBefore
                retryCounts[device.id] = 0
            }
            return PollExecutionOutcome(inserted, batch.rejectedCount, classification)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            val completedMs = nowMs()
            val failure = e as? FindHubFailure
                ?: FindHubFailure(FindHubFailureCode.INTERNAL_ERROR, message = e.message, cause = e)
            val nextNotBefore = mutex.withLock {
                if (
                    failure.code == FindHubFailureCode.AUTHENTICATION_REQUIRED ||
                    failure.code == FindHubFailureCode.CREDENTIALS_LOCKED
                ) {
                    pausedForAuthentication = true
                }
                if (failure.code == FindHubFailureCode.UNSUPPORTED_DEVICE) {
                    pausedDevices.add(device.id)
                }
                val computed = if (failure.code == FindHubFailureCode.RATE_LIMITED && failure.retryAfterMs != null) {
                    val requested = completedMs + max(0L, failure.retryAfterMs)
                    max(completedMs + ACCOUNT_COOLDOWN_MS, requested)
                } else {
                    val count = min((retryCounts[device.id] ?: 0) + 1, MAX_RETRY_EXPONENT_COUNT)
                    retryCounts[device.id] = count
                    val base = min(MAX_BACKOFF_MS, ACCOUNT_COOLDOWN_MS * (1L shl min(count - 1, 6)))
                    val maxJitter = max(0L, min(base / 5L, MAX_BACKOFF_MS - base))
                    val sampledJitter = jitterMs(maxJitter).coerceIn(0L, maxJitter)
                    completedMs + base + sampledJitter
                }
                nextAccountRequestMs = computed
                computed
            }
            runCatching {
                persistence.recordPoll(
                    deviceId = device.id,
                    attemptMs = attemptMs,
                    completedMs = completedMs,
                    classification = "error",
                    insertedCount = 0,
                    errorCode = failure.code.wireCode,
                )
            }
            runCatching { persistence.setNotBeforeMs(nextNotBefore) }
            throw failure
        } finally {
            mutex.withLock { running = false }
        }
    }

    suspend fun restoreCooldown(notBeforeMs: Long?) {
        mutex.withLock {
            nextAccountRequestMs = notBeforeMs ?: 0L
        }
    }

    suspend fun restoreState(notBeforeMs: Long?, authPaused: Boolean) {
        mutex.withLock {
            nextAccountRequestMs = notBeforeMs ?: 0L
            pausedForAuthentication = authPaused
        }
    }

    suspend fun remainingCooldownMs(): Long = mutex.withLock {
        max(0L, nextAccountRequestMs - nowMs())
    }

    suspend fun authenticationRepaired() {
        mutex.withLock {
            pausedForAuthentication = false
        }
    }

    suspend fun setAuthenticationPaused(paused: Boolean) {
        mutex.withLock {
            pausedForAuthentication = paused
        }
    }

    suspend fun setSuspended(value: Boolean) {
        mutex.withLock {
            suspended = value
        }
    }

    suspend fun isAuthenticationPaused(): Boolean = mutex.withLock { pausedForAuthentication }

    suspend fun isDevicePaused(deviceId: String): Boolean = mutex.withLock { deviceId in pausedDevices }

    suspend fun resumeDevice(deviceId: String) {
        mutex.withLock {
            pausedDevices.remove(deviceId)
        }
    }

    suspend fun reset() {
        mutex.withLock {
            nextAccountRequestMs = 0L
            running = false
            pausedForAuthentication = false
            pausedDevices.clear()
            retryCounts.clear()
            suspended = false
        }
    }

    companion object {
        const val ACCOUNT_COOLDOWN_MS = 60_000L
        const val MAX_BACKOFF_MS = 3_600_000L
        private const val MAX_RETRY_EXPONENT_COUNT = 10
    }
}
