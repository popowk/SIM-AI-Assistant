package com.popowk.simai.companion;

import android.content.Context;
import android.Manifest;
import android.content.pm.PackageManager;
import android.telecom.TelecomManager;
import android.telephony.TelephonyManager;
import android.util.Log;
import android.util.AtomicFile;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.BufferedReader;
import java.io.InputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.RejectedExecutionException;

/**
 * Tiny read-only call-state endpoint, available only on Android loopback.
 * The Mac reaches it through an explicitly authorized USB adb forward.
 * A random per-install token remains in the app's private data directory.
 */
final class PhoneEventBridge {
    static final int PORT = 18764;
    private static final int MAX_EVENTS = 64;
    private final String session = UUID.randomUUID().toString();
    private final AtomicFile snapshotFile;
    private final Context context;
    private ScheduledExecutorService heartbeat;
    private ScheduledExecutorService wirelessWorker;
    // Only the wireless worker performs Shizuku/Binder and TLS operations.
    // Snapshot and call-state threads consume cached health, never wait on it.
    private volatile boolean cachedShizukuReady;
    private volatile boolean cachedWiFiListening;
    private volatile boolean cachedShizukuAudioReady;
    private volatile String cachedAudioStartupStage = "WAITING";
    private final String token;
    private final SecurePhoneBridge secureBridge;
    private final List<CallEvent> events = new ArrayList<>();
    private volatile boolean active;
    private volatile boolean apkInstallInProgress;
    private volatile String lastState = "UNKNOWN";
    private volatile int trackedSubscription = -1;
    private int sequence = 0;
    // RAM only; protected by events lock. Never included in disk snapshots.
    private String currentCallerNumber;
    private volatile ServerSocket listener;
    private Thread worker;
    private ThreadPoolExecutor requests;
    private final File privateAnswerRequest;
    private final File privateAnswerResult;
    private ScheduledExecutorService privateAnswerPoller;
    private ScheduledExecutorService stateQueryWorker;
    private final Object snapshotWriteLock = new Object();
    // Only the snapshot writer updates this monotonic timestamp.
    private volatile long lastSuccessfulSnapshotAt = -1;
    private long lastSnapshotDiagnostic = 0;
    private long lastSnapshotErrorDiagnostic = 0;
    private final java.util.concurrent.atomic.AtomicBoolean snapshotQueued = new java.util.concurrent.atomic.AtomicBoolean();
    private final NsdHelper nsdHelper = new NsdHelper();
    private volatile long lastRealPhoneStateAt = 0;
    private volatile JSONArray simCards;
    private long nextSimInventoryAt;
    private volatile String lastAnswerTransport = "NONE";
    // Anonymous health/status markers, never phone numbers or request tokens.
    private volatile long lastPrivateAnswerPollAt = 0;
    private volatile int lastPrivateAnswerSequence = 0;
    private volatile String lastPrivateAnswerResult = "NO_REQUEST";
    private volatile long lastTelephonyReconcileAt = 0;
    private volatile String lastRealPhoneState = "UNKNOWN";

    private static final class CallEvent {
        final int seq;
        final String state;
        final long at;
        CallEvent(int seq, String state, long at) {
            this.seq = seq; this.state = state; this.at = at;
        }
    }

    PhoneEventBridge(Context context) throws Exception {
        this.context = context.getApplicationContext();
        token = loadToken(context);
        secureBridge = new SecurePhoneBridge(context, socket -> handle(socket, true));
        snapshotFile = new AtomicFile(new File(context.getFilesDir(), "bridge-snapshot.json"));
        privateAnswerRequest = new File(context.getFilesDir(), "bridge-answer-request");
        privateAnswerResult = new File(context.getFilesDir(), "bridge-answer-result");
    }

    private static String loadToken(Context context) throws Exception {
        File file = new File(context.getFilesDir(), "bridge-token");
        if (file.isFile()) {
            byte[] data;
            try (FileInputStream stream = new FileInputStream(file)) {
                data = new byte[100];
                int length = stream.read(data);
                if (length == 64) {
                    String current = new String(data, 0, length, StandardCharsets.US_ASCII);
                    if (current.matches("[a-f0-9]{64}")) return current;
                }
            }
        }
        byte[] random = new byte[32];
        new SecureRandom().nextBytes(random);
        StringBuilder hex = new StringBuilder(64);
        for (byte b : random) hex.append(String.format(Locale.US, "%02x", b & 0xff));
        try (FileOutputStream stream = new FileOutputStream(file, false)) {
            stream.write(hex.toString().getBytes(StandardCharsets.US_ASCII));
        }
        return hex.toString();
    }

    synchronized void recordState(String state, int subscription) {
        if (!"IDLE".equals(state) && !"RINGING".equals(state) && !"OFFHOOK".equals(state))
            return;
        boolean differentCard = subscription != trackedSubscription;
        if (state.equals(lastState) && !differentCard) return;
        synchronized (events) {
            lastState = state;
            trackedSubscription = "IDLE".equals(state) ? -1 : subscription;
            simCards = null;
            if (differentCard || "RINGING".equals(state) || "IDLE".equals(state)) currentCallerNumber = null;
            events.add(new CallEvent(++sequence, state, System.currentTimeMillis()));
            while (events.size() > MAX_EVENTS) events.remove(0);
        }
        // Asynchronously persist snapshot via executor to prevent lock-order deadlock
        persistSnapshot();
    }

    void updateCallerNumber(String number, int expectedSubscription) {
        if (number == null || !number.matches("[+0-9*#() .-]{1,40}") || !number.matches(".*[0-9].*")) return;
        synchronized (events) {
            if ("RINGING".equals(lastState) && trackedSubscription == expectedSubscription) currentCallerNumber = number;
        }
    }

