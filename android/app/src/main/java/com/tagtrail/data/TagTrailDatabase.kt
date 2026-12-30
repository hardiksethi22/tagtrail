package com.tagtrail.data

import android.content.Context
import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.withTransaction
import com.tagtrail.core.SemanticPlace
import com.tagtrail.core.Sighting
import com.tagtrail.core.SightingFingerprint
import com.tagtrail.core.SightingKind
import com.tagtrail.core.TrackerDevice

@Entity(
    tableName = "devices",
    indices = [Index(value = ["profile_id", "canonic_id"], unique = true)],
)
data class DeviceEntity(
    @PrimaryKey val id: String,
    @ColumnInfo(name = "profile_id") val profileId: String,
    @ColumnInfo(name = "canonic_id") val canonicId: String,
    val name: String,
    val network: String,
    @ColumnInfo(name = "tracking_enabled") val trackingEnabled: Boolean = false,
    @ColumnInfo(name = "last_attempt_ms") val lastAttemptMs: Long? = null,
    @ColumnInfo(name = "last_success_ms") val lastSuccessMs: Long? = null,
    @ColumnInfo(name = "last_ingestion_ms") val lastIngestionMs: Long? = null,
)

@Entity(
    tableName = "location_pings",
    indices = [
        Index(value = ["device_id", "fingerprint"], unique = true),
        Index(value = ["device_id", "effective_time_ms", "id"]),
    ],
)
data class SightingEntity(
    @PrimaryKey val id: String,
    @ColumnInfo(name = "device_id") val deviceId: String,
    @ColumnInfo(name = "report_id") val reportId: String?,
    val fingerprint: String,
    val kind: String,
    val latitude: Double?,
    val longitude: Double?,
    val altitude: Double?,
    val accuracy: Double?,
    @ColumnInfo(name = "provider_timestamp_ms") val providerTimestampMs: Long?,
    @ColumnInfo(name = "timestamp_provenance") val timestampProvenance: String,
    @ColumnInfo(name = "ingested_at_ms") val ingestedAtMs: Long,
    @ColumnInfo(name = "effective_time_ms") val effectiveTimeMs: Long,
    @ColumnInfo(name = "semantic_label") val semanticLabel: String?,
    val source: String,
)

@Entity(tableName = "semantic_places")
data class SemanticPlaceEntity(
    @PrimaryKey val id: String,
    @ColumnInfo(name = "profile_id") val profileId: String,
    @ColumnInfo(name = "device_id") val deviceId: String?,
    val label: String,
    val latitude: Double,
    val longitude: Double,
)

@Entity(
    tableName = "geocode_cache",
    primaryKeys = ["key", "locale"],
)
data class GeocodeCacheEntity(
    val key: String,
    val locale: String,
    @ColumnInfo(name = "short_label") val shortLabel: String?,
    @ColumnInfo(name = "full_address") val fullAddress: String?,
    val status: String,
    val attempts: Int,
    @ColumnInfo(name = "next_retry_ms") val nextRetryMs: Long?,
    @ColumnInfo(name = "resolved_ms") val resolvedMs: Long?,
)

@Entity(tableName = "settings")
data class SettingEntity(
    @PrimaryKey val key: String,
    val value: String,
)

@Entity(tableName = "account_state")
data class AccountStateEntity(
    @PrimaryKey val id: String = ACCOUNT_STATE_ID,
    val email: String? = null,
    @ColumnInfo(name = "not_before_ms") val notBeforeMs: Long = 0L,
    @ColumnInfo(name = "auth_paused") val authPaused: Boolean = false,
    @ColumnInfo(name = "updated_at_ms") val updatedAtMs: Long = 0L,
) {
    companion object {
        const val ACCOUNT_STATE_ID = "default"
    }
}

@Entity(
    tableName = "poll_runs",
    indices = [Index(value = ["device_id", "completed_ms"])],
)
data class PollRunEntity(
    @PrimaryKey(autoGenerate = true) val id: Long = 0L,
    @ColumnInfo(name = "device_id") val deviceId: String,
    @ColumnInfo(name = "attempt_ms") val attemptMs: Long,
    @ColumnInfo(name = "completed_ms") val completedMs: Long,
    val classification: String,
    @ColumnInfo(name = "inserted_count") val insertedCount: Int,
    @ColumnInfo(name = "error_code") val errorCode: String?,
)

@Dao
interface DeviceDao {
    @Query("SELECT * FROM devices WHERE profile_id = :profileId ORDER BY name, id")
    suspend fun getByProfile(profileId: String): List<DeviceEntity>

