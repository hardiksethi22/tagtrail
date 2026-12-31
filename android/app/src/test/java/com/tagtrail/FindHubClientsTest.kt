package com.tagtrail

import com.tagtrail.findhub.FcmRegisterClient
import com.tagtrail.findhub.FindHubFailure
import com.tagtrail.findhub.FindHubFailureCode
import com.tagtrail.findhub.FindHubProtos
import com.tagtrail.findhub.GpsOAuthClient
import com.tagtrail.findhub.NovaClient
import com.tagtrail.findhub.SecretsJsonImporter
import com.tagtrail.findhub.SpotClient
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okio.Buffer
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.net.URLDecoder
import java.security.KeyPairGenerator
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.util.Base64
import java.util.zip.GZIPOutputStream

class FindHubClientsTest {
    private val sharedHex = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
    private val ownerHex = "202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f"

    private fun validWebPushJson(): String {
        val kpg = KeyPairGenerator.getInstance("EC").apply {
            initialize(ECGenParameterSpec("secp256r1"))
        }
        val pair = kpg.generateKeyPair()
        val pub = pair.public as ECPublicKey
        val uncompressed = ByteArray(65)
        uncompressed[0] = 0x04
        val x = toFixed32(pub.w.affineX.toByteArray())
        val y = toFixed32(pub.w.affineY.toByteArray())
        System.arraycopy(x, 0, uncompressed, 1, 32)
        System.arraycopy(y, 0, uncompressed, 33, 32)
        val enc = Base64.getUrlEncoder().withoutPadding()
        return """{
            "public": "${enc.encodeToString(uncompressed)}",
            "private": "${enc.encodeToString(pair.private.encoded)}",
            "secret": "${enc.encodeToString(ByteArray(16) { it.toByte() })}"
        }""".trimIndent()
    }

    private fun validFid(): String {
        val bytes = ByteArray(17) { it.toByte() }
        bytes[0] = 0x71.toByte()
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }

    private fun buildSecretsJson(
        androidId: String = "1234567890",
        securityToken: String = "9876543210",
        keysBlock: String = validWebPushJson(),
        sharedKeyField: String? = "\"shared_key\": \"$sharedHex\"",
        ownerKeyField: String? = "\"owner_key\": \"$ownerHex\"",
        includeConfigAndCreatedAt: Boolean = true,
    ): String {
        val extras = listOfNotNull(sharedKeyField, ownerKeyField).joinToString(",\n")
        val extrasSuffix = if (extras.isNotEmpty()) ",\n$extras" else ""
        val createdAtLine = if (includeConfigAndCreatedAt) """"created_at": 1732120000.25,""" else ""
        val configBlock = if (includeConfigAndCreatedAt) {
            ""","config": {"bundle_id": "com.google.android.apps.adm", "project_id": "proj", "vapid_key": "vapid"}"""
        } else {
            ""
        }
        return """
            {
              "username": "user@example.invalid",
              "aas_token": "aas_et/synthetic",
              "fcm_credentials": {
                "gcm": {
                  "android_id": $androidId,
                  "security_token": $securityToken,
                  "app_id": "wp:com.google.android.apps.adm#1",
                  "token": "gcm-token"
                },
                "fcm": {
                  "installation": {
                    "token": "fis-token",
                    "refresh_token": "fis-refresh",
                    "fid": "${validFid()}",
                    "expires_in": 604800,
                    $createdAtLine
                    "extra_ignored": true
                  },
                  "registration": {
                    "token": "fcm-reg-token",
                    "name": "projects/p/registrations/r"
                  }
                },
                "keys": $keysBlock
                $configBlock
              }$extrasSuffix
            }
        """.trimIndent()
    }

