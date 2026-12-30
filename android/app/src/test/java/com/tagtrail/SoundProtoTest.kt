package com.tagtrail

import com.tagtrail.findhub.FindHubProtos
import com.tagtrail.findhub.ProtoWire
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SoundProtoTest {
    @Test
    fun encodeStartSoundRequestMatchesExecuteActionField31AndComponentZero() {
        val bytes = FindHubProtos.encodeStartSoundRequest(
            canonicId = "canonic-123",
            gcmToken = "gcm-token-abc",
            requestUuid = "req-uuid-1",
            fmdClientUuid = "client-uuid-2",
        )
        val parsed = parseExecuteAction(bytes)
        assertEquals(FindHubProtos.DEVICE_TYPE_SPOT, parsed.scopeType)
        assertEquals("canonic-123", parsed.canonicId)
        assertEquals(setOf(31), parsed.actionFields.keys)
        assertEquals(FindHubProtos.DEVICE_COMPONENT_UNSPECIFIED, parsed.actionFields[31])
        assertEquals(FindHubProtos.DEVICE_TYPE_SPOT, parsed.metadata.type)
        assertEquals("req-uuid-1", parsed.metadata.requestUuid)
        assertEquals("client-uuid-2", parsed.metadata.fmdClientUuid)
        assertEquals("gcm-token-abc", parsed.metadata.gcmRegistrationId)
        assertTrue(parsed.metadata.unknown)
        assertFalse(parsed.actionFields.containsKey(32))
    }

    @Test
    fun encodeStopSoundRequestMatchesExecuteActionField32AndComponentZero() {
        val bytes = FindHubProtos.encodeStopSoundRequest(
            canonicId = "canonic-456",
            gcmToken = "gcm-token-xyz",
            requestUuid = "req-uuid-3",
            fmdClientUuid = "client-uuid-4",
        )
        val parsed = parseExecuteAction(bytes)
        assertEquals(FindHubProtos.DEVICE_TYPE_SPOT, parsed.scopeType)
        assertEquals("canonic-456", parsed.canonicId)
        assertEquals(setOf(32), parsed.actionFields.keys)
        assertEquals(FindHubProtos.DEVICE_COMPONENT_UNSPECIFIED, parsed.actionFields[32])
        assertEquals("req-uuid-3", parsed.metadata.requestUuid)
        assertEquals("client-uuid-4", parsed.metadata.fmdClientUuid)
        assertEquals("gcm-token-xyz", parsed.metadata.gcmRegistrationId)
        assertTrue(parsed.metadata.unknown)
        assertFalse(parsed.actionFields.containsKey(31))
    }

    private data class ParsedExecuteAction(
        val scopeType: Int,
        val canonicId: String,
        val actionFields: Map<Int, Int>,
        val metadata: FindHubProtos.ExecuteActionRequestMetadata,
    )

    private fun parseExecuteAction(bytes: ByteArray): ParsedExecuteAction {
        var scopeType = 0
        var canonicId = ""
        val actionFields = mutableMapOf<Int, Int>()
        var metadata = FindHubProtos.ExecuteActionRequestMetadata()

        ProtoWire.readFields(bytes) { field, wire ->
            when (field) {
                1 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { sf, sw ->
                        when (sf) {
                            2 -> if (sw == ProtoWire.WIRE_VARINT) scopeType = readInt32() else skipField(sw)
                            3 -> if (sw == ProtoWire.WIRE_BYTES) {
                                ProtoWire.readFields(readBytes()) { df, dw ->
                                    if (df == 1 && dw == ProtoWire.WIRE_BYTES) {
                                        ProtoWire.readFields(readBytes()) { cf, cw ->
                                            if (cf == 1 && cw == ProtoWire.WIRE_BYTES) canonicId = readString() else skipField(cw)
                                        }
                                    } else {
                                        skipField(dw)
                                    }
                                }
                            } else skipField(sw)
                            else -> skipField(sw)
                        }
                    }
                } else skipField(wire)

                2 -> if (wire == ProtoWire.WIRE_BYTES) {
                    ProtoWire.readFields(readBytes()) { af, aw ->
                        if ((af == 31 || af == 32) && aw == ProtoWire.WIRE_BYTES) {
                            var component = 0 // proto3 default: DEVICE_COMPONENT_UNSPECIFIED
                            ProtoWire.readFields(readBytes()) { cf, cw ->
                                if (cf == 1 && cw == ProtoWire.WIRE_VARINT) component = readInt32() else skipField(cw)
                            }
                            actionFields[af] = component
                        } else if (aw == ProtoWire.WIRE_BYTES) {
                            readBytes()
                            actionFields[af] = -1
                        } else {
                            skipField(aw)
                        }
                    }
                } else skipField(wire)

                3 -> if (wire == ProtoWire.WIRE_BYTES) {
                    metadata = FindHubProtos.decodeActionMetadata(readBytes())
                } else skipField(wire)

                else -> skipField(wire)
            }
        }
        return ParsedExecuteAction(scopeType, canonicId, actionFields, metadata)
    }
}