    @Query("SELECT * FROM devices WHERE id = :id LIMIT 1")
    suspend fun getById(id: String): DeviceEntity?

    @Query("SELECT * FROM devices WHERE profile_id = :profileId AND canonic_id = :canonicId LIMIT 1")
    suspend fun getByCanonicId(profileId: String, canonicId: String): DeviceEntity?

    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIgnore(device: DeviceEntity): Long

    @Query("UPDATE devices SET name = :name, network = :network WHERE id = :id")
    suspend fun updateMeta(id: String, name: String, network: String)

    @Query("UPDATE devices SET tracking_enabled = :enabled WHERE id = :deviceId")
    suspend fun setTracking(deviceId: String, enabled: Boolean)

    @Query("UPDATE devices SET last_ingestion_ms = CASE WHEN COALESCE(last_ingestion_ms, 0) < :ingestedAtMs THEN :ingestedAtMs ELSE last_ingestion_ms END WHERE id = :deviceId")
    suspend fun bumpLastIngestion(deviceId: String, ingestedAtMs: Long)

    @Query(
        """
        UPDATE devices SET
          last_attempt_ms = :attemptMs,
          last_success_ms = CASE WHEN :success THEN :completedMs ELSE last_success_ms END
        WHERE id = :deviceId
        """,
    )
    suspend fun recordPollTimestamps(deviceId: String, attemptMs: Long, completedMs: Long, success: Boolean)

    @Query("UPDATE devices SET last_attempt_ms = NULL, last_success_ms = NULL, last_ingestion_ms = NULL WHERE id = :deviceId")
    suspend fun clearTimestamps(deviceId: String)

    @Query(
        """
        UPDATE devices SET
          last_ingestion_ms = (SELECT MAX(ingested_at_ms) FROM location_pings WHERE location_pings.device_id = devices.id),
          last_attempt_ms = COALESCE(
            (SELECT MAX(attempt_ms) FROM poll_runs WHERE poll_runs.device_id = devices.id),
            CASE WHEN last_attempt_ms >= :sinceMs THEN last_attempt_ms ELSE NULL END
          ),
          last_success_ms = COALESCE(
            (SELECT MAX(completed_ms) FROM poll_runs WHERE poll_runs.device_id = devices.id AND error_code IS NULL),
            CASE WHEN last_success_ms >= :sinceMs THEN last_success_ms ELSE NULL END
          )
        """,
    )
    suspend fun recomputeTimestampsAfterRetention(sinceMs: Long)
}

@Dao
interface SightingDao {
    @Insert(onConflict = OnConflictStrategy.IGNORE)
    suspend fun insertIgnore(entity: SightingEntity): Long

    @Query(
        """
        SELECT * FROM location_pings
        WHERE device_id = :deviceId AND effective_time_ms >= :sinceMs
        ORDER BY effective_time_ms ASC, id ASC
        LIMIT :limit OFFSET :offset
        """,
    )
    suspend fun getObservations(deviceId: String, sinceMs: Long, limit: Int, offset: Int): List<SightingEntity>

    @Query(
        """
        SELECT * FROM location_pings
        WHERE device_id = :deviceId
          AND effective_time_ms >= :sinceMs
          AND (effective_time_ms > :afterTimeMs OR (effective_time_ms = :afterTimeMs AND id > :afterId))
        ORDER BY effective_time_ms ASC, id ASC
        LIMIT :limit
        """,
    )
    suspend fun getObservationsAfter(
        deviceId: String,
        sinceMs: Long,
        afterTimeMs: Long,
        afterId: String,
        limit: Int,
    ): List<SightingEntity>

    @Query(
        """
        SELECT * FROM location_pings
        WHERE device_id = :deviceId AND effective_time_ms >= :sinceMs
        ORDER BY effective_time_ms DESC, id DESC
        LIMIT :limit
        """,
    )
    suspend fun getLatestObservationsDesc(deviceId: String, sinceMs: Long, limit: Int): List<SightingEntity>

    @Query(
        """
        SELECT * FROM location_pings
        WHERE device_id = :deviceId
        ORDER BY effective_time_ms DESC, id DESC
        LIMIT 1
        """,
    )
    suspend fun getLatestForDevice(deviceId: String): SightingEntity?

    @Query("DELETE FROM location_pings WHERE device_id = :deviceId")
    suspend fun deleteForDevice(deviceId: String): Int

    @Query("DELETE FROM location_pings WHERE effective_time_ms < :sinceMs")
    suspend fun pruneBefore(sinceMs: Long): Int
}

