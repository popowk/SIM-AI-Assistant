package com.popowk.simai.companion;

import android.content.Context;
import android.os.SystemClock;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Locale;

/** A short-lived, locally armed, single-request pairing ceremony.
 * The client commits to its random nonce before learning the server nonce.
 * Both compare a code bound to both nonces and the actual TLS certificate.
 * Only the explicitly approved client can claim the existing credential.
 * No secrets in diagnostics, discovery, clipboard or persistent pairing state. */
final class DirectWiFiPairing {
    private static long expires;
    private static String commitment, serverNonce, clientNonce, serverPin, code;
    private static boolean approved;
    private DirectWiFiPairing() {}

    static boolean eligible(Context context) {
        return SecurePhoneBridge.isEnabled(context) && ShizukuTelephonyBridge.isReady()
                && CallMonitorService.running && "IDLE".equals(CallMonitorService.lastState);
    }

    static synchronized boolean arm(Context context) {
        cancel();
        if (!eligible(context)) return false;
        expires = SystemClock.elapsedRealtime() + 90_000L;
        return true;
    }

    static synchronized void cancel() {
        expires = 0;
        commitment = serverNonce = clientNonce = serverPin = code = null;
        approved = false;
    }

    private static boolean valid(Context context) {
        if (expires <= SystemClock.elapsedRealtime() || !eligible(context)) {
            cancel(); return false;
        }
        return true;
    }

    static synchronized boolean armed(Context context) { return valid(context); }

    static synchronized String comparison(Context context) {
        return valid(context) && !approved ? code : null;
    }

    static synchronized boolean approve(Context context, String displayedCode) {
        if (!valid(context) || approved || code == null || !code.equals(displayedCode)) return false;
        approved = true;
        return true;
    }

    private static boolean hex64(String value) { return value != null && value.matches("[a-f0-9]{64}"); }

    static String hash(String text) throws Exception {
        return hex(MessageDigest.getInstance("SHA-256").digest(text.getBytes(StandardCharsets.US_ASCII)));
    }

    private static String hex(byte[] bytes) {
        StringBuilder result = new StringBuilder();
        for (byte b : bytes) result.append(String.format(Locale.US, "%02x", b & 255));
        return result.toString();
    }

    private static boolean equalsSecret(String a, String b) {
        return a != null && b != null && MessageDigest.isEqual(
                a.getBytes(StandardCharsets.US_ASCII), b.getBytes(StandardCharsets.US_ASCII));
    }

    static final class Reply {
        final int status; final JSONObject body;
        Reply(int status, JSONObject body) { this.status = status; this.body = body; }
    }

    static synchronized Reply request(Context context, String action, JSONObject request,
                                      String actualPin, String token) throws Exception {
        if (!valid(context) || !hex64(actualPin) || !hex64(token)) return error(403, "PAIRING_CLOSED");
        String nonce = request.optString("nonce", "");
        if ("start".equals(action)) {
            String commit = request.optString("commit", "");
            if (commitment != null || !hex64(commit)) return error(409, "PAIRING_BUSY");
            byte[] bytes = new byte[32]; new SecureRandom().nextBytes(bytes);
            commitment = commit; serverNonce = hex(bytes); serverPin = actualPin;
            return new Reply(200, new JSONObject().put("serverNonce", serverNonce));
        }
        if (!equalsSecret(serverPin, actualPin) ||
                !equalsSecret(serverNonce, request.optString("serverNonce", "")) ||
                !hex64(nonce) || !equalsSecret(commitment, hash("SIMAI-pair-commit-v1:" + actualPin + ":" + nonce)))
            return error(403, "PAIRING_INVALID");
        if ("reveal".equals(action)) {
            if (clientNonce != null || approved) return error(409, "PAIRING_BUSY");
            clientNonce = nonce;
            code = hash("SIMAI-pair-code-v1:" + actualPin + ":" + nonce + ":" + serverNonce).substring(0, 8).toUpperCase(Locale.US);
            return new Reply(200, new JSONObject().put("ready", true));
        }
        if ("claim".equals(action) && equalsSecret(clientNonce, nonce)) {
            if (!approved) return new Reply(202, new JSONObject().put("pending", true));
            JSONObject body = new JSONObject().put("token", token);
            cancel();
            return new Reply(200, body);
        }
        return error(403, "PAIRING_INVALID");
    }

    private static Reply error(int status, String code) throws Exception {
        return new Reply(status, new JSONObject().put("error", code));
    }
}
