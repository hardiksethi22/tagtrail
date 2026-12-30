package com.tagtrail.core

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

object CsvExporter {
    private val FORMULA_PREFIXES = setOf('=', '+', '-', '@', '\t', '\r')

    fun export(
        deviceName: String,
        observations: List<Sighting>,
        addresses: Map<String, String> = emptyMap(),
    ): String {
        val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        fun time(ms: Long?): String = ms?.let { iso.format(Date(it)) } ?: ""
        fun number(value: Double?): String = value?.let {
            SightingFingerprint.formatDouble(it)
        } ?: ""

        val header = "device_name,source,provider_timestamp,timestamp_provenance,ingestion_timestamp,latitude,longitude,altitude,accuracy,semantic_label,address"
        val sorted = observations.sortedWith(compareBy<Sighting> { it.effectiveTimeMs }.thenBy { it.id })
        val lines = buildList {
            add(header)
            for (row in sorted) {
                add(
                    listOf(
                        escapeCell(deviceName),
                        escapeCell(row.source),
                        time(row.providerTimestampMs),
                        escapeCell(row.timestampProvenance),
                        time(row.ingestedAtMs),
                        number(row.latitude),
                        number(row.longitude),
                        number(row.altitude),
                        number(row.accuracy),
                        escapeCell(row.semanticLabel ?: ""),
                        escapeCell(addresses[row.id] ?: ""),
                    ).joinToString(","),
                )
            }
        }
        return lines.joinToString("\r\n") + "\r\n"
    }

    internal fun escapeCell(value: String): String {
        val firstRaw = value.firstOrNull()
        val firstNonWs = value.firstOrNull { !it.isWhitespace() }
        val needsPrefix = (firstRaw != null && (firstRaw == '\t' || firstRaw == '\r')) ||
            (firstNonWs != null && firstNonWs in FORMULA_PREFIXES)
        val safe = if (needsPrefix) "'$value" else value
        return "\"" + safe.replace("\"", "\"\"") + "\""
    }
}
