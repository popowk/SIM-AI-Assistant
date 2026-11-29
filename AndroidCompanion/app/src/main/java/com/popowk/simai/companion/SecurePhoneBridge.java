package com.popowk.simai.companion;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.ParcelFileDescriptor;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.system.Os;
import android.system.OsConstants;
import java.io.*;
import java.net.Socket;
import java.security.*;
import java.security.cert.Certificate;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.*;

/** Shizuku-authorized TLS listener. Initial trust is provisioned only through
 * the already-authorized physical USB ADB private app directory. */
final class SecurePhoneBridge {
    static final int PORT = 18766;
    private static final String PREFS = "simai_secure_wifi";
    // Independent of the permanent APK signer. Migrate the LAN certificate once.
    private static final String ALIAS = "simai_wifi_server_ec_v2";
    private static final String BOOTSTRAP = "wifi-trust-private";
    private volatile String serverPin = "";
    private volatile String stage = "WAITING";
    private long nextStatusLog;
    private long nextHandshakeLog;
    private long nextStartAttempt;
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
    private static synchronized KeyStore keyStore() throws Exception {
        KeyStore ks = KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        if (!ks.containsAlias(ALIAS)) {
            KeyPairGenerator g = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore");
            g.initialize(new KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(new java.security.spec.ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_SHA256, KeyProperties.DIGEST_SHA384, KeyProperties.DIGEST_SHA512)
                .setCertificateSubject(new javax.security.auth.x500.X500Principal("CN=SIM AI Companion"))
                .setCertificateNotBefore(new Date(System.currentTimeMillis() - 86400000L))
                .setCertificateNotAfter(new Date(System.currentTimeMillis() + 315360000000L))
                .build());
            g.generateKeyPair();
            ks.load(null);
        }
        return ks;
    }
    static boolean isEnabled(Context context) {
        return prefs(context).getBoolean("enabled", true);
    }
    static synchronized void enable(Context context) {
        prefs(context).edit().putBoolean("enabled", true).commit();
    }
    static synchronized void disable(Context context) {
        prefs(context).edit().putBoolean("enabled", false).remove("token").commit();
        new android.util.AtomicFile(new File(context.getFilesDir(), BOOTSTRAP)).delete();
    }
    private static synchronized String prepareTrust(Context context) throws Exception {
        if (!isEnabled(context) || !ShizukuTelephonyBridge.isReady()) throw new IOException("WIFI_NOT_READY");
        Certificate cert = keyStore().getCertificate(ALIAS);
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
    boolean audioReady() { return enabled() && server != null && audio.ready(); }
    boolean listening() { return server != null && enabled(); }

    private void reportStatus() {
        long now = android.os.SystemClock.elapsedRealtime();
        if (now < nextStatusLog) return;
        nextStatusLog = now + 15000;
        AndroidDiagnostics.event(context, "WIFI_TLS_STATUS", "enabled=" + isEnabled(context) +
            " shizuku=" + ShizukuTelephonyBridge.isReady() + " listening=" + listening() +
            " audio=" + audioReady() + " trust=" + new File(context.getFilesDir(), BOOTSTRAP).isFile() +
            " stage=" + stage);
    }

    // Keep the existing AndroidKeyStore certificate and private key. Some
    // Android TLS providers cannot enumerate AndroidKeyStore with a generic
    // KeyManagerFactory; select the exact non-exportable key explicitly.
    private static X509ExtendedKeyManager serverKeyManager() throws Exception {
        KeyStore ks = keyStore();
        PrivateKey key = (PrivateKey) ks.getKey(ALIAS, null);
        Certificate[] raw = ks.getCertificateChain(ALIAS);
        if (key == null || raw == null || raw.length == 0) throw new KeyStoreException("NO_SERVER_KEY");
        java.security.cert.X509Certificate[] chain =
            Arrays.copyOf(raw, raw.length, java.security.cert.X509Certificate[].class);
        return new X509ExtendedKeyManager() {
            private boolean supported(String type) {
                return "EC".equalsIgnoreCase(type);
            }
            @Override public String[] getClientAliases(String t, Principal[] i) { return null; }
            @Override public String chooseClientAlias(String[] t, Principal[] i, Socket socket) { return null; }
            @Override public String[] getServerAliases(String t, Principal[] i) {
                return supported(t) ? new String[]{ALIAS} : null;
            }
            @Override public String chooseServerAlias(String t, Principal[] i, Socket socket) {
                return supported(t) ? ALIAS : null;
            }
            @Override public String chooseEngineServerAlias(String t, Principal[] i, SSLEngine engine) {
                return supported(t) ? ALIAS : null;
            }
            @Override public java.security.cert.X509Certificate[] getCertificateChain(String alias) {
                return ALIAS.equals(alias) ? chain.clone() : null;
            }
            @Override public PrivateKey getPrivateKey(String alias) { return ALIAS.equals(alias) ? key : null; }
        };
    }

    // Prove the phone's own provider can present the exact certificate and
    // complete a real TLS handshake before announcing the LAN endpoint.
    private static void selfTest(SSLContext serverContext) throws Exception {
        final Certificate expected = keyStore().getCertificate(ALIAS);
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
            stage = "KEY_MANAGER";
            SSLContext tls = SSLContext.getInstance("TLS");
            tls.init(new KeyManager[]{serverKeyManager()}, null, new SecureRandom());
            stage = "SELF_TEST";
            selfTest(tls);
            AndroidDiagnostics.event(context, "WIFI_TLS_SELF_TEST", "result=OK");
            stage = "TRUST";
            serverPin = prepareTrust(context);
            stage = "BIND";
            SSLServerSocket listener = (SSLServerSocket) tls.getServerSocketFactory().createServerSocket(PORT, 8);
            listener.setEnabledProtocols(new String[]{"TLSv1.2", "TLSv1.3"});
            listener.setNeedClientAuth(false);
            ThreadPoolExecutor executor = new ThreadPoolExecutor(2, 6, 30, TimeUnit.SECONDS,
                    new ArrayBlockingQueue<>(8), job -> {
                Thread t = new Thread(job, "SIMAI-TLS-Client"); t.setDaemon(true); return t;
            });
            pool = executor; server = listener;
            stage = "LISTENING"; nextStatusLog = 0; reportStatus();
            Thread accept = new Thread(() -> {
                while (server == listener && enabled()) {
                    try {
                        SSLSocket socket = (SSLSocket) listener.accept();
                        clients.add(socket);
                        try {
                            executor.execute(() -> {
                                try (SSLSocket client = socket) {
                                    client.setSoTimeout(5000); client.setTcpNoDelay(true);
                                    client.startHandshake();
                                    if (enabled() && server == listener) handler.handle(client);
                                } catch (Exception failure) {
                                    long failedAt = android.os.SystemClock.elapsedRealtime();
                                    synchronized (SecurePhoneBridge.this) {
                                        if (failedAt >= nextHandshakeLog) {
                                            nextHandshakeLog = failedAt + 5000;
                                            AndroidDiagnostics.event(context, "WIFI_TLS_CLIENT_FAILURE",
                                                "error=" + failure.getClass().getSimpleName() +
                                                " tlsReason=" + handshakeReason(failure));
                                        }
                                    }
                                } finally { clients.remove(socket); }
                            });
                        } catch (RejectedExecutionException rejected) {
                            clients.remove(socket); socket.close();
                        }
                    } catch (IOException closed) { break; }
                }
                synchronized (SecurePhoneBridge.this) {
                    if (server == listener) {
                        stage = "ACCEPT_STOPPED"; stop();
                        nextStatusLog = 0; reportStatus();
                    }
                }
            }, "SIMAI-TLS-Listener");
            accept.setDaemon(true); accept.start();
        } catch (Exception failed) {
            String failedStage = stage;
            AndroidDiagnostics.event(context, "WIFI_TLS_START_FAILURE",
                "stage=" + failedStage + " error=" + failed.getClass().getSimpleName() +
                " tlsReason=" + handshakeReason(failed));
            stop();
            stage = failedStage + "_" + failed.getClass().getSimpleName();
            reportStatus();
        }
    }

