package com.tagtrail.core

import java.security.MessageDigest

/**
 * Computes deterministic SHA-256 fingerprints matching `Sources/TagTrailCore/Models.swift`.
 *
 * Swift's `JSONEncoder` with `.sortedKeys` omits null fields, escapes `/` as `\/`,
 * and formats integral floats without fractional digits (e.g. `18.0` -> `18` when parsed as
 * standard JSON or `Double` encoding). Wait: on Apple Foundation `JSONEncoder`, `Double(18.0)`
 * encodes as `18` and `Double(0.0)` encodes as `0`.
 */
object SightingFingerprint {
    fun compute(sighting: Sighting): String {
        sighting.validate()
        val json = if (!sighting.reportId.isNullOrEmpty()) {
            buildString {
                append('[')
                appendJsonString(sighting.deviceId)
                append(',')
                appendJsonString(sighting.source)
                append(',')
                appendJsonString(sighting.reportId)
                append(']')
            }
        } else {
            val fields = buildList<Pair<String, String>> {
                sighting.accuracy?.let { add("accuracy" to formatDouble(it)) }
                sighting.altitude?.let { add("altitude" to formatDouble(it)) }
                add("device" to quoteJsonString(sighting.deviceId))
                add("kind" to quoteJsonString(sighting.kind.rawValue))
                sighting.semanticLabel?.let { add("label" to quoteJsonString(it)) }
                sighting.latitude?.let { add("latitude" to formatDouble(it)) }
                sighting.longitude?.let { add("longitude" to formatDouble(it)) }
                add("provenance" to quoteJsonString(sighting.timestampProvenance))
                add("source" to quoteJsonString(sighting.source))
                sighting.providerTimestampMs?.let { add("timestamp" to it.toString()) }
            }.sortedBy { it.first }

            buildString {
                append('{')
                fields.forEachIndexed { index, (k, v) ->
                    if (index > 0) append(',')
                    appendJsonString(k)
                    append(':')
                    append(v)
                }
                append('}')
            }
        }

        val digest = MessageDigest.getInstance("SHA-256").digest(json.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }

    private const val TWO_POW_63 = 9223372036854775808.0 // 2^63, exact in IEEE 754 Double

    internal fun formatDouble(value: Double): String {
        val normalized = if (value == 0.0) 0.0 else value
        // Match Apple Foundation JSONEncoder output for common finite doubles:
        // integral values strictly inside [Long.MIN_VALUE, 2^63) emit without ".0".
        // Long.MAX_VALUE.toDouble() rounds up to 2^63, so using strict `< TWO_POW_63`
        // prevents saturating overflow to Long.MAX_VALUE.
        if (
            normalized.isFinite() &&
            normalized % 1.0 == 0.0 &&
            normalized >= Long.MIN_VALUE.toDouble() &&
            normalized < TWO_POW_63
        ) {
            return normalized.toLong().toString()
        }
        return normalized.toString()
    }

    private fun quoteJsonString(value: String): String = buildString { appendJsonString(value) }

    private fun StringBuilder.appendJsonString(value: String) {
        append('"')
        for (ch in value) {
            when (ch) {
                '"' -> append("\\\"")
                '\\' -> append("\\\\")
                '/' -> append("\\/")
                '\b' -> append("\\b")
                '\u000C' -> append("\\f")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> {
                    if (ch.code < 0x20) {
                        append("\\u%04x".format(ch.code))
                    } else {
                        append(ch)
                    }
                }
            }
        }
        append('"')
    }
}