@Dao
interface SemanticPlaceDao {
    @Query(
        """
        SELECT * FROM semantic_places
        WHERE profile_id = :profileId AND (device_id IS NULL OR device_id = :deviceId)
        ORDER BY CASE WHEN device_id IS NOT NULL THEN 0 ELSE 1 END, id ASC
        """,
    )
    suspend fun getForDevice(profileId: String, deviceId: String): List<SemanticPlaceEntity>

    @Query("SELECT * FROM semantic_places WHERE profile_id = :profileId ORDER BY id ASC")
    suspend fun getForProfile(profileId: String): List<SemanticPlaceEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(place: SemanticPlaceEntity)

    @Query("DELETE FROM semantic_places WHERE id = :id")
    suspend fun delete(id: String)
}

@Dao
interface GeocodeCacheDao {
    @Query("SELECT * FROM geocode_cache WHERE key = :key AND locale = :locale LIMIT 1")
    suspend fun get(key: String, locale: String): GeocodeCacheEntity?

    @Query("SELECT * FROM geocode_cache WHERE status = 'resolved' AND locale = :locale")
    suspend fun getResolvedForLocale(locale: String): List<GeocodeCacheEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(entry: GeocodeCacheEntity)

    @Query(
        """
        DELETE FROM geocode_cache
        WHERE NOT EXISTS (
          SELECT 1 FROM location_pings
          WHERE kind = 'geographic'
            AND latitude IS NOT NULL
            AND longitude IS NOT NULL
            AND replace(replace(printf('%.3f,%.3f', latitude, longitude), '-0.000,', '0.000,'), ',-0.000', ',0.000') = geocode_cache.key
        )
        """,
    )
    suspend fun pruneOrphans()
}

@Dao
interface SettingDao {
    @Query("SELECT value FROM settings WHERE key = :key LIMIT 1")
    suspend fun get(key: String): String?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun put(entity: SettingEntity)
}

@Dao
interface AccountStateDao {
    @Query("SELECT * FROM account_state WHERE id = 'default' LIMIT 1")
    suspend fun get(): AccountStateEntity?

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun put(state: AccountStateEntity)
}

@Dao
interface PollRunDao {
    @Insert
    suspend fun insert(entity: PollRunEntity)

    @Query("DELETE FROM poll_runs WHERE device_id = :deviceId")
    suspend fun deleteForDevice(deviceId: String)

    @Query("DELETE FROM poll_runs WHERE completed_ms < :sinceMs")
    suspend fun pruneBefore(sinceMs: Long)
}

@Database(
    entities = [
        DeviceEntity::class,
        SightingEntity::class,
        SemanticPlaceEntity::class,
        GeocodeCacheEntity::class,
        SettingEntity::class,
        AccountStateEntity::class,
        PollRunEntity::class,
    ],
    version = 1,
    exportSchema = false,
)
abstract class TagTrailDatabase : RoomDatabase() {
    abstract fun deviceDao(): DeviceDao
    abstract fun sightingDao(): SightingDao
    abstract fun semanticPlaceDao(): SemanticPlaceDao
    abstract fun geocodeCacheDao(): GeocodeCacheDao
    abstract fun settingDao(): SettingDao
    abstract fun accountStateDao(): AccountStateDao
    abstract fun pollRunDao(): PollRunDao

    companion object {
        const val DEMO_DB_NAME = "demo.db"
        const val LIVE_DB_NAME = "live.db"

        fun open(context: Context, dbName: String): TagTrailDatabase =
            Room.databaseBuilder(context.applicationContext, TagTrailDatabase::class.java, dbName)
                .fallbackToDestructiveMigration(dropAllTables = true)
                .build()

        fun openInMemory(context: Context): TagTrailDatabase =
            Room.inMemoryDatabaseBuilder(context.applicationContext, TagTrailDatabase::class.java)
                .allowMainThreadQueries()
                .build()
    }
}

class TagTrailStore(val db: TagTrailDatabase) {
    suspend fun upsertDevice(device: TrackerDevice) {
        db.withTransaction {
            val existingById = db.deviceDao().getById(device.id)
            val existingByCanonic = db.deviceDao().getByCanonicId(device.profileId, device.canonicId)
            when {
                existingById != null -> db.deviceDao().updateMeta(device.id, device.name, device.network)
                existingByCanonic != null -> db.deviceDao().updateMeta(existingByCanonic.id, device.name, device.network)
                else -> db.deviceDao().insertIgnore(device.toEntity())
            }
        }
    }

