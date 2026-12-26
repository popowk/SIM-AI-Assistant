package com.popowk.simai.companion;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.ParcelFileDescriptor;
import android.system.Os;
import android.system.OsConstants;
import java.io.*;
import java.net.Socket;
import java.security.*;
import java.security.cert.Certificate;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;

/** Shizuku-authorized TLS listener. Initial trust can be provisioned by
 * explicit local comparison and approval or an already-authorized ADB. */
final class SecurePhoneBridge {
    static final int PORT = 18766;
    private static final String PREFS = "simai_secure_wifi";
    private static final String BOOTSTRAP = "wifi-trust-private";
    private volatile String serverPin = "";
    private volatile String stage = "WAITING";
    private final WirelessWatchdog watchdog = new WirelessWatchdog();
    private volatile SSLContext probeContext;
    private long nextStatusLog;
    private String lastSampledStage = "";
    private final WirelessStatusLogPolicy statusLogPolicy = new WirelessStatusLogPolicy();
    private long nextHandshakeLog;
    private long nextCapacityLog;
    private long nextStartAttempt;
    private long nextQuickRebind;
    interface Handler { void handle(Socket socket) throws Exception; }
    private final Context context;
    private final Handler handler;
    private final ShizukuAudioClient audio;
    private volatile SSLServerSocket server;
    private volatile ThreadPoolExecutor pool;
    private final Set<Socket> clients = ConcurrentHashMap.newKeySet();

