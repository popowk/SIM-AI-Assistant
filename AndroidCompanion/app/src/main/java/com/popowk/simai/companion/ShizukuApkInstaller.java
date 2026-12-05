package com.popowk.simai.companion;

import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;
import android.os.SystemClock;
import android.util.Log;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.security.MessageDigest;
import java.util.Locale;
import java.util.Set;
import java.util.TreeSet;
import java.util.UUID;

/** Installs a newer or explicitly requested same-version test APK with the same package and signer. */
final class ShizukuApkInstaller {
    private static final String TAG = "SIMAIShizukuAPK";
    private static final String PACKAGE = "com.popowk.simai.companion";
    private static final long SHELL_TIMEOUT_MS = 120_000L;
    private static final int MAX_OUTPUT_BYTES = 64 * 1024;

    static final class Result {
        final boolean succeeded;
        final String code;
        final String versionName;
        final long versionCode;

        Result(boolean succeeded, String code, String versionName, long versionCode) {
            this.succeeded = succeeded;
            this.code = code;
            this.versionName = versionName == null ? "" : versionName;
            this.versionCode = versionCode;
        }
    }

    private static final class ShellResult {
        final int exitCode;
        final String stdout;
        final String stderr;
        ShellResult(int exitCode, String stdout, String stderr) {
            this.exitCode = exitCode; this.stdout = stdout; this.stderr = stderr;
        }
        String combined() { return stdout + "\n" + stderr; }
    }

    private ShizukuApkInstaller() {}

    private static volatile java.util.function.BooleanSupplier preparationGuard;
    private static volatile boolean manualConfirmationRequired;
    static boolean manualConfirmationRequired() { return manualConfirmationRequired; }
    static boolean preparationAllowed() {
        java.util.function.BooleanSupplier guard = preparationGuard;
        try { return guard != null && guard.getAsBoolean(); }
        catch (Throwable unavailable) { return false; }
    }

