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

/** Companion side of the private Binder audio service. No ADB process on Mac. */
final class ShizukuAudioClient {
    // Give Shizuku time to launch its shell-side UserService after an APK update.
    private static final long BIND_TIMEOUT_MS = 30000;
    private final Context context;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Shizuku.UserServiceArgs args;
    private volatile IShizukuAudio service;
    private volatile boolean verified;
    private volatile boolean enabled;
    private boolean binding;
    private long lastBind;
    private long lastProbe;
    private volatile boolean probing;

    ShizukuAudioClient(Context context) {
        this.context = context.getApplicationContext();
        args = new Shizuku.UserServiceArgs(new ComponentName(context.getPackageName(),
                ShizukuAudioUserService.class.getName()))
                .daemon(false).processNameSuffix("simai_audio")
                .version(BuildConfig.VERSION_CODE).debuggable(false);
    }

    private final ServiceConnection connection = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName name, IBinder binder) {
            binding = false;
            if (!enabled) return;
            IShizukuAudio candidate = IShizukuAudio.Stub.asInterface(binder);
            service = candidate;
            verified = false;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=CONNECTED");
            probe(candidate);
        }
        @Override public void onServiceDisconnected(ComponentName name) {
            service = null; verified = false; binding = false;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND", "stage=DISCONNECTED");
        }
    };

    private void probe(IShizukuAudio candidate) {
        if (candidate == null || probing) return;
        probing = true; lastProbe = SystemClock.elapsedRealtime();
        new Thread(() -> {
            int result = -1;
            try { result = candidate.probe(); } catch (Throwable ignored) {}
            if (service == candidate && enabled) {
                verified = result == 1;
                String stage;
                switch (result) {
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
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_PROBE", "result=" + result + " stage=" + stage);
            }
            probing = false;
        }, "SIMAI-Shizuku-AudioProbe").start();
    }

    void reconcile(boolean wanted) {
        enabled = wanted;
        main.post(() -> {
            if (!enabled || !ShizukuTelephonyBridge.isReady()) {
                if (service != null || binding) unbind();
                return;
            }
            IShizukuAudio current = service;
            if (current != null && current.asBinder().isBinderAlive()) {
                if (!verified && SystemClock.elapsedRealtime() - lastProbe >= 10000) probe(current);
                return;
            }
            if (current != null) unbind();
            long now = SystemClock.elapsedRealtime();
            if (binding) {
                if (now - lastBind < BIND_TIMEOUT_MS) return;
                // No callback: remove the stale registration before binding
                // again (not repeated binds against an obsolete UserService).
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                    "stage=TIMEOUT serviceVersion=" + BuildConfig.VERSION_CODE + " waitedMs=" + (now - lastBind));
                unbind();
                lastBind = now;
                return;
            }
            if (now - lastBind < 3000) return;
            binding = true; lastBind = now;
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND",
                "stage=REQUESTED serviceVersion=" + BuildConfig.VERSION_CODE);
            try { Shizuku.bindUserService(args, connection); }
            catch (Throwable failure) {
                binding = false; verified = false;
                AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_BIND_FAILURE", "error=" + failure.getClass().getSimpleName());
            }
        });
    }
    private void unbind() {
        service = null; verified = false; binding = false;
        try { Shizuku.unbindUserService(args, connection, true); }
        catch (Throwable failure) {
            AndroidDiagnostics.event(context, "SHIZUKU_AUDIO_UNBIND_FAILURE",
                "error=" + failure.getClass().getSimpleName());
        }
    }
    boolean ready() {
        IShizukuAudio current = service;
        return enabled && verified && ShizukuTelephonyBridge.isReady() &&
                current != null && current.asBinder().isBinderAlive();
    }
    boolean start(ParcelFileDescriptor fd) {
        IShizukuAudio current = service;
        if (!ready() || current == null) return false;
        try { return current.startAudio(fd); } catch (Throwable ignored) { return false; }
    }
    void stop() { reconcile(false); }
}