    suspend fun upsertDevices(devices: List<TrackerDevice>) {
        db.withTransaction {
            for (device in devices) {
                val existingById = db.deviceDao().getById(device.id)
                val existingByCanonic = db.deviceDao().getByCanonicId(device.profileId, device.canonicId)
                when {
                    existingById != null -> db.deviceDao().updateMeta(device.id, device.name, device.network)
                    existingByCanonic != null -> db.deviceDao().updateMeta(existingByCanonic.id, device.name, device.network)
                    else -> db.deviceDao().insertIgnore(device.toEntity())
                }
            }
        }
    }

    suspend fun devices(profileId: String): List<TrackerDevice> =
        db.deviceDao().getByProfile(profileId).map { it.toDomain() }

    suspend fun setTracking(deviceId: String, enabled: Boolean) {
        db.deviceDao().setTracking(deviceId, enabled)
    }

    suspend fun ingest(sightings: List<Sighting>): Int {
        for (sighting in sightings) {
            sighting.validate()
        }
        var inserted = 0
        db.withTransaction {
            for (sighting in sightings) {
                val fingerprint = SightingFingerprint.compute(sighting)
                val rowId = db.sightingDao().insertIgnore(sighting.toEntity(fingerprint))
                if (rowId != -1L) {
                    inserted += 1
                    db.deviceDao().bumpLastIngestion(sighting.deviceId, sighting.ingestedAtMs)
                }
            }
        }
        return inserted
    }

    suspend fun observations(
        deviceId: String,
        sinceMs: Long? = null,
        limit: Int = 10_000,
        offset: Int = 0,
    ): List<Sighting> {
        require(limit in 1..100_000 && offset >= 0) { "Invalid pagination" }
        return db.sightingDao().getObservations(deviceId, sinceMs ?: 0L, limit, offset).map { it.toDomain() }
    }

    suspend fun observationsAfter(
        deviceId: String,
        sinceMs: Long? = null,
        afterEffectiveTimeMs: Long,
        afterId: String,
        limit: Int = 10_000,
    ): List<Sighting> {
        require(limit in 1..100_000) { "Invalid pagination" }
        return db.sightingDao()
            .getObservationsAfter(deviceId, sinceMs ?: 0L, afterEffectiveTimeMs, afterId, limit)
            .map { it.toDomain() }
    }

    suspend fun latestObservations(
        deviceId: String,
        sinceMs: Long? = null,
        limit: Int = 1_000,
    ): List<Sighting> {
        require(limit in 1..100_000) { "Invalid pagination" }
        return db.sightingDao().getLatestObservationsDesc(deviceId, sinceMs ?: 0L, limit)
            .asReversed()
            .map { it.toDomain() }
    }

    suspend fun latestSightingsByDevice(profileId: String): Map<String, Sighting> {
        val result = linkedMapOf<String, Sighting>()
        for (device in db.deviceDao().getByProfile(profileId)) {
            db.sightingDao().getLatestForDevice(device.id)?.let {
                result[device.id] = it.toDomain()
            }
        }
        return result
    }

    suspend fun recordPoll(
        deviceId: String,
        attemptMs: Long,
        completedMs: Long,
        classification: String,
        insertedCount: Int,
        errorCode: String?,
    ) {
        db.withTransaction {
            db.pollRunDao().insert(
                PollRunEntity(
                    deviceId = deviceId,
                    attemptMs = attemptMs,
                    completedMs = completedMs,
                    classification = classification,
                    insertedCount = insertedCount,
                    errorCode = errorCode,
                ),
            )
            db.deviceDao().recordPollTimestamps(
                deviceId = deviceId,
                attemptMs = attemptMs,
                completedMs = completedMs,
                success = errorCode == null,
            )
        }
    }

    suspend fun deleteHistory(deviceId: String) {
        require(deviceId.isNotEmpty()) { "Invalid device ID" }
        db.withTransaction {
            val deleted = db.sightingDao().deleteForDevice(deviceId)
            db.pollRunDao().deleteForDevice(deviceId)
            db.deviceDao().clearTimestamps(deviceId)
            if (deleted > 0) {
                db.geocodeCacheDao().pruneOrphans()
            }
        }
    }

    suspend fun retain(sinceMs: Long) {
        db.withTransaction {
            val deleted = db.sightingDao().pruneBefore(sinceMs)
            db.pollRunDao().pruneBefore(sinceMs)
            db.deviceDao().recomputeTimestampsAfterRetention(sinceMs)
            if (deleted > 0) {
                db.geocodeCacheDao().pruneOrphans()
            }
        }
    }

    suspend fun pruneOrphanedGeocodes() {
        db.geocodeCacheDao().pruneOrphans()
    }

    suspend fun setting(key: String): String? = db.settingDao().get(key)

    suspend fun setSetting(key: String, value: String) {
        db.settingDao().put(SettingEntity(key, value))
    }

