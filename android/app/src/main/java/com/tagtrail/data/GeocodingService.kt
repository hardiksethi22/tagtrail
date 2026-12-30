package com.tagtrail.data

import android.content.Context
import android.location.Address
import android.location.Geocoder
import android.os.Build
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.Locale
import kotlin.coroutines.resume

/**
 * Opt-in, rate-limited reverse geocoding backed by Room [GeocodeCacheEntity].
 * Cache keys normalize `-0.000` -> `0.000` to match SQLite orphan pruning.
 */
class GeocodingService(
    context: Context,
    private val nowMs: () -> Long = { System.currentTimeMillis() },
) {
    private val appContext = context.applicationContext
    private val mutex = Mutex()
    private var nextRequestMs = 0L

    suspend fun resolveAddress(
        store: TagTrailStore,
        sighting: Sighting,
        enabled: Boolean,
        isDemo: Boolean,
    ): String? {
        sighting.semanticLabel?.takeIf { it.isNotBlank() }?.let { return it }
        if (!enabled || isDemo || sighting.kind != SightingKind.GEOGRAPHIC) return null
        val lat = sighting.latitude ?: return null
        val lon = sighting.longitude ?: return null
        if (!Geocoder.isPresent()) return null

        val locale = Locale.getDefault()
        val localeTag = locale.toLanguageTag()
        val key = cacheKey(lat, lon)
        val currentMs = nowMs()

        val cached = store.geocode(key, localeTag)
        if (cached != null) {
            if (cached.status == STATUS_RESOLVED) return cached.shortLabel ?: cached.fullAddress
            if ((cached.nextRetryMs ?: Long.MAX_VALUE) > currentMs) return null
        }

        val attempts = (cached?.attempts ?: 0) + 1
        return mutex.withLock {
            val now = nowMs()
            if (now < nextRequestMs) return@withLock null
            val address = try {
                val resolved = geocodeOne(lat, lon, locale)
                nextRequestMs = nowMs() + REQUEST_THROTTLE_MS
                resolved
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                val failedAt = nowMs()
                nextRequestMs = failedAt + REQUEST_THROTTLE_MS
                store.saveGeocode(
                    GeocodeCacheEntity(
                        key = key,
                        locale = localeTag,
                        shortLabel = null,
                        fullAddress = null,
                        status = STATUS_FAILED,
                        attempts = attempts,
                        nextRetryMs = failedAt + FAILURE_RETRY_MS,
                        resolvedMs = null,
                    ),
                )
                return@withLock null
            }

            val resolvedAt = nowMs()
            if (address != null) {
                val shortLabel = address.featureName?.takeIf { it.isNotBlank() }
                    ?: address.locality?.takeIf { it.isNotBlank() }
                val parts = listOfNotNull(
                    address.featureName,
                    address.locality,
                    address.adminArea,
                    address.countryName,
                ).map { it.trim() }
                    .filter { it.isNotEmpty() }
                    .fold(mutableListOf<String>()) { acc, part ->
                        if (acc.lastOrNull() != part) acc.add(part)
                        acc
                    }
                val full = parts.joinToString(", ").takeIf { it.isNotEmpty() }
                store.saveGeocode(
                    GeocodeCacheEntity(
                        key = key,
                        locale = localeTag,
                        shortLabel = shortLabel,
                        fullAddress = full,
                        status = STATUS_RESOLVED,
                        attempts = attempts,
                        nextRetryMs = null,
                        resolvedMs = resolvedAt,
                    ),
                )
                shortLabel ?: full
            } else {
                store.saveGeocode(
                    GeocodeCacheEntity(
                        key = key,
                        locale = localeTag,
                        shortLabel = null,
                        fullAddress = null,
                        status = STATUS_NO_RESULT,
                        attempts = attempts,
                        nextRetryMs = resolvedAt + NO_RESULT_RETRY_MS,
                        resolvedMs = null,
                    ),
                )
                null
            }
        }
    }

    private suspend fun geocodeOne(lat: Double, lon: Double, locale: Locale): Address? {
        val geocoder = Geocoder(appContext, locale)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            suspendCancellableCoroutine { cont ->
                geocoder.getFromLocation(
                    lat,
                    lon,
                    1,
                    object : Geocoder.GeocodeListener {
                        override fun onGeocode(addresses: MutableList<Address>) {
                            if (cont.isActive) cont.resume(addresses.firstOrNull())
                        }

                        override fun onError(errorMessage: String?) {
                            if (cont.isActive) cont.resume(null)
                        }
                    },
                )
            }
        } else {
            withContext(Dispatchers.IO) {
                @Suppress("DEPRECATION")
                geocoder.getFromLocation(lat, lon, 1)?.firstOrNull()
            }
        }
    }

    companion object {
        private const val STATUS_RESOLVED = "resolved"
        private const val STATUS_NO_RESULT = "no-result"
        private const val STATUS_FAILED = "failed"
        private const val REQUEST_THROTTLE_MS = 60_000L
        private const val FAILURE_RETRY_MS = 3_600_000L
        private const val NO_RESULT_RETRY_MS = 86_400_000L

        fun cacheKey(latitude: Double, longitude: Double): String {
            val raw = String.format(Locale.US, "%.3f,%.3f", latitude, longitude)
            return raw.replace("-0.000,", "0.000,").replace(",-0.000", ",0.000")
        }
    }
}