    @Test
    fun secretsJsonImporterValidatesBundleFormatsAndConstraints() {
        // Valid bundle with numeric android_id / security_token, created_at, and config.
        val parsed = SecretsJsonImporter.parse(buildSecretsJson()).getOrThrow()
        assertEquals("1234567890", parsed.fcmCredentials.gcm.androidId)
        assertEquals("9876543210", parsed.fcmCredentials.gcm.securityToken)
        assertEquals(1_732_120_000.25, parsed.fcmCredentials.fcm.installation.createdAt!!, 0.001)
        assertEquals("com.google.android.apps.adm", parsed.fcmCredentials.config?.bundleId)

        // Unsigned 64-bit value overflowing signed int64 (2^63) is accepted as string or integer;
        // > ULong.MAX_VALUE (2^64) is rejected.
        val aboveInt64 = SecretsJsonImporter.parse(buildSecretsJson(androidId = "\"9223372036854775808\"")).getOrThrow()
        assertEquals("9223372036854775808", aboveInt64.fcmCredentials.gcm.androidId)
        assertTrue(SecretsJsonImporter.parse(buildSecretsJson(androidId = "\"18446744073709551616\"")).isFailure)
        assertTrue(SecretsJsonImporter.parse(buildSecretsJson(securityToken = "-1")).isFailure)

        // Whitespace in hex key is rejected.
        assertTrue(SecretsJsonImporter.parse(buildSecretsJson(sharedKeyField = "\"shared_key\": \" $sharedHex\"")).isFailure)
        assertTrue(SecretsJsonImporter.parse(buildSecretsJson(sharedKeyField = "\"shared_key\": \"${sharedHex.substring(0, 16)} ${sharedHex.substring(16)}\"")).isFailure)

        // Oversized payload (> 512 KB) is rejected.
        val huge = " ".repeat(SecretsJsonImporter.MAX_BYTES + 1)
        assertTrue(SecretsJsonImporter.parse(huge).isFailure)

        // shared_key-only is valid (owner_key can be fetched from Spot).
        val sharedOnly = SecretsJsonImporter.parse(buildSecretsJson(ownerKeyField = null)).getOrThrow()
        assertNull(sharedOnly.ownerKeyHex)
        assertEquals(sharedHex, sharedOnly.sharedKeyHex)

        // Current SecretsJsonImporter rejects owner_key-only without shared_key.
        val ownerOnly = SecretsJsonImporter.parse(buildSecretsJson(sharedKeyField = null))
        assertTrue(ownerOnly.isFailure)
        assertEquals(FindHubFailureCode.AUTHENTICATION_REQUIRED, (ownerOnly.exceptionOrNull() as FindHubFailure).code)

        // Padded Base64url keys generated directly by FcmRegisterClient validate cleanly.
        val generatedKeys = FcmRegisterClient().generateWebPushKeys()
        val generatedKeysJson = """{
            "public": "${generatedKeys.public}",
            "private": "${generatedKeys.private}",
            "secret": "${generatedKeys.secret}"
        }"""
        val withGenerated = SecretsJsonImporter.parse(buildSecretsJson(keysBlock = generatedKeysJson))
        assertTrue(withGenerated.isSuccess)
    }