    suspend fun accountState(): AccountStateEntity =
        db.accountStateDao().get() ?: AccountStateEntity()

    suspend fun saveAccountState(
        email: String? = null,
        notBeforeMs: Long? = null,
        authPaused: Boolean? = null,
        updatedAtMs: Long = System.currentTimeMillis(),
    ) {
        db.withTransaction {
            val current = db.accountStateDao().get() ?: AccountStateEntity()
            db.accountStateDao().put(
                current.copy(
                    email = email ?: current.email,
                    notBeforeMs = notBeforeMs ?: current.notBeforeMs,
                    authPaused = authPaused ?: current.authPaused,
                    updatedAtMs = updatedAtMs,
                ),
            )
        }
    }

    suspend fun clearAccountState() {
        db.accountStateDao().put(AccountStateEntity(updatedAtMs = System.currentTimeMillis()))
    }

    suspend fun geocode(key: String, locale: String): GeocodeCacheEntity? =
        db.geocodeCacheDao().get(key, locale)

    suspend fun saveGeocode(entry: GeocodeCacheEntity) {
        db.geocodeCacheDao().upsert(entry)
    }

    suspend fun resolvedAddressesByKey(locale: String): Map<String, String> {
        val map = mutableMapOf<String, String>()
        for (entry in db.geocodeCacheDao().getResolvedForLocale(locale)) {
            val label = entry.fullAddress ?: entry.shortLabel
            if (!label.isNullOrBlank()) {
                map[entry.key] = label
            }
        }
        return map
    }

    suspend fun saveSemanticPlace(place: SemanticPlace) {
        require(
            place.label.isNotBlank() &&
                place.latitude.isFinite() &&
                place.longitude.isFinite() &&
                place.latitude in -90.0..90.0 &&
                place.longitude in -180.0..180.0,
        ) { "Invalid semantic place" }
        db.semanticPlaceDao().upsert(
            SemanticPlaceEntity(
                id = place.id,
                profileId = place.profileId,
                deviceId = place.deviceId,
                label = place.label.trim(),
                latitude = place.latitude,
                longitude = place.longitude,
            ),
        )
    }

    suspend fun semanticPlaces(profileId: String, deviceId: String?): List<SemanticPlace> {
        val rows = if (deviceId != null) {
            db.semanticPlaceDao().getForDevice(profileId, deviceId)
        } else {
            db.semanticPlaceDao().getForProfile(profileId)
        }
        return rows.map { it.toDomain() }
    }

    suspend fun deleteSemanticPlace(id: String) {
        db.semanticPlaceDao().delete(id)
    }
}

private fun TrackerDevice.toEntity() = DeviceEntity(
    id = id,
    profileId = profileId,
    canonicId = canonicId,
    name = name,
    network = network,
    trackingEnabled = trackingEnabled,
    lastAttemptMs = lastAttemptMs,
    lastSuccessMs = lastSuccessMs,
    lastIngestionMs = lastIngestionMs,
)

private fun DeviceEntity.toDomain() = TrackerDevice(
    id = id,
    profileId = profileId,
    canonicId = canonicId,
    name = name,
    network = network,
    trackingEnabled = trackingEnabled,
    lastAttemptMs = lastAttemptMs,
    lastSuccessMs = lastSuccessMs,
    lastIngestionMs = lastIngestionMs,
)

private fun Sighting.toEntity(fingerprint: String) = SightingEntity(
    id = id,
    deviceId = deviceId,
    reportId = reportId,
    fingerprint = fingerprint,
    kind = kind.rawValue,
    latitude = latitude,
    longitude = longitude,
    altitude = altitude,
    accuracy = accuracy,
    providerTimestampMs = providerTimestampMs,
    timestampProvenance = timestampProvenance,
    ingestedAtMs = ingestedAtMs,
    effectiveTimeMs = effectiveTimeMs,
    semanticLabel = semanticLabel,
    source = source,
)

private fun SightingEntity.toDomain() = Sighting(
    id = id,
    deviceId = deviceId,
    reportId = reportId,
    kind = SightingKind.fromRaw(kind),
    latitude = latitude,
    longitude = longitude,
    altitude = altitude,
    accuracy = accuracy,
    providerTimestampMs = providerTimestampMs,
    timestampProvenance = timestampProvenance,
    ingestedAtMs = ingestedAtMs,
    semanticLabel = semanticLabel,
    source = source,
)

private fun SemanticPlaceEntity.toDomain() = SemanticPlace(
    id = id,
    profileId = profileId,
    deviceId = deviceId,
    label = label,
    latitude = latitude,
    longitude = longitude,
)