    SecurePhoneBridge(Context context, Handler handler) {
        this.context = context.getApplicationContext();
        this.handler = handler;
        this.audio = new ShizukuAudioClient(context);
    }
    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }
    private static String hex(byte[] bytes) {
        StringBuilder b = new StringBuilder(bytes.length * 2);
        for (byte v : bytes) b.append(String.format(Locale.US, "%02x", v & 255));
        return b.toString();
    }
    static boolean isEnabled(Context context) {
        return prefs(context).getBoolean("enabled", true);
    }
    static synchronized void enable(Context context) {
        prefs(context).edit().putBoolean("enabled", true).commit();
    }
    static synchronized void disable(Context context) {
        DirectWiFiPairing.cancel();
        prefs(context).edit().putBoolean("enabled", false).remove("token").commit();
        new android.util.AtomicFile(new File(context.getFilesDir(), BOOTSTRAP)).delete();
    }
    private static synchronized String prepareTrust(Context context, Certificate cert) throws Exception {
        if (!isEnabled(context) || !ShizukuTelephonyBridge.isReady()) throw new IOException("WIFI_NOT_READY");
        String pin = hex(MessageDigest.getInstance("SHA-256").digest(cert.getEncoded()));
        SharedPreferences p = prefs(context);
        String token = p.getString("token", "");
        if (token == null || !token.matches("[a-f0-9]{64}")) {
            byte[] random = new byte[32]; new SecureRandom().nextBytes(random); token = hex(random);
        }
        if (!p.edit().putString("token", token).commit()) throw new IOException("PREFERENCE_WRITE");
        // Android private file; not exported by any HTTP endpoint, diagnostics, or NSD.
        // The Mac reads it only via run-as on one explicitly authorized physical USB device.
        android.util.AtomicFile file = new android.util.AtomicFile(new File(context.getFilesDir(), BOOTSTRAP));
        FileOutputStream output = file.startWrite();
        try {
            output.write((pin + ":" + token).getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            file.finishWrite(output);
        } catch (IOException failure) {
            file.failWrite(output); throw failure;
        }
        return pin;
    }
    private boolean enabled() { return isEnabled(context) && ShizukuTelephonyBridge.isReady(); }
    String discoveryPin() { return listening() ? serverPin : ""; }
    boolean authorize(String presented) {
        String token = prefs(context).getString("token", "");
        return enabled() && token != null && token.matches("[a-f0-9]{64}") &&
                presented != null && MessageDigest.isEqual(token.getBytes(java.nio.charset.StandardCharsets.US_ASCII),
                presented.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
    }
    DirectWiFiPairing.Reply pair(String action, org.json.JSONObject request) throws Exception {
        return DirectWiFiPairing.request(context, action, request, discoveryPin(),
                prefs(context).getString("token", ""));
    }
    boolean audioReady() { return enabled() && server != null && audio.ready(); }
    String audioStartupStage() { return audio.startupStage(); }
    void retryAudioAfterManager(java.util.function.BooleanSupplier idle) {
        if (enabled()) audio.retryAfterManager(idle);
    }
    boolean listening() { return server != null && enabled(); }

    private void reportStatus() {
        long now = android.os.SystemClock.elapsedRealtime();
        String currentStage = stage;
        if (now < nextStatusLog && currentStage.equals(lastSampledStage)) return;
        nextStatusLog = now + 15000;
        lastSampledStage = currentStage;
        boolean wanted = isEnabled(context);
        boolean shizukuReady = ShizukuTelephonyBridge.isReady();
        boolean listening = listening();
        boolean audioReady = audioReady();
        boolean trust = new File(context.getFilesDir(), BOOTSTRAP).isFile();
        String detail = "enabled=" + wanted + " shizuku=" + shizukuReady +
            " listening=" + listening + " audio=" + audioReady + " trust=" + trust +
            " stage=" + currentStage;
        if (statusLogPolicy.shouldLog(detail, wanted && shizukuReady && listening && audioReady && trust, now))
            AndroidDiagnostics.event(context, "WIFI_TLS_STATUS", detail);
    }

    // Prove the phone's own provider can present the exact certificate and
    // complete a real TLS handshake before announcing the LAN endpoint.
    private SSLContext selfTest(SSLContext serverContext, Certificate expected) throws Exception {
        final byte[] pin = MessageDigest.getInstance("SHA-256").digest(expected.getEncoded());
        SSLContext clientContext = SSLContext.getInstance("TLS");
        clientContext.init(null, new TrustManager[]{new X509TrustManager() {
            @Override public java.security.cert.X509Certificate[] getAcceptedIssuers() {
                return new java.security.cert.X509Certificate[0];
            }
            @Override public void checkClientTrusted(java.security.cert.X509Certificate[] chain, String auth)
                throws java.security.cert.CertificateException {
                throw new java.security.cert.CertificateException("CLIENT_NOT_ALLOWED");
            }
            @Override public void checkServerTrusted(java.security.cert.X509Certificate[] chain, String auth)
                throws java.security.cert.CertificateException {
                try {
                    if (chain == null || chain.length == 0 || !MessageDigest.isEqual(pin,
                            MessageDigest.getInstance("SHA-256").digest(chain[0].getEncoded())))
                        throw new java.security.cert.CertificateException("PIN_MISMATCH");
                } catch (GeneralSecurityException failure) {
                    throw new java.security.cert.CertificateException("PIN_CHECK", failure);
                }
            }
        }}, new SecureRandom());
        java.net.InetAddress loopback = java.net.InetAddress.getByName("127.0.0.1");
        try (SSLServerSocket listener = (SSLServerSocket) serverContext.getServerSocketFactory()
                .createServerSocket(0, 1, loopback)) {
            listener.setEnabledProtocols(new String[]{"TLSv1.2", "TLSv1.3"});
            listener.setSoTimeout(4000);
            FutureTask<Boolean> serverTest = new FutureTask<>(() -> {
                try (SSLSocket accepted = (SSLSocket) listener.accept()) {
                    accepted.setSoTimeout(4000);
                    accepted.startHandshake();
                    return accepted.getInputStream().read() == 42;
                } catch (Exception serverFailure) {
                    AndroidDiagnostics.event(context, "WIFI_TLS_SELF_TEST_SERVER_FAILURE",
                        "error=" + serverFailure.getClass().getSimpleName() + " tlsReason=" + handshakeReason(serverFailure));
                    throw serverFailure;
                }
            });
            Thread thread = new Thread(serverTest, "SIMAI-TLS-SelfTest");
            thread.setDaemon(true); thread.start();
            try (SSLSocket client = (SSLSocket) clientContext.getSocketFactory().createSocket()) {
                client.setEnabledProtocols(new String[]{"TLSv1.2", "TLSv1.3"});
                client.connect(new java.net.InetSocketAddress(loopback, listener.getLocalPort()), 3000);
                client.setSoTimeout(4000);
                client.startHandshake();
                client.getOutputStream().write(42); client.getOutputStream().flush();
                if (!serverTest.get(5, TimeUnit.SECONDS)) throw new SSLException("SELFTEST_FAILED");
            } finally { serverTest.cancel(true); }
        }
        return clientContext;
    }

    void statusDelivered() {
        watchdog.replied(android.os.SystemClock.elapsedRealtime());
    }

    // Exercise the actual bound port, pinned TLS, request worker and authenticated
    // ping. Never run under the bridge monitor or count the probe as a Mac reply.
    private boolean localPing(SSLContext tls) {
        String token = prefs(context).getString("token", "");
        if (token == null || !token.matches("[a-f0-9]{64}")) return false;
        try (SSLSocket socket = (SSLSocket) tls.getSocketFactory().createSocket()) {
            socket.setEnabledProtocols(new String[]{"TLSv1.2", "TLSv1.3"});
            socket.connect(new java.net.InetSocketAddress("127.0.0.1", PORT), 1000);
            socket.setSoTimeout(1500);
            socket.startHandshake();
            String request = "GET /ping HTTP/1.1\r\nHost: 127.0.0.1\r\nX-SIMAI-Token: " +
                    token + "\r\nConnection: close\r\n\r\n";
            socket.getOutputStream().write(request.getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            socket.getOutputStream().flush();
            InputStream input = socket.getInputStream();
            for (byte expected : "HTTP/1.1 200 ".getBytes(java.nio.charset.StandardCharsets.US_ASCII)) {
                if (input.read() != expected) return false;
            }
            return true;
        } catch (IOException | RuntimeException unavailable) {
            return false;
        }
    }

    /** True requests a fresh discovery announcement on the wireless worker. */
    boolean checkSilentListener(java.util.function.BooleanSupplier idle) {
        SSLServerSocket listener = server;
        SSLContext tls = probeContext;
        if (listener == null || tls == null) return false;
        long ticket = watchdog.begin(android.os.SystemClock.elapsedRealtime(),
                idle.getAsBoolean() && !audioRelayActive.get());
        if (ticket < 0) return false;
        boolean ok = localPing(tls);
        synchronized (this) {
            if (server != listener || !enabled()) return false;
            WirelessWatchdog.Action action = watchdog.finish(ticket, android.os.SystemClock.elapsedRealtime(),
                    ok, idle.getAsBoolean() && !audioRelayActive.get());
            if (action == WirelessWatchdog.Action.REFRESH) {
                String stage = NsdHelper.getWifiIpAddress(context) == null ? "NO_LAN" : "LOCAL_OK";
                AndroidDiagnostics.event(context, "WIFI_LISTENER_CHECK", "stage=" + stage);
                return true;
            }
            if (action == WirelessWatchdog.Action.RETRY) {
                AndroidDiagnostics.event(context, "WIFI_LISTENER_CHECK", "stage=RETRY");
            }
            if (action != WirelessWatchdog.Action.REBIND || !clients.isEmpty() ||
                    !idle.getAsBoolean() || audioRelayActive.get()) return false;
            AndroidDiagnostics.event(context, "WIFI_LISTENER_CHECK", "stage=REBIND");
            stage = "RESTARTING";
            closeListener();
            nextStartAttempt = 0;
            return true;
        }
    }

    private static String handshakeReason(Throwable error) {
        String text = "";
        for (int i = 0; error != null && i < 5; i++, error = error.getCause()) {
            text += " " + String.valueOf(error.getMessage()).toLowerCase(Locale.US);
        }
        if (text.contains("signature algorithm") || text.contains("signature scheme") ||
                text.contains("no suitable signature")) return "SIGNATURE";
        if (text.contains("private key") || text.contains("keystore") ||
                text.contains("key operation") || text.contains("signing failed")) return "KEY";
        if (text.contains("certificate") || text.contains("unknown ca")) return "CERTIFICATE";
        if (text.contains("cipher") || text.contains("no shared")) return "CIPHER";
        if (text.contains("protocol version") || text.contains("unsupported protocol")) return "PROTOCOL";
        if (text.contains("timed out") || text.contains("timeout")) return "TIMEOUT";
        if (text.contains("closed") || text.contains("eof") || text.contains("reset")) return "CLOSED";
        return "OTHER";
    }

    synchronized void reconcile() {
        if (!enabled()) {
            stage = isEnabled(context) ? "WAIT_SHIZUKU" : "DISABLED";
            if (server != null) stop();
            else audio.stop();
            reportStatus(); return;
        }
        audio.reconcile(true);
        if (server != null && !server.isClosed()) { reportStatus(); return; }
        if (server != null) stop();
        long now = android.os.SystemClock.elapsedRealtime();
        if (now < nextStartAttempt) { reportStatus(); return; }
        nextStartAttempt = now + 10000;
        try {
            stage = "IDENTITY";
            LanTlsIdentity identity = LanTlsIdentityStore.loadOrCreate(context);
            Certificate certificate = identity.certificate();
            stage = "KEY_MANAGER";
            SSLContext tls = identity.serverContext();
            stage = "SELF_TEST";
            probeContext = selfTest(tls, certificate);
            AndroidDiagnostics.event(context, "WIFI_TLS_SELF_TEST", "result=OK");
            stage = "TRUST";
            serverPin = prepareTrust(context, certificate);
            stage = "BIND";
            SSLServerSocket listener = (SSLServerSocket) tls.getServerSocketFactory().createServerSocket(PORT, 8);
            listener.setEnabledProtocols(new String[]{"TLSv1.2", "TLSv1.3"});
            listener.setNeedClientAuth(false);
            ThreadPoolExecutor executor = TlsListenerPolicy.clients(job -> {
                Thread t = new Thread(job, "SIMAI-TLS-Client"); t.setDaemon(true); return t;
            });
            pool = executor; server = listener;
            stage = "LISTENING"; nextStatusLog = 0; reportStatus();
            Thread accept = new Thread(() -> {
                int failures = 0;
                try {
                    while (server == listener && enabled()) {
                        final SSLSocket socket;
                        try {
                            socket = (SSLSocket) listener.accept();
                            failures = 0;
                        } catch (IOException error) {
                            int delay = TlsListenerPolicy.retryMillis(++failures,
                                server == listener && !listener.isClosed() && enabled());
                            if (delay < 0) break;
                            if (failures == 1) AndroidDiagnostics.event(context, "WIFI_TLS_ACCEPT_RETRY",
                                "error=" + error.getClass().getSimpleName());
                            try { Thread.sleep(delay); }
                            catch (InterruptedException interrupted) {
                                Thread.currentThread().interrupt();
                                break;
                            }
                            continue;
                        }
                        synchronized (SecurePhoneBridge.this) {
                            if (server != listener) {
                                try { socket.close(); } catch (IOException ignored) {}
                                break;
                            }
                            clients.add(socket);
                        }
                        try {
                            executor.execute(() -> {
                                String phase = "HANDSHAKE";
                                try (SSLSocket client = socket) {
                                    client.setSoTimeout(5000); client.setTcpNoDelay(true);
                                    client.startHandshake();
                                    phase = "REQUEST";
                                    if (enabled() && server == listener) handler.handle(client);
                                } catch (Exception failure) {
                                    long failedAt = android.os.SystemClock.elapsedRealtime();
                                    synchronized (SecurePhoneBridge.this) {
                                        if (failedAt >= nextHandshakeLog) {
                                            nextHandshakeLog = failedAt + 5000;
                                            AndroidDiagnostics.event(context, "WIFI_TLS_CLIENT_FAILURE",
                                                "stage=" + phase + " error=" + failure.getClass().getSimpleName() +
                                                " tlsReason=" + handshakeReason(failure));
                                        }
                                    }
                                } finally { clients.remove(socket); }
                            });
                        } catch (RejectedExecutionException rejected) {
                            clients.remove(socket);
                            try { socket.close(); } catch (IOException ignored) {}
                            long nowFull = android.os.SystemClock.elapsedRealtime();
                            if (server == listener && nowFull >= nextCapacityLog) {
                                nextCapacityLog = nowFull + 30_000;
                                AndroidDiagnostics.event(context, "WIFI_TLS_CAPACITY", "stage=BUSY");
                            }
                        }
                    }
                } finally {
                    // A dead accept thread can leave an open but unusable socket.
                    // Only retire our own generation. The health worker will rebind.
                    synchronized (SecurePhoneBridge.this) {
                        if (server == listener) {
                            stage = "ACCEPT_STOPPED";
                            // A previously healthy socket can be rebound by the next health tick.
                            // Failed starts still use the normal ten-second backoff.
                            long stoppedAt = android.os.SystemClock.elapsedRealtime();
                            if (failures > 0 && enabled() && stoppedAt >= nextQuickRebind) {
                                nextStartAttempt = 0;
                                nextQuickRebind = stoppedAt + 10_000;
                            }
                            closeListener();
                            if (!enabled()) audio.stop();
                            nextStatusLog = 0; reportStatus();
                        }
                    }
                }
            }, "SIMAI-TLS-Listener");
            accept.setDaemon(true); accept.start();
        } catch (Exception failed) {
            String failedStage = stage;
            AndroidDiagnostics.event(context, "WIFI_TLS_START_FAILURE",
                "stage=" + failedStage + " error=" + failed.getClass().getSimpleName() +
                " tlsReason=" + handshakeReason(failed));
            // TLS failure must not stop a healthy independent Shizuku audio service.
            closeListener();
            stage = failedStage + "_" + failed.getClass().getSimpleName();
            reportStatus();
        }
    }

    synchronized void stop() {
        watchdog.reset();
        closeListener();
        audio.stop();
    }

    private void closeListener() {
        SSLServerSocket old = server; server = null; serverPin = ""; probeContext = null;
        if (old != null) try { old.close(); } catch (IOException ignored) {}
        for (Socket socket : clients) try { socket.close(); } catch (IOException ignored) {}
        clients.clear();
        ThreadPoolExecutor executor = pool; pool = null;
        if (executor != null) executor.shutdownNow();
    }

    private final java.util.concurrent.atomic.AtomicBoolean audioRelayActive = new java.util.concurrent.atomic.AtomicBoolean(false);

    private static void closePair(ParcelFileDescriptor fd) {
        try { Os.shutdown(fd.getFileDescriptor(), OsConstants.SHUT_RDWR); } catch (Exception ignored) {}
        try { fd.close(); } catch (Exception ignored) {}
    }
    private static void copy(InputStream in, OutputStream out) throws IOException {
        byte[] buffer = new byte[4096]; int n;
        while ((n = in.read(buffer)) >= 0) {
            if (n == 0) continue;
            out.write(buffer, 0, n); out.flush();
        }
    }
    void relayAudio(Socket socket, java.util.function.BooleanSupplier sameCall, int protocol) throws Exception {
        if (!audioReady() || !sameCall.getAsBoolean()) { socket.getOutputStream().write("ERR SHIZUKU_NOT_READY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII)); return; }
        if (!audioRelayActive.compareAndSet(false, true)) {
            socket.getOutputStream().write("ERR SHIZUKU_AUDIO_BUSY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            return;
        }
        try {
            if (!sameCall.getAsBoolean() || !audioReady()) return;
            if (audio.usingShellFallback()) {
                ShizukuShellAudio.Pipe pipe = audio.openShellAudio(protocol);
                if (pipe == null) {
                    socket.getOutputStream().write("ERR SHIZUKU_AUDIO_BUSY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
                    return;
                }
                try {
                    if (sameCall.getAsBoolean() && audioReady())
                        relayConnected(socket, sameCall, pipe.input(), pipe.output(), pipe::close);
                } finally { pipe.close(); }
                return;
            }
            ParcelFileDescriptor[] pair = ParcelFileDescriptor.createSocketPair();
            ParcelFileDescriptor app = pair[0], shell = pair[1];
            try {
                boolean started;
                try { started = audio.start(shell, protocol); }
                finally { try { shell.close(); } catch (Exception ignored) {} }
                if (!started) {
                    socket.getOutputStream().write("ERR SHIZUKU_AUDIO_BUSY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
                    return;
                }
                relayConnected(socket, sameCall, new FileInputStream(app.getFileDescriptor()),
                        new FileOutputStream(app.getFileDescriptor()), () -> closePair(app));
            } finally { closePair(app); }
        } finally { audioRelayActive.set(false); }
    }

    private void relayConnected(Socket socket, java.util.function.BooleanSupplier sameCall,
                                InputStream downlink, OutputStream uplinkStream, Runnable closeAudio) throws Exception {
        socket.setSoTimeout(6000);
        java.util.concurrent.atomic.AtomicBoolean finished = new java.util.concurrent.atomic.AtomicBoolean(false);
        Runnable finish = () -> {
            if (!finished.compareAndSet(false, true)) return;
            try { socket.close(); } catch (IOException ignored) {}
            closeAudio.run();
        };
        Thread watchdog = new Thread(() -> {
            long deadline = android.os.SystemClock.elapsedRealtime() + 615000;
            while (!finished.get()) {
                if (!enabled() || !audio.ready() || !sameCall.getAsBoolean() ||
                        android.os.SystemClock.elapsedRealtime() >= deadline) { finish.run(); break; }
                try { Thread.sleep(250); } catch (InterruptedException ignored) { break; }
            }
        }, "SIMAI-TLS-CallGuard");
        watchdog.setDaemon(true); watchdog.start();
        Thread uplink = new Thread(() -> {
            try { copy(socket.getInputStream(), uplinkStream); }
            catch (Exception ignored) {} finally { finish.run(); }
        }, "SIMAI-TLS-Uplink");
        uplink.setDaemon(true); uplink.start();
        try { copy(downlink, socket.getOutputStream()); }
        finally {
            finish.run(); watchdog.interrupt();
            try { uplink.join(1000); } catch (InterruptedException ignored) {}
        }
    }
}
