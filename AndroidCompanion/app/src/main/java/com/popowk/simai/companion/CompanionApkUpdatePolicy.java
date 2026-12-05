package com.popowk.simai.companion;

/** Pure request/version gates for the authenticated Shizuku Wi-Fi APK updater. */
final class CompanionApkUpdatePolicy {
    static final long MAX_APK_BYTES = 80L * 1024L * 1024L;
    static final String APK_CONTENT_TYPE = "application/vnd.android.package-archive";

    private CompanionApkUpdatePolicy() {}

    static String validateRequest(boolean secure, boolean shizukuReady, boolean phoneIdle,
                                  boolean installBusy, long contentLength, String contentType,
                                  String sha256, long expectedVersionCode) {
        if (!secure) return "TLS_REQUIRED";
        if (!shizukuReady) return "SHIZUKU_NOT_READY";
        if (!phoneIdle) return "CALL_ACTIVE";
        if (installBusy) return "INSTALL_BUSY";
        if (contentLength <= 0 || contentLength > MAX_APK_BYTES) return "INVALID_SIZE";
        if (!APK_CONTENT_TYPE.equalsIgnoreCase(contentType == null ? "" : contentType.trim()))
            return "INVALID_CONTENT_TYPE";
        if (!isSha256(sha256)) return "INVALID_SHA256";
        if (expectedVersionCode <= 0 || expectedVersionCode > 1_000_000L)
            return "INVALID_VERSION";
        return "";
    }

    static boolean isSha256(String value) {
        return value != null && value.matches("[a-fA-F0-9]{64}");
    }

    static String authenticatedVersionDecision(long installedVersionCode, long candidateVersionCode,
                                               boolean sameSigners) {
        String decision = versionDecision(installedVersionCode, candidateVersionCode);
        if (("CURRENT".equals(decision) || "UPDATE".equals(decision)) && !sameSigners)
            return "SIGNATURE_MISMATCH";
        return decision;
    }

    static boolean permitsInstall(String decision, boolean reinstallTest) {
        return reinstallTest ? "CURRENT".equals(decision) : "UPDATE".equals(decision);
    }

    static String versionDecision(long installedVersionCode, long candidateVersionCode) {
        if (candidateVersionCode <= 0) return "INVALID";
        if (installedVersionCode < 0) return "NOT_INSTALLED";
        if (candidateVersionCode < installedVersionCode) return "DOWNGRADE";
        if (candidateVersionCode == installedVersionCode) return "CURRENT";
        return "UPDATE";
    }
}