    void start() throws Exception {
        if (active) return;
        // A process replacement can interrupt the finally cleanup for an
        // in-flight APK upload. Remove only our narrowly named cache files.
        File[] staleUploads = context.getCacheDir().listFiles();
        if (staleUploads != null) {
            for (File item : staleUploads) {
                if (item.isFile() && item.getName().matches("simai-companion-update-[A-Za-z0-9]+\\.apk")) {
                    try { item.delete(); } catch (Exception ignored) {}
                }
            }
        }
        // USB ADB forwarding reaches loopback only. LAN clients must use authenticated TLS.
        // Binding a socket must not prevent telephony callbacks or private snapshots.
        // The accept worker owns creation and recovery of the loopback listener.
        requests = new ThreadPoolExecutor(4, 8, 30L, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(32), job -> {
                    Thread thread = new Thread(job, "SIMAI-CallBridge-Request");
                    thread.setDaemon(true);
                    return thread;
                });
        active = true;
        heartbeat = Executors.newSingleThreadScheduledExecutor(job -> {
            Thread thread = new Thread(job, "SIMAI-Snapshot-Heartbeat");
            thread.setDaemon(true);
            return thread;
        });
        writeSnapshot();
        heartbeat.scheduleWithFixedDelay(() -> {
            if (active && SnapshotWritePolicy.periodicWriteDue(lastState, lastRealPhoneState,
                    lastSuccessfulSnapshotAt, android.os.SystemClock.elapsedRealtime())) {
                writeSnapshot();
            }
        }, 1, 1, TimeUnit.SECONDS);
        wirelessWorker = Executors.newSingleThreadScheduledExecutor(job -> {
            Thread thread = new Thread(job, "SIMAI-Wireless-Health");
            thread.setDaemon(true);
            return thread;
        });
        wirelessWorker.scheduleWithFixedDelay(() -> {
            if (!active) return;
            try {
                secureBridge.reconcile();
                if (!active) return;
                cachedShizukuReady = ShizukuTelephonyBridge.isReady();
                cachedWiFiListening = secureBridge.listening();
                cachedShizukuAudioReady = secureBridge.audioReady();
                cachedAudioStartupStage = secureBridge.audioStartupStage();
                if (cachedWiFiListening) {
                    if (secureBridge.checkSilentListener(this::idleForWirelessRecovery)) nsdHelper.unregister();
                    cachedWiFiListening = secureBridge.listening();
                    if (!active || !cachedWiFiListening) return;
                    nsdHelper.register(context, SecurePhoneBridge.PORT, secureBridge.discoveryPin());
                } else {
                    nsdHelper.unregister();
                }
            } catch (Exception | LinkageError failure) {
                cachedShizukuReady = false;
                cachedWiFiListening = false;
                cachedShizukuAudioReady = false;
                cachedAudioStartupStage = "WAITING";
                AndroidDiagnostics.event(context, "WIRELESS_WORKER_FAILED", "error=" + failure.getClass().getSimpleName());
            } finally {
                if (!active) {
                    cachedShizukuReady = false;
                    cachedWiFiListening = false;
                    cachedShizukuAudioReady = false;
                    secureBridge.stop(); nsdHelper.unregister();
                }
            }
        }, 0, 1, TimeUnit.SECONDS);
        privateAnswerPoller = Executors.newSingleThreadScheduledExecutor(job -> {
            Thread thread = new Thread(job, "SIMAI-PrivateAnswer");
            thread.setDaemon(true);
            return thread;
        });
        privateAnswerPoller.scheduleWithFixedDelay(() -> {
            try { processPrivateAnswerRequest(); }
            catch (Exception failure) {
                Log.w("SIMAICompanion", "Answer request poll: " +
                      failure.getClass().getSimpleName());
            }
        }, 0, 250, TimeUnit.MILLISECONDS);
        stateQueryWorker = Executors.newSingleThreadScheduledExecutor(job -> {
            Thread thread = new Thread(job, "SIMAI-Telephony-Query");
            thread.setDaemon(true);
            return thread;
        });
        stateQueryWorker.scheduleWithFixedDelay(this::reconcileRealCallState,
                0, 1, TimeUnit.SECONDS);
        worker = new Thread(this::serve, "SIMAI-CallEventBridge");
        worker.setDaemon(true);
        worker.start();
        Log.i("SIMAICompanion", "Loopback call-state bridge listening (no phone identifiers)");
        AndroidDiagnostics.event(context, "BRIDGE_STARTED", "");
    }

    private boolean idleForWirelessRecovery() {
        long age = System.currentTimeMillis() - lastRealPhoneStateAt;
        return active && !apkInstallInProgress && "IDLE".equals(lastState) &&
                "IDLE".equals(lastRealPhoneState) && age >= 0 && age < 5_000;
    }

    void stop() {
        active = false;
        cachedShizukuReady = false;
        cachedWiFiListening = false;
        cachedShizukuAudioReady = false;
        if (wirelessWorker != null) {
            // A stalled Binder/TLS task must never hold the service main thread.
            try {
                wirelessWorker.execute(() -> {
                    try { secureBridge.stop(); }
                    finally { nsdHelper.unregister(); }
                });
            } catch (RejectedExecutionException ignored) {}
            wirelessWorker.shutdown();
        }
        if (stateQueryWorker != null) stateQueryWorker.shutdownNow();
        if (privateAnswerPoller != null) privateAnswerPoller.shutdownNow();
        if (heartbeat != null) heartbeat.shutdownNow();
        writeSnapshot();
        try { if (listener != null) listener.close(); } catch (Exception ignored) {}
        if (worker != null) worker.interrupt();
        if (requests != null) requests.shutdownNow();
    }

    private void serve() {
        while (active) {
            try {
                if (listener == null || listener.isClosed()) {
                    ServerSocket fresh = new ServerSocket(PORT, 32, InetAddress.getByName("127.0.0.1"));
                    listener = fresh;
                    if (!active) { fresh.close(); break; }
                    AndroidDiagnostics.event(context, "USB_BRIDGE_LISTENING", "");
                }
                final Socket client = listener.accept();
                if (!active) { client.close(); break; }
                try {
                    requests.execute(() -> {
                        try (Socket connected = client) {
                            connected.setTcpNoDelay(true);
                            connected.setSoTimeout(3000);
                            handle(connected, false);
                        } catch (Exception error) {
                            if (active) Log.w("SIMAICompanion", "Local bridge request: "
                                    + error.getClass().getSimpleName() + ": " + error.getMessage(), error);
                        }
                    });
                } catch (RejectedExecutionException busy) {
                    // Never let stalled requests block the accept loop.
                    client.close();
                }
            } catch (Exception error) {
                if (active) {
                    AndroidDiagnostics.event(context, "USB_BRIDGE_RETRY", "error=" + error.getClass().getSimpleName());
                    ServerSocket old = listener; listener = null;
                    if (old != null) try { old.close(); } catch (Exception ignored) {}
                    try { Thread.sleep(2000); }
                    catch (InterruptedException stopped) { Thread.currentThread().interrupt(); break; }
                }
            }
        }
    }

