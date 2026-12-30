package com.tagtrail.findhub

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Minimal, strict protobuf wire encoder and decoder supporting proto2/proto3 primitives
 * without pulling in protoc codegen or reflection.
 */
object ProtoWire {
    const val WIRE_VARINT = 0
    const val WIRE_FIXED64 = 1
    const val WIRE_BYTES = 2
    const val WIRE_START_GROUP = 3
    const val WIRE_END_GROUP = 4
    const val WIRE_FIXED32 = 5

    class Writer {
        private val out = ByteArrayOutputStream()

        fun writeTag(fieldNumber: Int, wireType: Int) {
            require(fieldNumber > 0) { "Field number must be positive: $fieldNumber" }
            writeRawVarint(((fieldNumber.toLong() shl 3) or wireType.toLong()))
        }

        fun writeRawVarint(value: Long) {
            var v = value
            while (true) {
                if ((v and 0x7FL.inv()) == 0L) {
                    out.write(v.toInt())
                    return
                }
                out.write(((v.toInt() and 0x7F) or 0x80))
                v = v ushr 7
            }
        }

        fun writeInt32(fieldNumber: Int, value: Int, writeZero: Boolean = false) {
            if (value == 0 && !writeZero) return
            writeTag(fieldNumber, WIRE_VARINT)
            // Negative int32 encodes as 10-byte sign-extended varint in protobuf.
            writeRawVarint(value.toLong())
        }

        fun writeUInt32(fieldNumber: Int, value: Long, writeZero: Boolean = false) {
            val masked = value and 0xFFFF_FFFFL
            if (masked == 0L && !writeZero) return
            writeTag(fieldNumber, WIRE_VARINT)
            writeRawVarint(masked)
        }

        fun writeInt64(fieldNumber: Int, value: Long, writeZero: Boolean = false) {
            if (value == 0L && !writeZero) return
            writeTag(fieldNumber, WIRE_VARINT)
            writeRawVarint(value)
        }

        fun writeBool(fieldNumber: Int, value: Boolean, writeFalse: Boolean = false) {
            if (!value && !writeFalse) return
            writeTag(fieldNumber, WIRE_VARINT)
            out.write(if (value) 1 else 0)
        }

        fun writeEnum(fieldNumber: Int, value: Int, writeZero: Boolean = false) {
            writeInt32(fieldNumber, value, writeZero)
        }

        fun writeFixed64(fieldNumber: Int, value: Long, writeZero: Boolean = false) {
            if (value == 0L && !writeZero) return
            writeTag(fieldNumber, WIRE_FIXED64)
            val buf = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putLong(value)
            out.write(buf.array())
        }

        fun writeSFixed32(fieldNumber: Int, value: Int, writeZero: Boolean = false) {
            if (value == 0 && !writeZero) return
            writeTag(fieldNumber, WIRE_FIXED32)
            val buf = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(value)
            out.write(buf.array())
        }

        fun writeFloat(fieldNumber: Int, value: Float, writeZero: Boolean = false) {
            if (value == 0f && !writeZero) return
            writeSFixed32(fieldNumber, java.lang.Float.floatToRawIntBits(value), writeZero = true)
        }

        fun writeBytes(fieldNumber: Int, value: ByteArray, writeEmpty: Boolean = false) {
            if (value.isEmpty() && !writeEmpty) return
            writeTag(fieldNumber, WIRE_BYTES)
            writeRawVarint(value.size.toLong())
            out.write(value)
        }

        fun writeString(fieldNumber: Int, value: String, writeEmpty: Boolean = false) {
            if (value.isEmpty() && !writeEmpty) return
            writeBytes(fieldNumber, value.toByteArray(Charsets.UTF_8), writeEmpty)
        }

        fun writeMessage(fieldNumber: Int, writeEmpty: Boolean = false, build: Writer.() -> Unit) {
            val nested = Writer().apply(build).toByteArray()
            if (nested.isEmpty() && !writeEmpty) return
            writeBytes(fieldNumber, nested, writeEmpty = true)
        }

        fun writeMessageBytes(fieldNumber: Int, encoded: ByteArray, writeEmpty: Boolean = false) {
            writeBytes(fieldNumber, encoded, writeEmpty)
        }

        fun toByteArray(): ByteArray = out.toByteArray()
    }

    class Reader(private val data: ByteArray, private var pos: Int = 0, private val end: Int = data.size) {
        private var lastFieldNumber: Int = 0

        fun hasRemaining(): Boolean = pos < end

