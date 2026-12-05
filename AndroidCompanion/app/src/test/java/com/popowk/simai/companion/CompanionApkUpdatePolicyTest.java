package com.popowk.simai.companion;

import org.junit.Test;
import static org.junit.Assert.*;

public final class CompanionApkUpdatePolicyTest {
    private String validate(long size, String type, String hash, long version) {
        return CompanionApkUpdatePolicy.validateRequest(
                true, true, true, false, size, type, hash, version);
    }

    private static final String HASH = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    @Test public void acceptsAuthenticatedIdleUpdateRequest() {
        assertEquals("", validate(1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
    }

    @Test public void rejectsMissingTransportAndShizukuAuthorization() {
        assertEquals("TLS_REQUIRED", CompanionApkUpdatePolicy.validateRequest(
                false, true, true, false, 1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
        assertEquals("SHIZUKU_NOT_READY", CompanionApkUpdatePolicy.validateRequest(
                true, false, true, false, 1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
    }

    @Test public void rejectsCallsAndConcurrentInstall() {
        assertEquals("CALL_ACTIVE", CompanionApkUpdatePolicy.validateRequest(
                true, true, false, false, 1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
        assertEquals("INSTALL_BUSY", CompanionApkUpdatePolicy.validateRequest(
                true, true, true, true, 1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
    }

    @Test public void rejectsInvalidOrOversizedPayloads() {
        assertEquals("INVALID_SIZE", validate(0, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
        assertEquals("INVALID_SIZE", validate(CompanionApkUpdatePolicy.MAX_APK_BYTES + 1,
                CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 50));
        assertEquals("INVALID_CONTENT_TYPE", validate(1024, "application/octet-stream", HASH, 50));
        assertEquals("INVALID_SHA256", validate(1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, "abc", 50));
        assertEquals("INVALID_VERSION", validate(1024, CompanionApkUpdatePolicy.APK_CONTENT_TYPE, HASH, 0));
    }

    @Test public void onlyStrictlyNewerVersionsAreUpdates() {
        assertEquals("UPDATE", CompanionApkUpdatePolicy.versionDecision(49, 50));
        assertEquals("CURRENT", CompanionApkUpdatePolicy.versionDecision(49, 49));
        assertEquals("DOWNGRADE", CompanionApkUpdatePolicy.versionDecision(50, 49));
        assertEquals("NOT_INSTALLED", CompanionApkUpdatePolicy.versionDecision(-1, 50));
        assertEquals("INVALID", CompanionApkUpdatePolicy.versionDecision(49, 0));
    }

    @Test public void requiresMatchingSignerEvenForAlreadyCurrentVersion() {
        assertEquals("SIGNATURE_MISMATCH", CompanionApkUpdatePolicy.authenticatedVersionDecision(50, 50, false));
        assertEquals("SIGNATURE_MISMATCH", CompanionApkUpdatePolicy.authenticatedVersionDecision(50, 51, false));
        assertEquals("CURRENT", CompanionApkUpdatePolicy.authenticatedVersionDecision(50, 50, true));
        assertEquals("UPDATE", CompanionApkUpdatePolicy.authenticatedVersionDecision(50, 51, true));
        assertEquals("DOWNGRADE", CompanionApkUpdatePolicy.authenticatedVersionDecision(50, 49, false));
    }

    @Test public void explicitTestAllowsOnlySameVersionWithMatchingSigner() {
        assertFalse(CompanionApkUpdatePolicy.permitsInstall("CURRENT", false));
        assertTrue(CompanionApkUpdatePolicy.permitsInstall("CURRENT", true));
        assertTrue(CompanionApkUpdatePolicy.permitsInstall("UPDATE", false));
        assertFalse(CompanionApkUpdatePolicy.permitsInstall("UPDATE", true));
        for (String rejection : new String[]{"DOWNGRADE", "SIGNATURE_MISMATCH", "INVALID", "NOT_INSTALLED"}) {
            assertFalse(CompanionApkUpdatePolicy.permitsInstall(rejection, true));
            assertFalse(CompanionApkUpdatePolicy.permitsInstall(rejection, false));
        }
    }

    @Test public void acceptsUppercaseSha256ButNotMalformedValues() {
        assertTrue(CompanionApkUpdatePolicy.isSha256(HASH.toUpperCase()));
        assertFalse(CompanionApkUpdatePolicy.isSha256(HASH.substring(1)));
        assertFalse(CompanionApkUpdatePolicy.isSha256(HASH.replace('a', 'z')));
    }
}