    @Test
    fun gpsOAuthClientParsesErrorCodesOnHttp403WithoutLeakingSecrets() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setResponseCode(403).setBody("Error=RateLimitExceeded\nToken=secret-tok\n"))
            server.enqueue(MockResponse().setResponseCode(403).setBody("Error=NeedsBrowser\nEmail=user@example.invalid\n"))
            server.enqueue(MockResponse().setResponseCode(403).setBody("Error=bad value with spaces!\n"))
            server.start()

            val client = GpsOAuthClient(
                authUrl = server.url("/auth").toString(),
                httpClient = OkHttpClient(),
            )
            try {
                client.exchangeToken("u@example.invalid", "oauth-1", "12345")
                fail("Expected RATE_LIMITED")
            } catch (e: FindHubFailure) {
                assertEquals(FindHubFailureCode.RATE_LIMITED, e.code)
                assertTrue(e.message.orEmpty().contains("gpsoauth-exchange"))
                assertTrue(e.message.orEmpty().contains("HTTP 403"))
                assertTrue(e.message.orEmpty().contains("RateLimitExceeded"))
                assertFalse(e.message.orEmpty().contains("secret-tok"))
            }

            try {
                client.exchangeToken("u@example.invalid", "oauth-2", "12345")
                fail("Expected AUTHENTICATION_REQUIRED")
            } catch (e: FindHubFailure) {
                assertEquals(FindHubFailureCode.AUTHENTICATION_REQUIRED, e.code)
                assertTrue(e.message.orEmpty().contains("NeedsBrowser"))
                assertFalse(e.message.orEmpty().contains("example.invalid"))
            }

            try {
                client.performNovaOAuth("u@example.invalid", "aas-tok", "12345")
                fail("Expected AUTHENTICATION_REQUIRED")
            } catch (e: FindHubFailure) {
                assertEquals(FindHubFailureCode.AUTHENTICATION_REQUIRED, e.code)
                assertEquals("nova-oauth: HTTP 403", e.message)
            }
        }
    }

    @Test
    fun gpsOAuthClientSendsFormParamsOmitsBlankEmailAndParsesErrors() {
        MockWebServer().use { server ->
            server.enqueue(MockResponse().setBody("Token=aas_ok\nEmail=found@example.invalid\n"))
            server.enqueue(MockResponse().setBody("Error=RateLimitExceeded\n"))
            server.enqueue(MockResponse().setBody("Error=BadAuthentication\n"))
            server.start()

            val client = GpsOAuthClient(
                authUrl = server.url("/auth").toString(),
                httpClient = OkHttpClient(),
            )
            val result = client.exchangeToken(username = "   ", oauthToken = "oauth-1", androidId = "12345")
            assertEquals("aas_ok", result.aasToken)
            assertEquals("found@example.invalid", result.email)

            val req1 = server.takeRequest()
            assertEquals(GpsOAuthClient.USER_AGENT, req1.getHeader("User-Agent"))
            val form = parseFormBody(req1.body.readUtf8())
            assertFalse(form.containsKey("Email"))
            assertEquals("oauth-1", form["Token"])
            assertEquals("12345", form["androidId"])
            assertEquals("ac2dm", form["service"])

            assertFailureCode(FindHubFailureCode.RATE_LIMITED) {
                client.exchangeToken("u@example.invalid", "oauth-2", "12345")
            }
            assertFailureCode(FindHubFailureCode.AUTHENTICATION_REQUIRED) {
                client.exchangeToken("u@example.invalid", "oauth-3", "12345")
            }
        }
    }

    @Test
    fun novaClientPostsRawProtobufWithHeadersAndEnforces4MiBGuard() {
        MockWebServer().use { server ->
            val responseProto = byteArrayOf(0x12, 0x00) // empty DevicesList entry
            server.enqueue(MockResponse().setBody(Buffer().write(responseProto)))
            server.enqueue(MockResponse().setBody(Buffer().write(ByteArray(GpsOAuthClient.MAX_RESPONSE_BYTES + 1))))
            server.start()

            val client = NovaClient(
                baseUrl = server.url("/nova/").toString(),
                httpClient = OkHttpClient(),
            )
            val payload = byteArrayOf(0x0A, 0x01, 0x02)
            val out = client.executeAction("adm-token", payload)
            assertArrayEquals(responseProto, out)

            val req = server.takeRequest()
            assertEquals("/nova/${NovaClient.SCOPE_EXECUTE_ACTION}", req.path)
            assertEquals("Bearer adm-token", req.getHeader("Authorization"))
            assertEquals(NovaClient.CONTENT_TYPE, req.getHeader("Content-Type"))
            assertEquals(NovaClient.USER_AGENT, req.getHeader("User-Agent"))
            assertArrayEquals(payload, req.body.readByteArray())

            assertFailureCode(FindHubFailureCode.PROTOCOL_ERROR) {
                client.executeAction("adm-token", payload)
            }
        }
    }

    @Test
    fun spotClientFramesHandlesGzipAndMapsGrpcStatusErrors() {
        MockWebServer().use { server ->
            val inner = FindHubProtos.encodeLocation(374_220_000, -1_220_840_000, 10)
            val gz = gzip(inner)
            val gzFrame = ByteArray(5 + gz.size).apply {
                this[0] = 1
                this[1] = ((gz.size ushr 24) and 0xFF).toByte()
                this[2] = ((gz.size ushr 16) and 0xFF).toByte()
                this[3] = ((gz.size ushr 8) and 0xFF).toByte()
                this[4] = (gz.size and 0xFF).toByte()
                System.arraycopy(gz, 0, this, 5, gz.size)
            }

            server.enqueue(
                MockResponse()
                    .addHeader("grpc-status", "0")
                    .addHeader("grpc-encoding", "gzip")
                    .setBody(Buffer().write(gzFrame)),
            )
            server.enqueue(MockResponse().addHeader("grpc-status", "16"))
            server.enqueue(MockResponse().addHeader("grpc-status", "8"))
            server.enqueue(MockResponse().addHeader("grpc-status", "14"))
            server.start()

            val client = SpotClient(
                baseUrl = server.url("/spot/").toString(),
                httpClient = OkHttpClient(),
            )
            val requestProto = FindHubProtos.encodeGetEidInfoRequest()
            val responseProto = client.postUnary(SpotClient.METHOD_GET_EID_INFO, "spot-tok", requestProto)
            assertArrayEquals(inner, responseProto)

            val req = server.takeRequest()
            assertEquals("application/grpc", req.getHeader("Content-Type"))
            assertEquals("Bearer spot-tok", req.getHeader("Authorization"))
            assertEquals("gzip", req.getHeader("Grpc-Accept-Encoding"))
            assertArrayEquals(SpotClient.frameGrpc(requestProto), req.body.readByteArray())

            try {
                client.postUnary(SpotClient.METHOD_GET_EID_INFO, "spot-tok", requestProto)
                fail("Expected AUTHENTICATION_REQUIRED")
            } catch (e: FindHubFailure) {
                assertEquals(FindHubFailureCode.AUTHENTICATION_REQUIRED, e.code)
                assertEquals("spot-grpc: gRPC status 16", e.message)
            }
            assertFailureCode(FindHubFailureCode.RATE_LIMITED) {
                client.postUnary(SpotClient.METHOD_GET_EID_INFO, "spot-tok", requestProto)
            }
            assertFailureCode(FindHubFailureCode.NETWORK_UNAVAILABLE) {
                client.postUnary(SpotClient.METHOD_GET_EID_INFO, "spot-tok", requestProto)
            }

            // Test unframeGrpc rejects mismatched compression header.
            assertFailureCode(FindHubFailureCode.PROTOCOL_ERROR) {
                SpotClient.unframeGrpc(gzFrame, grpcEncoding = null)
            }
        }
    }

    private fun parseFormBody(body: String): Map<String, String> =
        body.split('&').filter { it.isNotEmpty() }.associate { pair ->
            val idx = pair.indexOf('=')
            val k = URLDecoder.decode(pair.substring(0, idx), "UTF-8")
            val v = URLDecoder.decode(pair.substring(idx + 1), "UTF-8")
            k to v
        }

    private fun gzip(input: ByteArray): ByteArray = ByteArrayOutputStream().apply {
        GZIPOutputStream(this).use { it.write(input) }
    }.toByteArray()

    private fun toFixed32(raw: ByteArray): ByteArray = when {
        raw.size == 32 -> raw
        raw.size == 33 && raw[0] == 0.toByte() -> raw.copyOfRange(1, 33)
        raw.size < 32 -> ByteArray(32 - raw.size) + raw
        else -> raw.copyOfRange(raw.size - 32, raw.size)
    }

    private fun assertFailureCode(expected: FindHubFailureCode, block: () -> Unit) {
        try {
            block()
            fail("Expected FindHubFailure($expected)")
        } catch (e: FindHubFailure) {
            assertEquals(expected, e.code)
        }
    }
}