    synchronized void stop() {
        SSLServerSocket old = server; server = null; serverPin = "";
        if (old != null) try { old.close(); } catch (IOException ignored) {}
        for (Socket socket : clients) try { socket.close(); } catch (IOException ignored) {}
        clients.clear();
        ThreadPoolExecutor executor = pool; pool = null;
        if (executor != null) executor.shutdownNow();
        audio.stop();
    }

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
    void relayAudio(Socket socket, java.util.function.BooleanSupplier sameCall) throws Exception {
        if (!audioReady() || !sameCall.getAsBoolean()) { socket.getOutputStream().write("ERR SHIZUKU_NOT_READY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII)); return; }
        ParcelFileDescriptor[] pair = ParcelFileDescriptor.createSocketPair();
        ParcelFileDescriptor app = pair[0], shell = pair[1];
        boolean started;
        try { started = audio.start(shell); } finally { try { shell.close(); } catch (Exception ignored) {} }
        if (!started) {
            closePair(app);
            socket.getOutputStream().write("ERR SHIZUKU_AUDIO_BUSY\n".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
            return;
        }
        socket.setSoTimeout(6000);
        java.util.concurrent.atomic.AtomicBoolean finished = new java.util.concurrent.atomic.AtomicBoolean(false);
        Runnable finish = () -> {
            if (!finished.compareAndSet(false, true)) return;
            closePair(app);
            try { socket.close(); } catch (IOException ignored) {}
        };
        Thread watchdog = new Thread(() -> {
            long deadline = android.os.SystemClock.elapsedRealtime() + 185000;
            while (!finished.get()) {
                if (!enabled() || !audio.ready() || !sameCall.getAsBoolean() ||
                        android.os.SystemClock.elapsedRealtime() >= deadline) { finish.run(); break; }
                try { Thread.sleep(250); } catch (InterruptedException ignored) { break; }
            }
        }, "SIMAI-TLS-CallGuard");
        watchdog.setDaemon(true); watchdog.start();
        Thread uplink = new Thread(() -> {
            try { copy(socket.getInputStream(), new FileOutputStream(app.getFileDescriptor())); }
            catch (Exception ignored) {} finally { finish.run(); }
        }, "SIMAI-TLS-Uplink");
        uplink.setDaemon(true); uplink.start();
        try { copy(new FileInputStream(app.getFileDescriptor()), socket.getOutputStream()); }
        finally {
            finish.run(); watchdog.interrupt();
            try { uplink.join(1000); } catch (InterruptedException ignored) {}
        }
    }
}
