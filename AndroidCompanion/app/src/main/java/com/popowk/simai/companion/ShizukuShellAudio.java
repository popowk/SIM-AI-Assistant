package com.popowk.simai.companion;

import android.content.Context;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Method;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import rikka.shizuku.Shizuku;

/** Private process pipes, same authorized shell identity and PCM implementation.
 * A fixed app_process entry point only; never a generic remote command route. */
final class ShizukuShellAudio {
    private ShizukuShellAudio() {}

    private static Process launch(Context context, String action) throws Exception {
        if (!ShizukuTelephonyBridge.isReady()) throw new IllegalStateException("SHIZUKU_NOT_READY");
        String apk = context.getApplicationInfo().sourceDir;
        if (apk == null || !apk.startsWith("/") || !apk.endsWith(".apk"))
            throw new IllegalStateException("APK_PATH");
        String[] command = {"/system/bin/env", "CLASSPATH=" + apk,
                "/system/bin/app_process", "/system/bin",
                ShizukuShellAudioMain.class.getName(), action};
        Method method = Shizuku.class.getDeclaredMethod("newProcess",
                String[].class, String[].class, String.class);
        method.setAccessible(true);
        Process process = (Process) method.invoke(null, (Object) command, null, null);
        if (process == null) throw new IllegalStateException("PROCESS_UNAVAILABLE");
        return process;
    }

    private static void drain(InputStream stream) {
        Thread thread = new Thread(() -> {
            try (InputStream in = stream) {
                byte[] buffer = new byte[1024];
                while (in.read(buffer) != -1) {}
            } catch (Exception ignored) {}
        }, "SIMAI-ShellAudioDrain");
        thread.setDaemon(true); thread.start();
    }

    enum ProbeResult {
        READY, TIMEOUT, LAUNCH_FAILED, AUTH_LOST, UNSUPPORTED_ANDROID, WRONG_UID,
        CONTEXT_FAILED, AUDIO_MANAGER_FAILED, BUFFER_FAILED, UPLINK_UNSUPPORTED,
        UPLINK_REFLECTION_FAILED, PROCESS_FAILED
    }

    static ProbeResult classifyExit(int code) {
        switch (code) {
            case 0: return ProbeResult.READY;
            case 2: return ProbeResult.UNSUPPORTED_ANDROID;
            case 3: return ProbeResult.WRONG_UID;
            case 4: return ProbeResult.CONTEXT_FAILED;
            case 5: return ProbeResult.AUDIO_MANAGER_FAILED;
            case 6: return ProbeResult.BUFFER_FAILED;
            case 7: return ProbeResult.UPLINK_UNSUPPORTED;
            case 8: return ProbeResult.UPLINK_REFLECTION_FAILED;
            default: return ProbeResult.PROCESS_FAILED;
        }
    }

    static ProbeResult probe(Context context) {
        Process process = null;
        try {
            process = launch(context, "probe");
            drain(process.getInputStream());
            drain(process.getErrorStream());
            process.getOutputStream().close();
            // Some remote Process implementations do not implement the
            // timed wait API. Poll their standard exitValue instead.
            long deadline = android.os.SystemClock.elapsedRealtime() + 8000;
            while (android.os.SystemClock.elapsedRealtime() < deadline) {
                if (!ShizukuTelephonyBridge.isReady()) return ProbeResult.AUTH_LOST;
                try { return classifyExit(process.exitValue()); }
                catch (IllegalThreadStateException | IllegalArgumentException pending) {
                    Thread.sleep(100);
                }
            }
            return ProbeResult.TIMEOUT;
        } catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
            return ProbeResult.PROCESS_FAILED;
        } catch (Throwable unavailable) {
            return ProbeResult.LAUNCH_FAILED;
        } finally {
            if (process != null) closeProcess(process);
        }
    }

    static Pipe open(Context context, int protocol) throws Exception {
        if (protocol < 1 || protocol > 3) throw new IllegalArgumentException("PROTOCOL");
        Process process = launch(context, "stream" + protocol);
        try {
            drain(process.getErrorStream());
            return new Pipe(process);
        } catch (Throwable failure) {
            closeProcess(process);
            throw new IllegalStateException("PIPE_UNAVAILABLE");
        }
    }

    private static void closeProcess(Process process) {
        try { process.destroy(); } catch (Throwable ignored) {}
        try { if (!process.waitFor(250, TimeUnit.MILLISECONDS)) process.destroyForcibly(); }
        catch (Throwable ignored) {}
        try { process.getInputStream().close(); } catch (Throwable ignored) {}
        try { process.getOutputStream().close(); } catch (Throwable ignored) {}
        try { process.getErrorStream().close(); } catch (Throwable ignored) {}
    }

    static final class Pipe {
        private final Process process;
        private final AtomicBoolean closed = new AtomicBoolean(false);
        Pipe(Process process) { this.process = process; }
        InputStream input() { return process.getInputStream(); }
        OutputStream output() { return process.getOutputStream(); }
        void close() { if (closed.compareAndSet(false, true)) closeProcess(process); }
    }
}