    static Result install(Context context, File apk, long expectedSize,
                          String expectedSha256, long expectedVersionCode,
                          java.util.function.BooleanSupplier stillAllowed, boolean reinstallTest) {
        manualConfirmationRequired = false;
        if (context == null || apk == null || !ShizukuTelephonyBridge.isReady())
            return fail("SHIZUKU_NOT_READY");
        if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
        if (!apk.isFile() || expectedSize <= 0 || apk.length() != expectedSize ||
                expectedSize > CompanionApkUpdatePolicy.MAX_APK_BYTES ||
                !CompanionApkUpdatePolicy.isSha256(expectedSha256) ||
                expectedVersionCode <= 0) return fail("INVALID_APK");

        PackageManager pm = context.getPackageManager();
        int flags = Build.VERSION.SDK_INT >= 28
                ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
        PackageInfo candidate;
        PackageInfo installed;
        long candidateCode = -1;
        try {
            candidate = pm.getPackageArchiveInfo(apk.getAbsolutePath(), flags);
            if (candidate == null || !PACKAGE.equals(candidate.packageName))
                return fail("PACKAGE_MISMATCH");
            candidateCode = versionCode(candidate);
            if (candidateCode != expectedVersionCode)
                return fail("VERSION_METADATA_MISMATCH");
            try {
                installed = pm.getPackageInfo(PACKAGE, flags);
            } catch (PackageManager.NameNotFoundException missing) {
                return fail("NOT_INSTALLED");
            }
            long installedCode = versionCode(installed);
            String decision = CompanionApkUpdatePolicy.authenticatedVersionDecision(
                    installedCode, candidateCode, sameSigners(candidate, installed));
            if ("SIGNATURE_MISMATCH".equals(decision)) return fail("SIGNATURE_MISMATCH");
            if (reinstallTest && !"CURRENT".equals(decision)) return fail("TEST_VERSION_MISMATCH");
            if ("CURRENT".equals(decision) && !reinstallTest)
                return new Result(true, "ALREADY_CURRENT", installed.versionName, installedCode);
            if (!CompanionApkUpdatePolicy.permitsInstall(decision, reinstallTest)) return fail("VERSION_DOWNGRADE");
        } catch (Throwable failure) {
            Log.w(TAG, "APK metadata validation failed", failure);
            return fail("APK_METADATA_INVALID");
        }

        String remotePath = "/data/local/tmp/simai-companion-" +
                UUID.randomUUID().toString().replace("-", "") + ".apk";
        String stageScript = "umask 077; cat > '" + remotePath + "' && chmod 600 '" +
                remotePath + "' && sha256sum '" + remotePath + "'";
        android.os.PowerManager.WakeLock screenLock = null;
        try {
            ShellResult staged = runShell(new String[]{"sh", "-c", stageScript}, apk, 45_000L);
            if (staged.exitCode != 0 ||
                    !staged.stdout.trim().toLowerCase(Locale.US).startsWith(expectedSha256.toLowerCase(Locale.US))) {
                return fail("STAGE_OR_HASH_FAILED");
            }

            // Recheck idle state and trust after staging, immediately before committing.
            if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
            android.app.KeyguardManager keyguard = context.getSystemService(android.app.KeyguardManager.class);
            android.os.PowerManager power = context.getSystemService(android.os.PowerManager.class);
            if (keyguard == null || power == null) return fail("SCREEN_PREPARATION_FAILED");
            if (keyguard.isKeyguardLocked() &&
                    (keyguard.isDeviceSecure() || keyguard.isKeyguardSecure())) {
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=SECURE_KEYGUARD");
                return fail("SECURE_KEYGUARD");
            }
            // A bounded wake lock keeps short screen timeouts from interrupting
            // ordinary installer UI. Released on all exits or process death.
            screenLock = power.newWakeLock(android.os.PowerManager.SCREEN_BRIGHT_WAKE_LOCK |
                    android.os.PowerManager.ACQUIRE_CAUSES_WAKEUP, "SIMAI:APKUpdate");
            screenLock.setReferenceCounted(false);
            screenLock.acquire(145_000L);
            AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=WAKE_REQUESTED");
            long wakeDeadline = SystemClock.elapsedRealtime() + 2500L;
            while (!power.isInteractive() && SystemClock.elapsedRealtime() < wakeDeadline) {
                if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
                Thread.sleep(100);
            }
            if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
            if (keyguard.isKeyguardLocked()) {
                if (keyguard.isDeviceSecure() || keyguard.isKeyguardSecure()) return fail("SECURE_KEYGUARD");
                // The already-authorized Android shell can ask WindowManager
                // to dismiss a non-secure keyguard without a focused Activity.
                // This is a platform request, not a lock-screen bypass.
                try {
                    ShellResult dismiss = runShell(new String[]{"wm", "dismiss-keyguard"}, null, 3000L);
                    AndroidDiagnostics.event(context, "WIFI_APK_UPDATE",
                            "stage=SYSTEM_DISMISS_REQUEST exit=" + dismiss.exitCode);
                } catch (Exception unavailable) {
                    AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=SYSTEM_DISMISS_UNAVAILABLE");
                }
                long dismissDeadline = SystemClock.elapsedRealtime() + 1500L;
                while (keyguard.isKeyguardLocked() && SystemClock.elapsedRealtime() < dismissDeadline) {
                    if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
                    if (keyguard.isDeviceSecure() || keyguard.isKeyguardSecure()) return fail("SECURE_KEYGUARD");
                    Thread.sleep(100);
                }
            }
            if (keyguard.isKeyguardLocked()) {
                if (keyguard.isDeviceSecure() || keyguard.isKeyguardSecure()) return fail("SECURE_KEYGUARD");
                if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
                preparationGuard = stillAllowed;
                ShellResult launch = runShell(new String[]{"am", "start", "--user", "current",
                        "-n", PACKAGE + "/.UpdatePreparationActivity"}, null, 4000L);
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE",
                        "stage=KEYGUARD_HELPER_REQUEST exit=" + launch.exitCode);
                if (launch.exitCode != 0 || launch.combined().contains("Error")) {
                    AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=KEYGUARD_HELPER_FAILED");
                    return fail("SCREEN_PREPARATION_FAILED");
                }
            }
            long screenDeadline = SystemClock.elapsedRealtime() + 9000L;
            while (!power.isInteractive() || keyguard.isKeyguardLocked()) {
                if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
                if (keyguard.isKeyguardLocked() &&
                        (keyguard.isDeviceSecure() || keyguard.isKeyguardSecure())) return fail("SECURE_KEYGUARD");
                if (SystemClock.elapsedRealtime() >= screenDeadline) {
                    AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=SCREEN_NOT_READY");
                    return fail("SCREEN_PREPARATION_FAILED");
                }
                Thread.sleep(150);
            }
            preparationGuard = null;
            AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=SCREEN_READY");
            if (!stillAllowed.getAsBoolean()) return fail("CALL_OR_TRUST_CHANGED");
            // The OS may kill this app during pm install. The new package's
            // MY_PACKAGE_REPLACED receiver restores its opted-in monitor.
            // A shell-side service start is an additional best-effort fallback.
            String installScript = "pm install -r --user current '" + remotePath +
                    "'; status=$?; rm -f '" + remotePath + "'; " +
                    "if [ \"$status\" -eq 0 ]; then am start-foreground-service -n " +
                    PACKAGE + "/.CallMonitorService >/dev/null 2>&1; fi; exit \"$status\"";
            java.util.concurrent.atomic.AtomicBoolean confirming = new java.util.concurrent.atomic.AtomicBoolean(true);
            Object confirmationGate = new Object();
            Thread confirmation = new Thread(() -> {
                long deadline = SystemClock.elapsedRealtime() + 100_000L;
                while (confirming.get() && SystemClock.elapsedRealtime() < deadline) {
                    try {
                        Thread.sleep(1000);
                        if (!confirming.get() || !stillAllowed.getAsBoolean()) return;
                        ShellResult scan = runShell(new String[]{"sh", "-c", CompanionInstallConfirmation.SCANNER}, null, 7000L);
                        if (scan.exitCode == 0 && "MANUAL_CONFIRMATION".equals(scan.stdout.trim())) {
                            if (!manualConfirmationRequired) {
                                manualConfirmationRequired = true;
                                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=MANUAL_CONFIRMATION_REQUIRED");
                            }
                            continue;
                        }
                        String[] fields = scan.stdout.trim().split("\\s+");
                        if (scan.exitCode != 0 || fields.length != 3 ||
                                !CompanionInstallConfirmation.isInstaller(fields[0])) continue;
                        int x = Integer.parseInt(fields[1]), y = Integer.parseInt(fields[2]);
                        if (x < 0 || x > 10000 || y < 0 || y > 10000) continue;
                        synchronized (confirmationGate) {
                            if (!confirming.get() || !stillAllowed.getAsBoolean()) return;
                            String click = "focus=$(dumpsys window windows | grep -m 1 'mCurrentFocus=' || true); " +
                                    "printf '%s\\n' \"$focus\" | grep -Fq ' " + fields[0] + "/' && input tap " + x + " " + y;
                            ShellResult tapped = runShell(new String[]{"sh", "-c", click}, null, 4000L);
                            AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=ORDINARY_CONFIRMATION exit=" + tapped.exitCode);
                        }
                        return; // One verified ordinary confirmation at most.
                    } catch (InterruptedException stopped) {
                        Thread.currentThread().interrupt();
                        return;
                    } catch (Throwable unavailable) {
                        if (!confirming.get()) return;
                    }
                }
            }, "SIMAI-APK-Confirmation");
            confirmation.setDaemon(true);
            confirmation.start();
            ShellResult installedResult;
            try {
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=INSTALL_SUBMITTED");
                installedResult = runShell(new String[]{"sh", "-c", installScript}, null, SHELL_TIMEOUT_MS);
            } finally {
                synchronized (confirmationGate) { confirming.set(false); }
                confirmation.interrupt();
                try { confirmation.join(1000); } catch (InterruptedException stopped) {
                    Thread.currentThread().interrupt();
                }
            }
            String output = installedResult.combined();
            if (installedResult.exitCode != 0 || !installedResult.stdout.contains("Success")) {
                if (output.contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE")) return fail("SIGNATURE_MISMATCH");
                if (output.contains("INSTALL_FAILED_VERSION_DOWNGRADE")) return fail("VERSION_DOWNGRADE");
                if (output.contains("INSTALL_FAILED_INSUFFICIENT_STORAGE")) return fail("STORAGE_FULL");
                if (output.contains("INSTALL_FAILED_USER_RESTRICTED"))
                    return fail(manualConfirmationRequired ? "INSTALL_CONFIRMATION_REQUIRED" : "INSTALL_BLOCKED");
                if (manualConfirmationRequired) return fail("INSTALL_CONFIRMATION_REQUIRED");
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=INSTALL_FAILED exit=" + installedResult.exitCode);
                Log.w(TAG, "Shizuku package install failed: exit=" + installedResult.exitCode);
                return fail("INSTALL_FAILED");
            }

            try {
                PackageInfo verified = pm.getPackageInfo(PACKAGE, flags);
                long verifiedCode = versionCode(verified);
                if (verifiedCode != candidateCode || !sameSigners(candidate, verified) ||
                        (reinstallTest && verified.lastUpdateTime <= installed.lastUpdateTime))
                    return fail("INSTALL_VERIFY_FAILED");
                return new Result(true, "INSTALLED", verified.versionName, verifiedCode);
            } catch (Throwable verificationPending) {
                // Replacing this package may stop the process before it can
                // re-read PackageManager. The Mac verifies via GET /app/version.
                return new Result(false, "INSTALL_SENT_VERIFY_PENDING", "", candidateCode);
            }
        } catch (Throwable failure) {
            Log.w(TAG, "Shizuku APK install transport failed: " + failure.getClass().getSimpleName());
            return fail("SHELL_OPERATION_FAILED");
        } finally {
            preparationGuard = null;
            manualConfirmationRequired = false;
            if (screenLock != null && screenLock.isHeld()) {
                try { screenLock.release(); } catch (RuntimeException ignored) {}
            }
            try { runShell(new String[]{"rm", "-f", remotePath}, null, 5000L); }
            catch (Throwable ignored) {}
        }
    }

