package com.popowk.simai.companion;

import java.net.InetAddress;
import java.security.MessageDigest;
import java.security.cert.X509Certificate;
import java.security.cert.CertificateException;
import java.util.concurrent.*;
import javax.net.ssl.*;
import org.junit.Test;
import static org.junit.Assert.*;

public class LanTlsIdentityTest {
    @Test public void persistedIdentitySupportsPinnedTLS() throws Exception {
        LanTlsIdentity created = LanTlsIdentity.create();
        LanTlsIdentity restored = LanTlsIdentity.load(created.encode());
        assertArrayEquals(created.certificate().getEncoded(), restored.certificate().getEncoded());
        assertTrue(restored.certificate().getKeyUsage()[0]);
        assertTrue(restored.certificate().getExtendedKeyUsage().contains("1.3.6.1.5.5.7.3.1"));
        handshake(restored, created.certificate(), "TLSv1.2");
        handshake(restored, created.certificate(), "TLSv1.3");
    }
    @Test public void unrelatedCertificateIsRejected() throws Exception {
        LanTlsIdentity server = LanTlsIdentity.create();
        try {
            handshake(server, LanTlsIdentity.create().certificate(), "TLSv1.2");
            fail("Wrong pin must never authenticate");
        } catch (SSLException expected) {}
    }
    private void handshake(LanTlsIdentity identity, X509Certificate expected, String protocol) throws Exception {
        byte[] pin = MessageDigest.getInstance("SHA-256").digest(expected.getEncoded());
        SSLContext client = SSLContext.getInstance("TLS");
        client.init(null, new TrustManager[]{new X509TrustManager() {
            public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
            public void checkClientTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                throw new CertificateException("CLIENT_NOT_ALLOWED");
            }
            public void checkServerTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                try {
                    if (chain == null || chain.length == 0 || !MessageDigest.isEqual(pin,
                            MessageDigest.getInstance("SHA-256").digest(chain[0].getEncoded())))
                        throw new CertificateException("PIN_MISMATCH");
                } catch (java.security.GeneralSecurityException e) { throw new CertificateException(e); }
            }
        }}, null);
        InetAddress local = InetAddress.getByName("127.0.0.1");
        try (SSLServerSocket listener = (SSLServerSocket) identity.serverContext().getServerSocketFactory()
                .createServerSocket(0, 1, local)) {
            listener.setSoTimeout(15000);
            listener.setEnabledProtocols(new String[]{protocol});
            CompletableFuture<Integer> receive = new CompletableFuture<>();
            Thread thread = new Thread(() -> {
                try (SSLSocket socket = (SSLSocket) listener.accept()) {
                    socket.setSoTimeout(15000); socket.startHandshake();
                    int value = socket.getInputStream().read();
                    socket.getOutputStream().write(value);
                    socket.getOutputStream().flush();
                    // Complete before closing: TLS close_notify can wait for the peer.
                    receive.complete(value);
                } catch (Exception failure) { receive.completeExceptionally(failure); }
            }, "TLS-test-peer");
            thread.setDaemon(true); thread.start();
            try (SSLSocket socket = (SSLSocket) client.getSocketFactory().createSocket(local, listener.getLocalPort())) {
                socket.setSoTimeout(15000); socket.setEnabledProtocols(new String[]{protocol});
                socket.startHandshake(); socket.getOutputStream().write(42); socket.getOutputStream().flush();
                assertEquals(42, socket.getInputStream().read());
                assertEquals(Integer.valueOf(42), receive.get(15, TimeUnit.SECONDS));
            } finally { receive.cancel(true); }
        }
    }
}