        fun readTag(): Pair<Int, Int>? {
            if (pos >= end) return null
            val tag = readVarint()
            if ((tag and 0xFFFF_FFFFL.inv()) != 0L) {
                throw IllegalArgumentException("Invalid protobuf field tag")
            }
            val fieldNumber = (tag ushr 3).toInt()
            val wireType = (tag and 0x07L).toInt()
            if (fieldNumber <= 0) {
                throw IllegalArgumentException("Invalid protobuf field tag")
            }
            lastFieldNumber = fieldNumber
            return fieldNumber to wireType
        }

        fun readVarint(): Long {
            var result = 0L
            var shift = 0
            while (shift < 64) {
                if (pos >= end) throw IllegalArgumentException("Truncated varint")
                val b = data[pos++].toInt() and 0xFF
                if (shift == 63 && b > 1) {
                    throw IllegalArgumentException("Varint overflow")
                }
                result = result or ((b and 0x7F).toLong() shl shift)
                if ((b and 0x80) == 0) return result
                shift += 7
            }
            throw IllegalArgumentException("Varint exceeds 10 bytes")
        }

        fun readInt32(): Int = readVarint().toInt()
        fun readUInt32(): Long = readVarint() and 0xFFFF_FFFFL
        fun readInt64(): Long = readVarint()
        fun readBool(): Boolean = readVarint() != 0L

        fun readFixed64(): Long {
            requireRemaining(8)
            val value = ByteBuffer.wrap(data, pos, 8).order(ByteOrder.LITTLE_ENDIAN).long
            pos += 8
            return value
        }

        fun readSFixed32(): Int {
            requireRemaining(4)
            val value = ByteBuffer.wrap(data, pos, 4).order(ByteOrder.LITTLE_ENDIAN).int
            pos += 4
            return value
        }

        fun readFloat(): Float = java.lang.Float.intBitsToFloat(readSFixed32())

        fun readBytes(): ByteArray {
            val lenLong = readVarint()
            if (lenLong < 0L || lenLong > (end - pos).toLong()) {
                throw IllegalArgumentException("Length-delimited field out of bounds")
            }
            val len = lenLong.toInt()
            val slice = data.copyOfRange(pos, pos + len)
            pos += len
            return slice
        }

        fun readString(): String = readBytes().toString(Charsets.UTF_8)

        fun skipField(wireType: Int, groupFieldNumber: Int = 0, depth: Int = 0) {
            when (wireType) {
                WIRE_VARINT -> readVarint()
                WIRE_FIXED64 -> {
                    requireRemaining(8)
                    pos += 8
                }
                WIRE_BYTES -> {
                    val lenLong = readVarint()
                    if (lenLong < 0L || lenLong > (end - pos).toLong()) {
                        throw IllegalArgumentException("Skipped length-delimited field out of bounds")
                    }
                    pos += lenLong.toInt()
                }
                WIRE_START_GROUP -> {
                    if (depth >= MAX_DEPTH) {
                        throw IllegalArgumentException("Protobuf nesting depth exceeded")
                    }
                    val expectedField = if (groupFieldNumber > 0) groupFieldNumber else lastFieldNumber
                    while (true) {
                        val (innerField, innerWire) = readTag()
                            ?: throw IllegalArgumentException("Unterminated group")
                        if (innerWire == WIRE_END_GROUP) {
                            if (expectedField > 0 && innerField != expectedField) {
                                throw IllegalArgumentException("Mismatched end group field number")
                            }
                            break
                        }
                        skipField(innerWire, innerField, depth + 1)
                    }
                }
                WIRE_END_GROUP -> throw IllegalArgumentException("Unexpected end group")
                WIRE_FIXED32 -> {
                    requireRemaining(4)
                    pos += 4
                }
                else -> throw IllegalArgumentException("Unsupported wire type: $wireType")
            }
        }

        private fun requireRemaining(count: Int) {
            if (end - pos < count) throw IllegalArgumentException("Truncated protobuf field")
        }
    }

    const val MAX_DEPTH = 64

    private val nestingDepth = object : ThreadLocal<Int>() {
        override fun initialValue(): Int = 0
    }

    inline fun encode(build: Writer.() -> Unit): ByteArray = Writer().apply(build).toByteArray()

    fun readFields(data: ByteArray, onField: Reader.(fieldNumber: Int, wireType: Int) -> Unit) {
        val currentDepth = nestingDepth.get() ?: 0
        if (currentDepth >= MAX_DEPTH) {
            throw IllegalArgumentException("Protobuf nesting depth exceeded")
        }
        nestingDepth.set(currentDepth + 1)
        try {
            val reader = Reader(data)
            while (true) {
                val (fieldNumber, wireType) = reader.readTag() ?: break
                reader.onField(fieldNumber, wireType)
            }
        } finally {
            nestingDepth.set(currentDepth)
        }
    }

    fun encodeRawVarint(value: Long): ByteArray {
        val writer = Writer()
        writer.writeRawVarint(value)
        return writer.toByteArray()
    }
}