    static long versionCode(PackageInfo info) {
        if (info == null) return -1;
        return Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode;
    }

    private static boolean sameSigners(PackageInfo left, PackageInfo right) throws Exception {
        Set<String> a = signerDigests(left);
        Set<String> b = signerDigests(right);
        return !a.isEmpty() && a.equals(b);
    }

    private static Set<String> signerDigests(PackageInfo info) throws Exception {
        Signature[] signatures = null;
        if (Build.VERSION.SDK_INT >= 28 && info.signingInfo != null) {
            signatures = info.signingInfo.getApkContentsSigners();
        } else if (info.signatures != null) {
            signatures = info.signatures;
        }
        if (signatures == null || signatures.length == 0) return java.util.Collections.emptySet();
        Set<String> result = new TreeSet<>();
        MessageDigest digest = MessageDigest.getInstance("SHA-256");
        for (Signature signature : signatures) {
            result.add(hex(digest.digest(signature.toByteArray())));
        }
        return result;
    }

    private static String hex(byte[] bytes) {
        StringBuilder out = new StringBuilder(bytes.length * 2);
        for (byte value : bytes) out.append(String.format(Locale.US, "%02x", value & 0xff));
        return out.toString();
    }

    private static Result fail(String code) { return new Result(false, code, "", -1); }

