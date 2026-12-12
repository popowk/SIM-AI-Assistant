package com.popowk.simai.companion;

import android.content.ComponentName;
import android.content.Context;
import android.content.ServiceConnection;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import rikka.shizuku.Shizuku;
import java.util.concurrent.atomic.AtomicInteger;

/** Companion side of the private Binder audio service. No ADB process on Mac. */
final class ShizukuAudioClient {
    // A slow UserService launch must not be destroyed at the same instant
    // as the Shizuku server's own startup timeout. Recover non-destructively first.
    private final AudioBindingRecoveryPolicy bindingRecovery = new AudioBindingRecoveryPolicy();
    private static final long PROBE_TIMEOUT_MS = 8000;
    private final AtomicInteger probeWorkers = new AtomicInteger();
    private final Context context;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final java.util.concurrent.atomic.AtomicBoolean reconcileQueued = new java.util.concurrent.atomic.AtomicBoolean();
    // Independent audio implementation revision: change only when the
    // UserService, AIDL or AudioProbe implementation changes.
    private static final int AUDIO_SERVICE_VERSION = 1;
    private static final String AUDIO_SERVICE_TAG = "simai_audio_service";
    private final Shizuku.UserServiceArgs args;
    private final Shizuku.UserServiceArgs legacyArgs;
    private boolean legacyRetired;
    private volatile IShizukuAudio service;
    private volatile boolean verified;
    private volatile boolean enabled;
    private volatile boolean shellVerified;
    private boolean shellProbing;
    private long shellProbeGeneration;
    private long nextShellProbe;
    private volatile String startupStage = "WAITING";
    private long lastForegroundRecovery;
    private boolean binding;
    private long lastBind;
    private long lastProbe;
    private boolean probing;
    private int binderFailures;
    private ServiceConnection connection;
    private long probeGeneration;

    ShizukuAudioClient(Context context) {
        this.context = context.getApplicationContext();
        ComponentName component = new ComponentName(context.getPackageName(),
                ShizukuAudioUserService.class.getName());
        // A fresh, stable key avoids reattaching to a pending record created
        // by the old APK-version-coupled service. Keep non-daemon semantics.
        args = new Shizuku.UserServiceArgs(component)
                .tag(AUDIO_SERVICE_TAG).daemon(false).processNameSuffix("simai_audio_v1")
                .version(AUDIO_SERVICE_VERSION).debuggable(false);
        legacyArgs = new Shizuku.UserServiceArgs(component)
                .daemon(false).processNameSuffix("simai_audio");
    }