    /**
     * OEM telephony callbacks can be delayed while the screen is locked.
     * Poll the actual TelephonyManager state periodically from this already
     * foreground-running service, rather than leaving the Mac at RINGING
     * until a delayed OFFHOOK+IDLE batch arrives. No caller ID is accessed.
     */
    private void reconcileRealCallState() {
        if (!active) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (now - lastTelephonyReconcileAt < 900) return;
        lastTelephonyReconcileAt = now;
        if (now >= nextSimInventoryAt || !"IDLE".equals(lastState) || simCards == null) {
            nextSimInventoryAt = now + 5000;
            simCards = SimCardInventory.read(context);
            CallMonitorService.reconcileSubscriptionSnapshot(simCards);
        }
        try {
            if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                    != PackageManager.PERMISSION_GRANTED) return;
            TelephonyManager phone = (TelephonyManager)
                    context.getSystemService(Context.TELEPHONY_SERVICE);
            if (phone == null) return;
            int observed = phone.getCallState();
            String current = observed == TelephonyManager.CALL_STATE_RINGING
                    ? "RINGING" : observed == TelephonyManager.CALL_STATE_OFFHOOK
                    ? "OFFHOOK" : observed == TelephonyManager.CALL_STATE_IDLE
                    ? "IDLE" : "UNKNOWN";
            if ("UNKNOWN".equals(current)) return;
            // The Android documentation explicitly allows this query to
            // differ from the subscription callback. Never overwrite live
            // cellular events with this potentially stale aggregate value.
            boolean changed = !current.equals(lastRealPhoneState);
            lastRealPhoneState = current;
            lastRealPhoneStateAt = System.currentTimeMillis();
            if (changed) persistSnapshot();
        } catch (SecurityException ignored) {
            // Permission may have been revoked by Android system settings.
        } catch (Exception ignored) {
            // Do not stop the foreground monitor if OEM API is unavailable.
        }
    }

    /** One-shot answer path independent of Android's HTTP listener. */
    private void processPrivateAnswerRequest() {
        lastPrivateAnswerPollAt = System.currentTimeMillis();
        if (!active || !privateAnswerRequest.isFile()) return;
        String request;
        try (FileInputStream input = new FileInputStream(privateAnswerRequest)) {
            if (privateAnswerRequest.length() > 128 ||
                    System.currentTimeMillis() - privateAnswerRequest.lastModified() > 10000) {
                privateAnswerRequest.delete();
                lastPrivateAnswerResult = "REQUEST_STALE";
                persistSnapshot();
                return;
            }
            byte[] bytes = new byte[128];
            int count = input.read(bytes);
            if (count <= 0 || count == bytes.length) {
                privateAnswerRequest.delete();
                return;
            }
            request = new String(bytes, 0, count, StandardCharsets.US_ASCII).trim();
        } catch (Exception unavailable) { return; }
        if (!privateAnswerRequest.delete()) {
            lastPrivateAnswerResult = "REQUEST_DELETE_FAILED";
            persistSnapshot();
            return;
        }
        String[] parts = request.split("\\|", -1);
        if (parts.length != 2 || !parts[0].matches("[a-fA-F0-9-]{36}")) {
            lastPrivateAnswerResult = "REQUEST_INVALID";
            persistSnapshot();
            return;
        }
        int ringSequence;
        try { ringSequence = Integer.parseInt(parts[1]); }
        catch (NumberFormatException invalid) {
            lastPrivateAnswerResult = "REQUEST_INVALID";
            persistSnapshot();
            return;
        }
        String result = acceptGuardedAnswer(parts[0], ringSequence, "FILE");
        // Persist an independent acknowledgement in the established ADB_FILE
        // snapshot even if the separate result file cannot be read on vivo.
        persistSnapshot();
        String acknowledgement = parts[0] + "|" + parts[1] + "|" + result + "\n";
        File temp = new File(context.getFilesDir(), "bridge-answer-result.tmp");
        try (FileOutputStream output = new FileOutputStream(temp, false)) {
            output.write(acknowledgement.getBytes(StandardCharsets.US_ASCII));
            output.flush();
        } catch (Exception unavailable) { return; }
        if (!temp.renameTo(privateAnswerResult))
            Log.w("SIMAICompanion", "Private answer acknowledgement unavailable");
    }

    /** Shared guarded entry point for HTTP, shell broadcast and private file. */
    String acceptAndRecordGuardedShellRequest(String expectedSession, int expectedSequence) {
        return acceptGuardedAnswer(expectedSession, expectedSequence, "BROADCAST");
    }

    private String acceptGuardedAnswer(String expectedSession, int ringSequence, String transport) {
        // Do not hold the state lock across Telecom Binder calls, file fsync,
        // or sockets. A stalled vendor API must not block state publication.
        if (!SimCardInventory.controlAllowed(context, "RINGING", trackedSubscription)) return "SIM_CALL_CONFLICT";
        synchronized (this) {
            if (!active || expectedSession == null || !session.equals(expectedSession)
                    || ringSequence <= 0 || sequence != ringSequence
                    || !"RINGING".equals(lastState) || events.isEmpty())
                return "RING_CHANGED";
            long age = System.currentTimeMillis() - events.get(events.size() - 1).at;
            if (age < 0 || age > 35000) return "RING_EXPIRED";
            if (context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS)
                    != PackageManager.PERMISSION_GRANTED && !ShizukuTelephonyBridge.isReady()) return "PERMISSION_REQUIRED";
            if (lastPrivateAnswerSequence == ringSequence &&
                    ("ANSWER_REQUESTED".equals(lastPrivateAnswerResult)
                    || "ANSWER_IN_PROGRESS".equals(lastPrivateAnswerResult)))
                return lastPrivateAnswerResult;
            lastPrivateAnswerSequence = ringSequence;
            lastPrivateAnswerResult = "ANSWER_IN_PROGRESS";
            lastAnswerTransport = transport;
            persistSnapshot();
        }
        String result;
        try {
            TelecomManager telecom = (TelecomManager)
                    context.getSystemService(Context.TELECOM_SERVICE);
            if (telecom == null) {
                result = "ANSWER_UNAVAILABLE";
            } else {
                // The current, permission-checked cellular RINGING callback
                // is the guard. acceptRingingCall itself only accepts an
                // actually ringing incoming call. Do not gate it on a second
                // deprecated aggregate getCallState() result.
                synchronized (this) {
                    if (!active || sequence != ringSequence || !"RINGING".equals(lastState)) {
                        lastPrivateAnswerResult = "RING_CHANGED";
                        persistSnapshot();
                        return "RING_CHANGED";
                    }
                }
                if (!SimCardInventory.controlAllowed(context, "RINGING", trackedSubscription)) {
                    synchronized (this) {
                        if (lastPrivateAnswerSequence == ringSequence) lastPrivateAnswerResult = "SIM_CALL_CONFLICT";
                    }
                    persistSnapshot();
                    return "SIM_CALL_CONFLICT";
                }
                synchronized (this) {
                    if (!active || sequence != ringSequence || !"RINGING".equals(lastState)) return "RING_CHANGED";
                }
                Log.i("SIMAICompanion", "Answer invoked via " + transport);
                if (transport.startsWith("WIFI_") &&
                        context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED) {
                    // The normal Telecom API is an answer-only operation, unlike
                    // a headset toggle that can terminate a just-answered call.
                    try {
                        telecom.acceptRingingCall();
                        result = "ANSWER_REQUESTED";
                    } catch (Exception directFailed) {
                        result = ShizukuTelephonyBridge.isReady()
                                ? ShizukuTelephonyBridge.answerCall(context) : "ANSWER_UNAVAILABLE";
                    }
                } else if (ShizukuTelephonyBridge.isReady()) {
                    String shizukuRes = ShizukuTelephonyBridge.answerCall(context);
                    if ("ANSWER_REQUESTED".equals(shizukuRes)) {
                        result = "ANSWER_REQUESTED";
                    } else {
                        telecom.acceptRingingCall();
                        result = "ANSWER_REQUESTED";
                    }
                } else {
                    telecom.acceptRingingCall();
                    result = "ANSWER_REQUESTED";
                }
            }
        } catch (SecurityException permission) {
            result = "PERMISSION_REQUIRED";
        } catch (Exception unavailable) {
            result = "ANSWER_UNAVAILABLE";
        }
        synchronized (this) {
            if (lastPrivateAnswerSequence == ringSequence) {
                lastPrivateAnswerResult = result;
                persistSnapshot();
            }
        }
        Log.i("SIMAICompanion", "Answer result via " + transport + ": " + result);
        AndroidDiagnostics.event(context, "ANSWER_RESULT", "transport=" + transport + " result=" + result);
        return result;
    }

    private void handle(Socket client, boolean secure) throws Exception {
        // Read HTTP headers byte-by-byte. BufferedReader may read beyond the
        // blank line and swallow POST body bytes before JSON parsing.
        InputStream in = client.getInputStream();
        String first = readHeaderLine(in, 256);
        if (first == null) return;
        String accessToken = "";
        String expectedSession = "";
        boolean manualAnswer = false;
        boolean sequencedAudio = false;
        boolean uplinkAck = false;
        int expectedSequence = -1;
        int contentLength = -1;
        String contentType = "";
        String apkSha256 = "";
        long apkVersionCode = -1;
        boolean reinstallTest = false;
        boolean headersEnded = false;
        for (int i = 0; i < 32; i++) {
            String line = readHeaderLine(in, 512);
            if (line == null) return;
            if (line.isEmpty()) {
                headersEnded = true;
                break;
            }
            String lower = line.toLowerCase(Locale.US);
            if (lower.startsWith("x-simai-token:"))
                accessToken = line.substring("x-simai-token:".length()).trim();
            else if (lower.startsWith("x-simai-expected-session:"))
                expectedSession = line.substring("x-simai-expected-session:".length()).trim();
            else if (lower.startsWith("x-simai-audio-protocol:"))
                sequencedAudio = "2".equals(line.substring("x-simai-audio-protocol:".length()).trim());
            else if (lower.startsWith("x-simai-audio-uplink-ack:"))
                uplinkAck = "1".equals(line.substring("x-simai-audio-uplink-ack:".length()).trim());
            else if (lower.startsWith("x-simai-answer-mode:"))
                manualAnswer = "manual".equals(line.substring("x-simai-answer-mode:".length()).trim());
            else if (lower.startsWith("x-simai-expected-sequence:")) {
                try { expectedSequence = Integer.parseInt(
                        line.substring("x-simai-expected-sequence:".length()).trim()); }
                catch (NumberFormatException invalid) { return; }
            }
            else if (lower.startsWith("content-length:")) {
                try { contentLength = Integer.parseInt(line.substring(15).trim()); }
                catch (NumberFormatException invalid) { return; }
            } else if (lower.startsWith("content-type:")) {
                contentType = line.substring(13).trim().toLowerCase(Locale.US);
            } else if (lower.startsWith("x-simai-apk-sha256:")) {
                apkSha256 = line.substring("x-simai-apk-sha256:".length()).trim();
            } else if (lower.startsWith("x-simai-apk-reinstall-test:")) {
                reinstallTest = "1".equals(line.substring("x-simai-apk-reinstall-test:".length()).trim());
            } else if (lower.startsWith("x-simai-apk-version-code:")) {
                try { apkVersionCode = Long.parseLong(line.substring("x-simai-apk-version-code:".length()).trim()); }
                catch (NumberFormatException invalid) { return; }
            }
        }
        if (!headersEnded) return;

        // Health probe endpoint requires no authentication
        if (!secure && first.startsWith("GET /ping HTTP/1.")) {
            reply(client, 200, "{\"ok\":true,\"status\":\"pong\"}");
            return;
        }

        // The only pre-auth TLS routes are the locally armed pairing ceremony.
        // Never expose any ordinary control endpoint before the token check.
        if (secure && (first.startsWith("POST /pair/start HTTP/1.") ||
                first.startsWith("POST /pair/reveal HTTP/1.") ||
                first.startsWith("POST /pair/claim HTTP/1."))) {
            if (contentLength < 2 || contentLength > 1024 || !contentType.startsWith("application/json")) {
                reply(client, 400, "{\"error\":\"PAIRING_INVALID\"}");
                return;
            }
            byte[] body = new byte[contentLength];
            int received = 0;
            while (received < body.length) {
                int n = in.read(body, received, body.length - received);
                if (n <= 0) return;
                received += n;
            }
            String action = first.split(" ")[1].substring("/pair/".length());
            try {
                DirectWiFiPairing.Reply result = secureBridge.pair(action,
                        new JSONObject(new String(body, StandardCharsets.UTF_8)));
                reply(client, result.status, result.body.toString());
            } catch (Exception invalid) {
                reply(client, 400, "{\"error\":\"PAIRING_INVALID\"}");
            }
            return;
        }

        boolean authorized = secure ? secureBridge.authorize(accessToken) : accessToken.equals(token);
        if (!authorized) {
            if (secure) AndroidDiagnostics.event(context, "WIFI_AUTH_REJECTED", "authorized=false");
            reply(client, 403, "{\"error\":\"forbidden\"}");
            return;
        }

        if (secure && first.startsWith("GET /ping HTTP/1.")) {
            reply(client, 200, "{\"ok\":true,\"status\":\"pong\"}");
            return;
        }
        // The version endpoint is read-only and remains available over the
        // authenticated, certificate-pinned Shizuku TLS channel.
        if (secure && first.startsWith("GET /app/version HTTP/1.")) {
            try {
                int flags = android.os.Build.VERSION.SDK_INT >= 28
                        ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
                android.content.pm.PackageInfo info = context.getPackageManager().getPackageInfo(
                        "com.popowk.simai.companion", flags);
                JSONObject version = new JSONObject();
                version.put("ok", true);
                version.put("packageName", info.packageName);
                version.put("versionName", info.versionName == null ? "" : info.versionName);
                version.put("versionCode", ShizukuApkInstaller.versionCode(info));
                version.put("lastUpdateTime", info.lastUpdateTime);
                version.put("reinstallTestSupported", false);
                version.put("installInProgress", apkInstallInProgress);
                version.put("manualInstallConfirmation", apkInstallInProgress && ShizukuApkInstaller.manualConfirmationRequired());
                version.put("shizukuReady", ShizukuTelephonyBridge.isReady());
                JSONObject permissions = new JSONObject();
                permissions.put("phoneState", context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                        == PackageManager.PERMISSION_GRANTED);
                permissions.put("answerCalls", context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS)
                        == PackageManager.PERMISSION_GRANTED);
                permissions.put("receiveSMS", context.checkSelfPermission(Manifest.permission.RECEIVE_SMS)
                        == PackageManager.PERMISSION_GRANTED);
                permissions.put("sendSMS", context.checkSelfPermission(Manifest.permission.SEND_SMS)
                        == PackageManager.PERMISSION_GRANTED);
                permissions.put("callerId", context.checkSelfPermission(Manifest.permission.READ_CALL_LOG)
                        == PackageManager.PERMISSION_GRANTED);
                android.app.NotificationManager notifications = (android.app.NotificationManager)
                        context.getSystemService(Context.NOTIFICATION_SERVICE);
                if (notifications != null) permissions.put("notifications", notifications.areNotificationsEnabled());
                android.os.PowerManager power = (android.os.PowerManager) context.getSystemService(Context.POWER_SERVICE);
                if (power != null) permissions.put("batteryExempt", power.isIgnoringBatteryOptimizations(context.getPackageName()));
                permissions.put("shizukuAuthorized", ShizukuTelephonyBridge.isReady());
                version.put("permissions", permissions);
                reply(client, 200, version.toString());
            } catch (Exception unavailable) {
                reply(client, 503, "{\"error\":\"version_unavailable\"}");
            }
            return;
        }

        // APK bytes are accepted only through the already authenticated TLS
        // endpoint. The Mac explicitly requests this route after the user taps
        // Install/Update; no USB ADB, public URL or unauthenticated upload path.
        if (secure && first.startsWith("POST /app/update HTTP/1.")) {
            if (reinstallTest) {
                reply(client, 409, "{\"error\":\"REINSTALL_TEST_DISABLED\"}");
                return;
            }
            String rejection;
            synchronized (this) {
                rejection = CompanionApkUpdatePolicy.validateRequest(
                        secure, ShizukuTelephonyBridge.isReady(), active && "IDLE".equals(lastState),
                        apkInstallInProgress, contentLength, contentType, apkSha256, apkVersionCode);
                if (rejection.isEmpty()) apkInstallInProgress = true;
            }
            if (!rejection.isEmpty()) {
                int status = "SHIZUKU_NOT_READY".equals(rejection) ? 503 :
                        "CALL_ACTIVE".equals(rejection) || "INSTALL_BUSY".equals(rejection) ? 409 : 400;
                reply(client, status, "{\"error\":\"" + rejection + "\"}");
                return;
            }

            final String updateToken = accessToken;
            File staged = null;
            String resultCode = "UPLOAD_FAILED";
            try {
                client.setSoTimeout(10_000);
                long uploadDeadline = android.os.SystemClock.elapsedRealtime() + 120_000L;
                staged = File.createTempFile("simai-companion-update-", ".apk", context.getCacheDir());
                MessageDigest digest = MessageDigest.getInstance("SHA-256");
                long received = 0;
                byte[] buffer = new byte[64 * 1024];
                try (FileOutputStream output = new FileOutputStream(staged, false)) {
                    while (received < contentLength) {
                        if (android.os.SystemClock.elapsedRealtime() >= uploadDeadline)
                            throw new java.io.IOException("APK_UPLOAD_TIMEOUT");
                        if (!active || !"IDLE".equals(lastState)) {
                            resultCode = "CALL_ACTIVE";
                            reply(client, 409, "{\"error\":\"CALL_ACTIVE\"}");
                            return;
                        }
                        int count = in.read(buffer, 0, (int) Math.min(buffer.length, contentLength - received));
                        if (count <= 0) throw new java.io.IOException("APK_UPLOAD_INCOMPLETE");
                        // Recheck after the potentially blocking read: trust or
                        // call state may have changed while the sender was stalled.
                        if (!active || !"IDLE".equals(lastState) || !secureBridge.authorize(updateToken)) {
                            resultCode = "CALL_OR_TRUST_CHANGED";
                            reply(client, 409, "{\"error\":\"CALL_OR_TRUST_CHANGED\"}");
                            return;
                        }
                        output.write(buffer, 0, count);
                        digest.update(buffer, 0, count);
                        received += count;
                    }
                    output.getFD().sync();
                }
                String actualHash = hex(digest.digest());
                if (!MessageDigest.isEqual(actualHash.getBytes(StandardCharsets.US_ASCII),
                        apkSha256.toLowerCase(Locale.US).getBytes(StandardCharsets.US_ASCII))) {
                    resultCode = "APK_HASH_MISMATCH";
                    reply(client, 422, "{\"error\":\"APK_HASH_MISMATCH\"}");
                    return;
                }
                synchronized (this) {
                    if (!active || !"IDLE".equals(lastState)) {
                        resultCode = "CALL_ACTIVE";
                        reply(client, 409, "{\"error\":\"CALL_ACTIVE\"}");
                        return;
                    }
                }
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE", "stage=VALIDATED bytes=" + received);
                ShizukuApkInstaller.Result result = ShizukuApkInstaller.install(
                        context, staged, received, actualHash, apkVersionCode,
                        () -> updateStillAllowed(updateToken), reinstallTest);
                resultCode = result.code;
                JSONObject body = new JSONObject();
                body.put("ok", result.succeeded);
                body.put("installed", result.succeeded && "INSTALLED".equals(result.code));
                body.put("result", result.code);
                body.put("versionName", result.versionName);
                body.put("versionCode", result.versionCode);
                int status = result.succeeded ? 200 :
                        "INSTALL_SENT_VERIFY_PENDING".equals(result.code) ? 202 :
                        "SHIZUKU_NOT_READY".equals(result.code) ? 503 :
                        "INSTALL_BLOCKED".equals(result.code) ? 403 :
                        "NOT_INSTALLED".equals(result.code) || "SIGNATURE_MISMATCH".equals(result.code) ||
                        "VERSION_DOWNGRADE".equals(result.code) ||
                        "CALL_OR_TRUST_CHANGED".equals(result.code) ? 409 : 500;
                reply(client, status, body.toString());
            } catch (Exception failure) {
                resultCode = "UPLOAD_OR_INSTALL_EXCEPTION";
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE_FAILURE",
                        "stage=TRANSFER_OR_INSTALL error=" + failure.getClass().getSimpleName());
                try { reply(client, 500, "{\"error\":\"UPLOAD_OR_INSTALL_EXCEPTION\"}"); }
                catch (Exception ignored) {}
            } finally {
                if (staged != null) try { staged.delete(); } catch (Exception ignored) {}
                synchronized (this) { apkInstallInProgress = false; }
                AndroidDiagnostics.event(context, "WIFI_APK_UPDATE_RESULT", "result=" + resultCode);
            }
            return;
        }

        // Explicit clear, available only to an already trusted TLS client.
        // Preserve call state/event sequence, pairing, recordings and settings.
        if (secure && first.startsWith("POST /diagnostics/clear HTTP/1.")) {
            if (contentLength != 0) {
                reply(client, 400, "{\"error\":\"INVALID_SIZE\"}");
                return;
            }
            int status;
            synchronized (this) {
                if (apkInstallInProgress || !updateStillAllowed(accessToken)) {
                    status = 409;
                } else {
                    status = CallMonitorService.clearDiagnosticHistory(context) ? 200 : 503;
                }
            }
            reply(client, status, status == 200 ? "{\"cleared\":true}" :
                    status == 409 ? "{\"error\":\"PHONE_BUSY_OR_UNCONFIRMED\"}" :
                            "{\"error\":\"CLEAR_FAILED\"}");
            return;
        }

        // Read-only diagnostics are available only after TLS token authentication.
        if (secure && first.startsWith("GET /diagnostics HTTP/1.")) {
            if (!"IDLE".equals(lastState)) {
                reply(client, 409, "{\"error\":\"call_active\"}");
                return;
            }
            try {
                reply(client, 200, AndroidDiagnostics.wirelessReport(context).toString());
            } catch (Exception unavailable) {
                reply(client, 503, "{\"error\":\"diagnostics_unavailable\"}");
            }
            return;
        }
        // USB helper recovery is authorized only for the original active
        // OFFHOOK event. This endpoint cannot answer or modify a call.
        if (!secure && first.startsWith("GET /audio/guard HTTP/1.")) {
            boolean sameCall;
            synchronized (this) {
                sameCall = CallIdentityGuard.matches(active, session, sequence, lastState,
                        expectedSession, expectedSequence) &&
                        context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                                == PackageManager.PERMISSION_GRANTED;
            }
            reply(client, sameCall ? 200 : 409, "{}");
            return;
        }
        if (secure && first.startsWith("POST /audio/open HTTP/1.")) {
            boolean sameCall;
            synchronized (this) {
                sameCall = CallIdentityGuard.matches(active, session, sequence, lastState,
                        expectedSession, expectedSequence);
            }
            if (!sameCall || contentLength != 0 || !secureBridge.audioReady()) {
                client.getOutputStream().write("ERR SHIZUKU_CALL_NOT_READY\n".getBytes(StandardCharsets.US_ASCII));
                return;
            }
            final String guardedSession = expectedSession;
            final int guardedSequence = expectedSequence;
            final String guardedToken = accessToken;
            secureBridge.relayAudio(client, () -> {
                synchronized (this) {
                    return secureBridge.authorize(guardedToken) &&
                            CallIdentityGuard.matches(active, session, sequence, lastState,
                                    guardedSession, guardedSequence);
                }
            }, sequencedAudio ? (uplinkAck ? 3 : 2) : 1);
            return;
        }
        if (first.startsWith("POST /sms/send HTTP/1.")) {
            if (contentLength < 2 || contentLength > 4096 || !contentType.startsWith("application/json")) {
                reply(client, 400, "{\"error\":\"INVALID_SMS\"}");
                return;
            }
            byte[] body = new byte[contentLength];
            int received = 0;
            while (received < body.length) {
                int n = in.read(body, received, body.length - received);
                if (n <= 0) return;
                received += n;
            }
            String result;
            final String sendToken = accessToken;
            try {
                JSONObject sms = new JSONObject(new String(body, StandardCharsets.UTF_8));
                if ((sms.has("subscriptionId") || sms.has("simSlot")) && !session.equals(sms.optString("phoneSession", ""))) {
                    reply(client, 409, "{\"result\":\"SIM_SELECTION_CHANGED\"}");
                    return;
                }
                result = OutgoingSms.submit(context, sms, () -> {
                    if (!active || apkInstallInProgress || !"IDLE".equals(lastState)) return false;
                    if (secure ? !secureBridge.authorize(sendToken) : !token.equals(sendToken)) return false;
                    try {
                        TelephonyManager phone = context.getSystemService(TelephonyManager.class);
                        return phone != null && phone.getCallState() == TelephonyManager.CALL_STATE_IDLE;
                    } catch (Throwable unavailable) { return false; }
                });
            } catch (org.json.JSONException invalid) { result = "INVALID_SMS"; }
            reply(client, "SUBMITTED".equals(result) ? 200 : 409, new JSONObject().put("result", result).toString());
            return;
        }
        if (secure && first.startsWith("POST /sms/")) {
            reply(client, 403, "{\"error\":\"usb_configuration_only\"}");
            return;
        }
        if (first.startsWith("POST /call/answer HTTP/1.")) {
            // Manual pickup needs only authenticated control and the exact
            // current ringing guard. Automated AI pickup still requires audio.
            if (secure && !manualAnswer && !secureBridge.audioReady()) {
                AndroidDiagnostics.event(context, "ANSWER_RESULT", "transport=WIFI_AUTO result=AUDIO_NOT_READY");
                reply(client, 503, "{\"error\":\"shizuku_audio_not_ready\"}");
                return;
            }
            if (contentLength > 0 || expectedSession.isEmpty() || expectedSequence <= 0) {
                reply(client, 400, "{\"error\":\"missing_call_guard\"}");
                return;
            }
            String transport = secure ? (manualAnswer ? "WIFI_MANUAL" : "WIFI_AUTO") : "HTTP";
            String result = acceptGuardedAnswer(expectedSession, expectedSequence, transport);
            if (secure) AndroidDiagnostics.event(context, "WIFI_ANSWER_RESULT", "transport=" + transport + " result=" + result);
            if ("ANSWER_REQUESTED".equals(result)) {
                reply(client, 200, "{\"ok\":true,\"result\":\"answer_requested\"}");
            } else {
                int status = "PERMISSION_REQUIRED".equals(result) ? 403
                    : "RING_CHANGED".equals(result) || "RING_EXPIRED".equals(result) || "SIM_CALL_CONFLICT".equals(result) ? 409
                    : "ANSWER_IN_PROGRESS".equals(result) ? 202 : 503;
                reply(client, status, "{\"error\":\"" + result + "\"}");
            }
            return;
        }

        if (first.startsWith("POST /call/hangup HTTP/1.") ||
                first.startsWith("POST /call/reject HTTP/1.")) {
            // Automatic and manual hangup require an exact OFFHOOK identity.
            // Explicit rejection uses a separate endpoint and exact RINGING identity.
            final boolean rejecting = first.startsWith("POST /call/reject HTTP/1.");
            final int requiredPhoneState = rejecting ? TelephonyManager.CALL_STATE_RINGING :
                    TelephonyManager.CALL_STATE_OFFHOOK;
            if (contentLength > 0 || expectedSequence <= 0 ||
                    expectedSession.isEmpty()) {
                reply(client, 400, "{\"error\":\"missing_call_guard\"}");
                return;
            }
            if (context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS)
                    != PackageManager.PERMISSION_GRANTED && !ShizukuTelephonyBridge.isReady()) {
                reply(client, 403, "{\"error\":\"answer_permission_required\"}");
                return;
            }
            try {
                if (!SimCardInventory.controlAllowed(context, rejecting ? "RINGING" : "OFFHOOK", trackedSubscription)) {
                    reply(client, 409, "{\"error\":\"SIM_CALL_CONFLICT\"}");
                    return;
                }
                TelephonyManager phone = (TelephonyManager)
                        context.getSystemService(Context.TELEPHONY_SERVICE);
                TelecomManager telecom = (TelecomManager)
                        context.getSystemService(Context.TELECOM_SERVICE);
                boolean canHangup = false;
                synchronized (this) {
                    canHangup = phone != null && telecom != null &&
                            CallTerminationPolicy.matches(active, session, sequence, lastState,
                                    expectedSession, expectedSequence, rejecting,
                                    phone.getCallState() == requiredPhoneState);
                }
                if (!canHangup) {
                    reply(client, 409, "{\"error\":\"call_changed_or_not_active\"}");
                    return;
                }
                // Prefer privileged Shizuku hangup if available
                if (ShizukuTelephonyBridge.isReady()) {
                    String shizukuRes = ShizukuTelephonyBridge.endCall(context);
                    if ("HANGUP_SUCCESS".equals(shizukuRes)) {
                        reply(client, 200, "{\"ok\":true,\"result\":\"hangup_requested\"}");
                        return;
                    }
                }
                // A privileged request may have changed the actual call even
                // without a success reply. Recheck before trying another API.
                synchronized (this) {
                    canHangup = CallTerminationPolicy.matches(active, session, sequence, lastState,
                            expectedSession, expectedSequence, rejecting,
                            phone.getCallState() == requiredPhoneState);
                }
                if (!canHangup) {
                    reply(client, 409, "{\"error\":\"call_changed_or_not_active\"}");
                    return;
                }
                if (!SimCardInventory.controlAllowed(context, rejecting ? "RINGING" : "OFFHOOK", trackedSubscription)) {
                    reply(client, 409, "{\"error\":\"SIM_CALL_CONFLICT\"}");
                    return;
                }
                // Android 13 exposes this permission-gated legacy API.
                // OEM restrictions and emergency call protection still apply.
                @SuppressWarnings("deprecation")
                boolean requested = telecom.endCall();
                if (requested) {
                    reply(client, 200, "{\"ok\":true,\"result\":\"hangup_requested\"}");
                } else {
                    reply(client, 503, "{\"error\":\"hangup_unavailable\"}");
                }
            } catch (SecurityException permission) {
                reply(client, 403, "{\"error\":\"hangup_permission_denied\"}");
            } catch (Exception unavailable) {
                reply(client, 503, "{\"error\":\"hangup_unavailable\"}");
            }
            return;
        }

        if (first.startsWith("POST /sms/config HTTP/1.")) {
            if (contentLength < 2 || contentLength > 4096 ||
                    !contentType.startsWith("application/json")) {
                reply(client, 400, "{\"error\":\"invalid_request\"}");
                return;
            }
            byte[] body = new byte[contentLength];
            int received = 0;
            while (received < body.length) {
                int n = in.read(body, received, body.length - received);
                if (n <= 0) return;
                received += n;
            }
            try {
                JSONObject settings = new JSONObject(new String(body, StandardCharsets.UTF_8));
                String webhook = settings.optString("webhook", "");
                String signingSecret = settings.optString("secret", "");
                if (!settings.has("enabled") || !(settings.opt("enabled") instanceof Boolean)
                        || signingSecret.getBytes(StandardCharsets.UTF_8).length > 256
                        || !SmsWebhookForwarder.validWebhook(webhook)) {
                    reply(client, 422, "{\"error\":\"invalid_settings\"}");
                    return;
                }
                // Never echo or log credentials or SMS data. The phone retains
                // its own private config for independent sending after unplug.
                if (!SmsWebhookForwarder.configure(context, webhook, signingSecret, true)) {
                    reply(client, 500, "{\"error\":\"save_failed\"}");
                    return;
                }
                SmsWebhookForwarder.setEnabled(context, settings.getBoolean("enabled"));
                boolean granted = context.checkSelfPermission(
                        android.Manifest.permission.RECEIVE_SMS)
                        == android.content.pm.PackageManager.PERMISSION_GRANTED;
                reply(client, 200, "{\"ok\":true,\"configured\":true,\"enabled\":" +
                        SmsWebhookForwarder.isEnabled(context) +
                        ",\"smsPermissionGranted\":" + granted + "}");
            } catch (org.json.JSONException invalid) {
                reply(client, 422, "{\"error\":\"invalid_json\"}");
            }
            return;
        }

        if (first.startsWith("GET /sms/status HTTP/1.")) {
            boolean granted = context.checkSelfPermission(
                    android.Manifest.permission.RECEIVE_SMS)
                    == android.content.pm.PackageManager.PERMISSION_GRANTED;
            reply(client, 200, "{\"ok\":true,\"configured\":" +
                    SmsWebhookForwarder.hasConfiguration(context) +
                    ",\"enabled\":" + SmsWebhookForwarder.isEnabled(context) +
                    ",\"smsPermissionGranted\":" + granted + "}");
            return;
        }


        if (!first.startsWith("GET /events?since=")) {
            reply(client, 404, "{\"error\":\"not_found\"}");
            return;
        }
        int start = first.indexOf("since=") + 6;
        int end = first.indexOf(' ', start);
        if (end < 0) return;
        long since;
        try { since = Long.parseLong(first.substring(start, end)); }
        catch (NumberFormatException ignored) { since = 0; }
        if (since < 0) since = 0;
        JSONObject body = snapshot(since, true);
        reply(client, 200, body.toString());
        if (secure) {
            secureBridge.statusDelivered();
            AndroidDiagnostics.wirelessReply(context);
        }
    }

    private static String readHeaderLine(InputStream in, int max) throws Exception {
        StringBuilder line = new StringBuilder();
        while (line.length() < max) {
            int next = in.read();
            if (next < 0) return null;
            if (next == '\n') {
                if (line.length() > 0 && line.charAt(line.length() - 1) == '\r')
                    line.setLength(line.length() - 1);
                return line.toString();
            }
            if (next < 32 && next != '\r' && next != '\t') return null;
            if (next > 126) return null;
            line.append((char) next);
        }
        return null;
    }

    boolean isAudioReady() { return active && cachedShizukuAudioReady; }
    String audioStartupStage() { return active ? cachedAudioStartupStage : "WAITING"; }
    void retryAudioAfterManager() {
        if (active && "IDLE".equals(lastState)) {
            secureBridge.retryAudioAfterManager(() -> active && "IDLE".equals(lastState));
        }
    }

    private JSONObject snapshot(long since, boolean includeCallerNumber) throws Exception {
        JSONObject body = new JSONObject();
        body.put("schema", 1);
        body.put("session", session);
        body.put("running", active);
        body.put("updatedAt", System.currentTimeMillis());
        body.put("shizukuReady", cachedShizukuReady);
        body.put("wifiListening", cachedWiFiListening);
        body.put("shizukuAudioReady", cachedShizukuAudioReady);
        body.put("shizukuAudioStartupStage", cachedAudioStartupStage);
        body.put("answerPermissionGranted",
                context.checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS)
                    == PackageManager.PERMISSION_GRANTED);
        body.put("adbBroadcastAnswerAvailable", true);
        body.put("realPhoneState", lastRealPhoneState);
        body.put("realPhoneStateAt", lastRealPhoneStateAt);
        JSONArray cards = simCards;
        body.put("simRoutingSupported", android.os.Build.VERSION.SDK_INT >= 31);
        if (cards != null) body.put("simCards", cards);
        body.put("lastAnswerTransport", lastAnswerTransport);
        body.put("orderedAnswerReplyAvailable", true);
        body.put("privateAnswerPollerActive",
                active && lastPrivateAnswerPollAt > 0 &&
                System.currentTimeMillis() - lastPrivateAnswerPollAt < 5000);
        body.put("privateAnswerSequence", lastPrivateAnswerSequence);
        body.put("privateAnswerResult", lastPrivateAnswerResult);
        JSONArray rows = new JSONArray();
        synchronized (events) {
            body.put("state", lastState);
            body.put("seq", sequence);
            if (trackedSubscription >= 0) body.put("activeSubscriptionId", trackedSubscription);
            if (includeCallerNumber && currentCallerNumber != null &&
                    context.checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED)
                body.put("callerNumber", currentCallerNumber);
            for (CallEvent event : events) {
                if (event.seq <= since) continue;
                JSONObject row = new JSONObject();
                row.put("seq", event.seq);
                row.put("state", event.state);
                row.put("at", event.at);
                rows.put(row);
            }
        }
        body.put("events", rows);
        return body;
    }

    /// Atomic private snapshot is read only via previously authorized ADB
    /// "run-as" when the HTTP status tunnel stalls during screen-off.
    /// No numbers, contacts, speech or raw audio are persisted.
    private void persistSnapshot() {
        ScheduledExecutorService writer = heartbeat;
        if (writer == null || writer.isShutdown() || !snapshotQueued.compareAndSet(false, true)) return;
        try {
            writer.execute(() -> {
                snapshotQueued.set(false);
                writeSnapshot();
            });
        } catch (RejectedExecutionException ignored) { snapshotQueued.set(false); }
    }

    private void writeSnapshot() {
        synchronized (snapshotWriteLock) {
            FileOutputStream out = null;
            try {
                byte[] bytes = snapshot(0, false).toString().getBytes(StandardCharsets.UTF_8);
                out = snapshotFile.startWrite();
                out.write(bytes);
                snapshotFile.finishWrite(out);
                long now = android.os.SystemClock.elapsedRealtime();
                lastSuccessfulSnapshotAt = now;
                if (lastSnapshotDiagnostic == 0 || now - lastSnapshotDiagnostic >= 30_000) {
                    lastSnapshotDiagnostic = now;
                    AndroidDiagnostics.event(context, "SNAPSHOT_HEARTBEAT", "active=" + active + " state=" + lastState + " actual=" + lastRealPhoneState);
                }
            } catch (Exception error) {
                if (out != null) snapshotFile.failWrite(out);
                // Retry at the next heartbeat after a failed write.
                lastSuccessfulSnapshotAt = -1;
                long now = android.os.SystemClock.elapsedRealtime();
                if (lastSnapshotErrorDiagnostic == 0 || now - lastSnapshotErrorDiagnostic >= 30_000) {
                    lastSnapshotErrorDiagnostic = now;
                    AndroidDiagnostics.event(context, "SNAPSHOT_WRITE_FAILED", "error=" + error.getClass().getSimpleName());
                }
                Log.w("SIMAICompanion", "Anonymous state snapshot failed: "
                        + error.getClass().getSimpleName());
            }
        }
    }

    private boolean updateStillAllowed(String updateToken) {
        if (!active || !"IDLE".equals(lastState) || !secureBridge.authorize(updateToken))
            return false;
        try {
            if (context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE)
                    != PackageManager.PERMISSION_GRANTED) return false;
            TelephonyManager phone = (TelephonyManager) context.getSystemService(Context.TELEPHONY_SERVICE);
            return phone != null && phone.getCallState() == TelephonyManager.CALL_STATE_IDLE &&
                    active && "IDLE".equals(lastState);
        } catch (Exception unavailable) { return false; }
    }

    private static String hex(byte[] bytes) {
        StringBuilder out = new StringBuilder(bytes.length * 2);
        for (byte value : bytes) out.append(String.format(Locale.US, "%02x", value & 0xff));
        return out.toString();
    }

    private static void reply(Socket client, int status, String body) throws Exception {
        byte[] bytes = body.getBytes(StandardCharsets.UTF_8);
        String headers = "HTTP/1.1 " + status + (status == 200 ? " OK" : " Error")
                + "\r\nContent-Type: application/json; charset=utf-8"
                + "\r\nCache-Control: no-store\r\nConnection: close"
                + "\r\nContent-Length: " + bytes.length + "\r\n\r\n";
        OutputStream out = client.getOutputStream();
        out.write(headers.getBytes(StandardCharsets.US_ASCII));
        out.write(bytes);
        out.flush();
    }
}