    private static Process startShellProcess(String[] command) throws Exception {
        if (!ShizukuTelephonyBridge.isReady()) throw new SecurityException("SHIZUKU_NOT_READY");
        Method method = rikka.shizuku.Shizuku.class.getDeclaredMethod(
                "newProcess", String[].class, String[].class, String.class);
        method.setAccessible(true);
        return (Process) method.invoke(null, (Object) command, null, null);
    }

    private static ShellResult runShell(String[] command, File input, long timeoutMs) throws Exception {
        Process process = startShellProcess(command);
        ByteArrayOutputStream stdout = new ByteArrayOutputStream();
        ByteArrayOutputStream stderr = new ByteArrayOutputStream();
        Thread outReader = drain(process.getInputStream(), stdout, "SIMAI-APK-stdout");
        Thread errReader = drain(process.getErrorStream(), stderr, "SIMAI-APK-stderr");
        Thread writer = null;
        if (input != null) {
            writer = new Thread(() -> {
                try (FileInputStream source = new FileInputStream(input);
                     OutputStream target = process.getOutputStream()) {
                    byte[] buffer = new byte[64 * 1024];
                    int count;
                    while ((count = source.read(buffer)) >= 0) {
                        if (count > 0) target.write(buffer, 0, count);
                    }
                    target.flush();
                } catch (Exception failure) {
                    Log.w(TAG, "APK staging stream failed: " + failure.getClass().getSimpleName());
                    try { process.destroyForcibly(); } catch (Throwable ignored) {}
                }
            }, "SIMAI-APK-upload");
            writer.setDaemon(true);
            writer.start();
        } else {
            try { process.getOutputStream().close(); } catch (Exception ignored) {}
        }

        long deadline = SystemClock.elapsedRealtime() + timeoutMs;
        boolean finished = false;
        int exit = -1;
        while (SystemClock.elapsedRealtime() < deadline) {
            try {
                exit = process.exitValue();
                finished = true;
                break;
            } catch (IllegalArgumentException running) {
                try { Thread.sleep(50); }
                catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
        }
        if (!finished) {
            try { process.destroyForcibly(); } catch (Throwable ignored) {}
            if (writer != null) writer.join(1000);
            throw new java.util.concurrent.TimeoutException("Shizuku shell operation timed out");
        }
        if (writer != null) writer.join(2000);
        outReader.join(1000);
        errReader.join(1000);
        return new ShellResult(exit, stdout.toString("UTF-8"), stderr.toString("UTF-8"));
    }

    private static Thread drain(java.io.InputStream stream, ByteArrayOutputStream output, String name) {
        Thread thread = new Thread(() -> {
            try (java.io.InputStream input = stream) {
                byte[] buffer = new byte[4096];
                int count;
                while ((count = input.read(buffer)) >= 0) {
                    if (count == 0) continue;
                    synchronized (output) {
                        int remaining = MAX_OUTPUT_BYTES - output.size();
                        if (remaining > 0) output.write(buffer, 0, Math.min(remaining, count));
                    }
                }
            } catch (Exception ignored) {}
        }, name);
        thread.setDaemon(true);
        thread.start();
        return thread;
    }
}