    // Each bind gets its own callback identity. A delayed callback from an
    // expired request must not clear or replace the current service.
    private ServiceConnection newConnection() {
        return new ServiceConnection() {
            @Override public void onServiceConnected(ComponentName name, IBinder binder) {
                main.post(() -> {
                    if (connection != this || !enabled) return;
                    IShizukuAudio current = service;
                    if (current != null && current.asBinder().equals(binder) &&
                            current.asBinder().isBinderAlive()) return;
                    binding = false;
                    startupStage = "PROBING";
                    bindingRecovery.reset();
                    IShizukuAudio candidate = IShizukuAudio.Stub.asInterface(binder);
                    service = candidate;
                    verified = false;
                    probing = false;
                    probeGeneration++;
                    binderFailures = 0;
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                        "stage=CONNECTED waitedMs=" + Math.max(0, SystemClock.elapsedRealtime() - lastBind));
                    probe(candidate);
                });
            }
            @Override public void onServiceDisconnected(ComponentName name) {
                main.post(() -> {
                    if (connection != this) return;
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=DISCONNECTED");
                    unbind();
                    lastBind = 0;
                });
            }
        };
    }

    private void probe(IShizukuAudio candidate) {
        if (candidate == null || probing || probeWorkers.get() >= 2) return;
        probing = true; lastProbe = SystemClock.elapsedRealtime();
        long generation = ++probeGeneration;
        probeWorkers.incrementAndGet();
        main.postDelayed(() -> {
            if (generation != probeGeneration || !probing || service != candidate || !enabled) return;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                "stage=PROBE_TIMEOUT waitedMs=" + Math.max(0, SystemClock.elapsedRealtime() - lastProbe));
            unbind();
            startupStage = "PROBE_FAILED";
            lastBind = SystemClock.elapsedRealtime();
        }, PROBE_TIMEOUT_MS);
        Thread worker = new Thread(() -> {
            int result = -1;
            try { result = candidate.probe(); } catch (Throwable ignored) {}
            finally { probeWorkers.decrementAndGet(); }
            final int code = result;
            main.post(() -> {
                if (generation != probeGeneration || service != candidate || !enabled) return;
                probing = false;
                verified = code == 1;
                startupStage = verified ? "READY" : "PROBE_FAILED";
                // Retire only our obsolete, untagged audio service, once the
                // replacement is verified and the phone is known idle.
                if (verified) retireLegacyIfIdle();
                String stage;
                switch (code) {
                    case 1: stage = "READY"; break;
                    case 2: stage = "ANDROID_VERSION"; break;
                    case 3: stage = "UID"; break;
                    case 4: stage = "CONTEXT"; break;
                    case 5: stage = "AUDIO_MANAGER"; break;
                    case 6: stage = "BUFFER"; break;
                    case 7: stage = "UPLINK_API"; break;
                    case 8: stage = "UPLINK_REFLECTION"; break;
                    default: stage = "BINDER_OR_LEGACY"; break;
                }
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_PROBE", "result=" + code + " stage=" + stage);
                // Only Binder failures trigger a service rebuild. A capability
                // failure remains visible and is never treated as ready.
                binderFailures = code == -1 ? binderFailures + 1 : 0;
                if (binderFailures >= 2) {
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=PROBE_REBIND");
                    unbind();
                    lastBind = SystemClock.elapsedRealtime();
                }
            });
        }, "SIMAI-Shizuku-AudioProbe");
        worker.setDaemon(true);
        worker.start();
    }

    private void retireLegacyIfIdle() {
        if (legacyRetired || !enabled || !ShizukuTelephonyBridge.isReady() ||
                !"IDLE".equals(CallMonitorService.lastState)) return;
        try {
            android.telephony.TelephonyManager phone =
                    context.getSystemService(android.telephony.TelephonyManager.class);
            if (phone == null || phone.getCallState() != android.telephony.TelephonyManager.CALL_STATE_IDLE) return;
            Shizuku.unbindUserService(legacyArgs, null, true);
            legacyRetired = true;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=LEGACY_RETIRED");
        } catch (Throwable failure) {
            // One attempt per client lifecycle; don't disrupt working audio
            // or repeatedly call the server when legacy removal is unavailable.
            legacyRetired = true;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_UNBIND_FAILURE",
                    "stage=LEGACY_RETIRE_FAILED error=" + failure.getClass().getSimpleName());
        }
    }

    private void probeShellFallback() {
        long now = SystemClock.elapsedRealtime();
        if (shellVerified || shellProbing || now < nextShellProbe || !enabled ||
                !ShizukuTelephonyBridge.isReady() || !"IDLE".equals(CallMonitorService.lastState)) return;
        shellProbing = true;
        nextShellProbe = now + 15_000L;
        final long generation = ++shellProbeGeneration;
        AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=SHELL_FALLBACK_PROBE");
        Thread worker = new Thread(() -> {
            ShizukuShellAudio.ProbeResult result = ShizukuShellAudio.probe(context);
            main.post(() -> {
                if (generation != shellProbeGeneration) return;
                shellProbing = false;
                if (!enabled || !ShizukuTelephonyBridge.isReady() || service != null ||
                        !"IDLE".equals(CallMonitorService.lastState)) return;
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                        "stage=SHELL_FALLBACK_" + result.name());
                if (result != ShizukuShellAudio.ProbeResult.READY) return;
                // Only switch after a successful non-recording probe. Do not
                // fall back after a connected Binder reports a capability denial.
                unbind();
                shellVerified = true;
                startupStage = "READY";
            });
        }, "SIMAI-ShellAudioProbe");
        worker.setDaemon(true); worker.start();
    }

    boolean usingShellFallback() { return shellVerified && enabled && ShizukuTelephonyBridge.isReady(); }
    ShizukuShellAudio.Pipe openShellAudio(int protocol) {
        if (!usingShellFallback()) return null;
        try { return ShizukuShellAudio.open(context, protocol); }
        catch (Throwable unavailable) {
            main.post(() -> {
                shellVerified = false;
                lastBind = 0;
                startupStage = "BINDING";
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=SHELL_FALLBACK_START_FAILED");
            });
            return null;
        }
    }

    void reconcile(boolean wanted) {
        enabled = wanted;
        // Keep only one queued reconciliation, using the latest requested state.
        // Release the queue slot on entry so a newer request can follow a running task.
        if (!reconcileQueued.compareAndSet(false, true)) return;
        if (!main.post(() -> {
            reconcileQueued.set(false);
            if (!enabled || !ShizukuTelephonyBridge.isReady()) {
                shellVerified = false;
                shellProbing = false;
                shellProbeGeneration++;
                nextShellProbe = 0;
                if (connection != null || service != null || binding) unbind();
                lastBind = 0;
                startupStage = enabled ? "WAIT_PERMISSION" : "WAITING";
                return;
            }
            if (shellVerified) { startupStage = "READY"; return; }
            IShizukuAudio current = service;
            if (current != null && current.asBinder().isBinderAlive()) {
                if (verified) retireLegacyIfIdle();
                if (!verified && SystemClock.elapsedRealtime() - lastProbe >= 10000) probe(current);
                return;
            }
            if (current != null) unbind();
            long now = SystemClock.elapsedRealtime();
            if (binding) {
                long waited = Math.max(0, now - lastBind);
                if (AudioBindingRecoveryPolicy.shouldProbeFallback(waited,
                        "IDLE".equals(CallMonitorService.lastState), service != null,
                        shellProbing, shellVerified, now, nextShellProbe)) {
                    probeShellFallback();
                }
                AudioBindingRecoveryPolicy.Action action = bindingRecovery.next(waited);
                if (action == AudioBindingRecoveryPolicy.Action.PEEK) {
                    try {
                        int version = Shizuku.peekUserService(args, connection);
                        if (version < 0) startupStage = "BINDING";
                        AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                            "stage=" + (version >= 0 ? "PEEK_RUNNING" : "PEEK_MISSING") +
                            " serviceVersion=" + AUDIO_SERVICE_VERSION + " waitedMs=" + waited);
                    } catch (Throwable failure) {
                        AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND_FAILURE",
                            "stage=PEEK_FAILED error=" + failure.getClass().getSimpleName());
                    }
                } else if (action == AudioBindingRecoveryPolicy.Action.RETRY) {
                    // Same callback identity; ask the server to create or
                    // deliver the existing Binder without killing its process.
                    try {
                        Shizuku.bindUserService(args, connection);
                        AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                            "stage=REATTACH_REQUESTED serviceVersion=" + AUDIO_SERVICE_VERSION +
                            " waitedMs=" + waited);
                    } catch (Throwable failure) {
                        AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND_FAILURE",
                            "stage=REATTACH_FAILED error=" + failure.getClass().getSimpleName());
                    }
                } else if (action == AudioBindingRecoveryPolicy.Action.REBUILD) {
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                        "stage=TIMEOUT_REBUILD serviceVersion=" + AUDIO_SERVICE_VERSION + " waitedMs=" + waited);
                    unbind();
                    startupStage = "MANAGER_REQUIRED";
                    lastBind = now;
                    probeShellFallback();
                }
                return;
            }
            if (lastBind != 0 && now - lastBind < 3000) return;
            binding = true; lastBind = now;
            if (!"MANAGER_REQUIRED".equals(startupStage)) startupStage = "BINDING";
            bindingRecovery.reset();
            connection = newConnection();
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                "stage=REQUESTED serviceVersion=" + AUDIO_SERVICE_VERSION);
            try {
                // bindUserService handles matching live services itself.
                // Avoid the peek-then-bind race and duplicate registration
                // of callbacks against a stale service record.
                Shizuku.bindUserService(args, connection);
            }
            catch (Throwable failure) {
                unbind();
                startupStage = "MANAGER_REQUIRED";
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND_FAILURE", "error=" + failure.getClass().getSimpleName());
                probeShellFallback();
            }
        })) reconcileQueued.set(false);
    }
    private void unbind() {
        ServiceConnection old = connection;
        connection = null;
        service = null; verified = false; binding = false;
        probing = false; probeGeneration++; binderFailures = 0;
        bindingRecovery.reset();
        if (old == null) return;
        // Remove the remote service, then detach the local callback registry
        // explicitly. The remove=true path does not itself clear that registry
        // in the Shizuku client API. Old callbacks are also identity-filtered.
        try { Shizuku.unbindUserService(args, old, true); }
        catch (Throwable failure) {
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_UNBIND_FAILURE",
                "stage=REMOVE_FAILED error=" + failure.getClass().getSimpleName());
        }
        try { Shizuku.unbindUserService(args, old, false); }
        catch (Throwable failure) {
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_UNBIND_FAILURE",
                "stage=DETACH_FAILED error=" + failure.getClass().getSimpleName());
        }
    }
    String startupStage() { return startupStage; }

    /** Called only after the user explicitly opened the official manager and
     * returned while the phone is idle. Never revoke or grant authorization. */
    void retryAfterManager(java.util.function.BooleanSupplier idle) {
        main.post(() -> {
            long now = SystemClock.elapsedRealtime();
            if (!enabled || !idle.getAsBoolean() || !ShizukuTelephonyBridge.isReady() ||
                    ready() || (lastForegroundRecovery != 0 && now - lastForegroundRecovery < 5000)) return;
            lastForegroundRecovery = now;
            IShizukuAudio current = service;
            if (current != null && current.asBinder().isBinderAlive()) {
                if (!probing) probe(current);
                return;
            }
            startupStage = "BINDING";
            if (binding && connection != null) {
                // Keep the existing callback registration and ask the
                // official server again after its manager was foregrounded.
                try {
                    Shizuku.bindUserService(args, connection);
                    lastBind = now;
                    bindingRecovery.reset();
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                        "stage=MANAGER_RETURN_RETRY serviceVersion=" + AUDIO_SERVICE_VERSION);
                } catch (Throwable failure) {
                    startupStage = "MANAGER_REQUIRED";
                    AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND_FAILURE",
                        "stage=MANAGER_RETURN_FAILED error=" + failure.getClass().getSimpleName());
                }
            } else {
                lastBind = 0;
                reconcile(true);
            }
        });
    }

    boolean ready() {
        IShizukuAudio current = service;
        return usingShellFallback() || (enabled && verified && ShizukuTelephonyBridge.isReady() &&
                current != null && current.asBinder().isBinderAlive());
    }
    boolean start(ParcelFileDescriptor fd, int protocol) {
        IShizukuAudio current = service;
        if (!ready() || usingShellFallback() || current == null) return false;
        try { return protocol == 3 ? current.startAudioV3(fd) :
                protocol == 2 ? current.startAudioV2(fd) : current.startAudio(fd); } catch (Throwable ignored) { return false; }
    }
    void stop() { reconcile(false); }
}
