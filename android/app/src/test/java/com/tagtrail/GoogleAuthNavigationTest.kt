package com.tagtrail

import com.tagtrail.ui.auth.GoogleAuthNavigation
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GoogleAuthNavigationTest {
    @Test
    fun allowsGoogleAndRegionalAuthHostsOverHttpsOnly() {
        val allowed = listOf(
            "accounts.google.com",
            "sub.accounts.google.com",
            "accounts.google.co.in",
            "accounts.google.com.au",
            "accounts.google.de",
            "myaccount.google.com",
            "myaccount.google.co.in",
            "www.google.com",
            "google.com",
            "google.co.in",
            "ogs.google.com",
            "accounts.youtube.com",
            "consent.youtube.com",
            "gds.google.com",
            "consent.google.com",
        )
        for (host in allowed) {
            assertTrue("Expected allowed host: $host", GoogleAuthNavigation.isAllowedMainFrameParts("https", host, -1))
            assertTrue("Expected allowed host on 443: $host", GoogleAuthNavigation.isAllowedMainFrameParts("https", host, 443))
        }

        assertFalse(GoogleAuthNavigation.isAllowedMainFrameParts("http", "accounts.google.com", -1))
        assertFalse(GoogleAuthNavigation.isAllowedMainFrameParts("javascript", "accounts.google.com", -1))
        assertFalse(GoogleAuthNavigation.isAllowedMainFrameParts("https", "accounts.google.com", 8443))
        assertFalse(GoogleAuthNavigation.isAllowedMainFrameParts("https", "accounts.google.com", -1, userInfo = "user"))

        val blocked = listOf(
            "evilgoogle.com",
            "google.com.evil.com",
            "accounts.google.co.evil.com",
            "accounts.google.com.evil.com",
            "myaccount.google.zz.evil.com",
            "example.com",
            "",
        )
        for (host in blocked) {
            assertFalse("Expected blocked host: $host", GoogleAuthNavigation.isAllowedMainFrameParts("https", host, -1))
        }
    }

    @Test
    fun recognizesMyAccountHostsAndRestrictsBridgeOrigins() {
        assertTrue(GoogleAuthNavigation.isMyAccountHost("myaccount.google.com"))
        assertTrue(GoogleAuthNavigation.isMyAccountHost("sub.myaccount.google.com"))
        assertTrue(GoogleAuthNavigation.isMyAccountHost("myaccount.google.co.in"))
        assertTrue(GoogleAuthNavigation.isMyAccountHost("myaccount.google.de"))
        assertFalse(GoogleAuthNavigation.isMyAccountHost("accounts.google.com"))
        assertFalse(GoogleAuthNavigation.isMyAccountHost("myaccount.google.com.evil.com"))

        assertTrue(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "accounts.google.com", -1))
        assertTrue(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "sub.accounts.google.com", 443))
        assertTrue(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "myaccount.google.com", -1))
        assertTrue(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "sub.myaccount.google.com", 443))

        assertFalse(GoogleAuthNavigation.isTrustedBridgeOrigin("http", "accounts.google.com", -1))
        assertFalse(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "accounts.google.com", 8443))
        assertFalse(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "accounts.google.co.in", -1))
        assertFalse(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "www.google.com", -1))
        assertFalse(GoogleAuthNavigation.isTrustedBridgeOrigin("https", "evilgoogle.com", -1))
    }

    @Test
    fun extractsOAuthTokenSkippingEmptyAndUnrelatedCookies() {
        assertEquals(
            "oauth2_4/abc123",
            GoogleAuthNavigation.extractOAuthTokenFromCookieHeader(
                "SID=xyz; oauth_token=; oauth_token_extra=nope; oauth_token=oauth2_4/abc123; HSID=1",
            ),
        )
        assertEquals(
            "oauth2_4/quoted",
            GoogleAuthNavigation.extractOAuthTokenFromCookieHeader("oauth_token=\"oauth2_4/quoted\""),
        )
        assertNull(GoogleAuthNavigation.extractOAuthTokenFromCookieHeader("SID=xyz; oauth_token=   ; oauth_token_v2=nope"))
        assertNull(GoogleAuthNavigation.extractOAuthTokenFromCookieHeader(null))
    }
}
