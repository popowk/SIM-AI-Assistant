package com.popowk.simai.companion;

import java.io.*;
import java.math.BigInteger;
import java.security.*;
import java.security.cert.*;
import java.security.spec.ECGenParameterSpec;
import java.text.SimpleDateFormat;
import java.util.*;
import javax.net.ssl.*;
import javax.security.auth.x500.X500Principal;

/** Standard JCA software EC identity for JSSE. Certificate generation uses
 * JCA Signature and CertificateFactory; no custom cryptographic primitives.
 * The caller must encrypt persisted PKCS12 bytes with an app-private AES key. */
final class LanTlsIdentity {
    private static final String ALIAS = "lan";
    private final KeyStore store;
    private final char[] password = new char[0];

    private LanTlsIdentity(KeyStore store) { this.store = store; }

    static LanTlsIdentity create() throws Exception {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"), new SecureRandom());
        KeyPair pair = generator.generateKeyPair();
        X509Certificate cert = certificate(pair);
        KeyStore store = KeyStore.getInstance("PKCS12");
        store.load(null, new char[0]);
        store.setKeyEntry(ALIAS, pair.getPrivate(), new char[0], new java.security.cert.Certificate[]{cert});
        return new LanTlsIdentity(store);
    }

    static LanTlsIdentity load(byte[] bytes) throws Exception {
        KeyStore store = KeyStore.getInstance("PKCS12");
        store.load(new ByteArrayInputStream(bytes), new char[0]);
        LanTlsIdentity identity = new LanTlsIdentity(store);
        if (!(store.getKey(ALIAS, identity.password) instanceof PrivateKey))
            throw new KeyStoreException("LAN_KEY_MISSING");
        identity.certificate().checkValidity();
        identity.certificate().verify(identity.certificate().getPublicKey());
        return identity;
    }

    byte[] encode() throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        store.store(bytes, password);
        return bytes.toByteArray();
    }

    X509Certificate certificate() throws Exception {
        java.security.cert.Certificate certificate = store.getCertificate(ALIAS);
        if (!(certificate instanceof X509Certificate)) throw new KeyStoreException("LAN_CERT_MISSING");
        return (X509Certificate) certificate;
    }

    SSLContext serverContext() throws Exception {
        KeyManagerFactory km = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        km.init(store, password);
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(km.getKeyManagers(), null, new SecureRandom());
        return context;
    }

    private static X509Certificate certificate(KeyPair pair) throws Exception {
        // RFC 5280 TBSCertificate: P-256 SPKI, positive random serial,
        // ECDSA-with-SHA256, self-issued leaf, digitalSignature/serverAuth.
        byte[] algorithm = der(0x30, der(0x06, new byte[]{0x2a,(byte)0x86,0x48,(byte)0xce,0x3d,0x04,0x03,0x02}));
        byte[] name = new X500Principal("CN=SIM AI Companion LAN").getEncoded();
        SecureRandom random = new SecureRandom();
        BigInteger serial = new BigInteger(127, random).add(BigInteger.ONE);
        long now = System.currentTimeMillis();
        byte[] validity = der(0x30, time(now - 86400000L), time(now + 315360000000L));
        byte[] keyUsage = der(0x30, der(0x06, new byte[]{0x55,0x1d,0x0f}),
                der(0x01, new byte[]{(byte)0xff}), der(0x04, der(0x03, new byte[]{7,(byte)0x80})));
        byte[] eku = der(0x30, der(0x06, new byte[]{0x55,0x1d,0x25}),
                der(0x04, der(0x30, der(0x06, new byte[]{0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01}))));
        byte[] tbs = der(0x30, der(0xa0, der(0x02, new byte[]{2})), der(0x02, serial.toByteArray()),
                algorithm, name, validity, name, pair.getPublic().getEncoded(),
                der(0xa3, der(0x30, keyUsage, eku)));
        Signature signature = Signature.getInstance("SHA256withECDSA");
        signature.initSign(pair.getPrivate()); signature.update(tbs);
        byte[] encoded = der(0x30, tbs, algorithm, der(0x03, new byte[]{0}, signature.sign()));
        X509Certificate cert = (X509Certificate) CertificateFactory.getInstance("X.509")
                .generateCertificate(new ByteArrayInputStream(encoded));
        cert.checkValidity(); cert.verify(pair.getPublic());
        return cert;
    }

    private static byte[] time(long millis) {
        SimpleDateFormat format = new SimpleDateFormat("yyyyMMddHHmmss'Z'", Locale.US);
        format.setTimeZone(TimeZone.getTimeZone("UTC"));
        return der(0x18, format.format(new Date(millis)).getBytes(java.nio.charset.StandardCharsets.US_ASCII));
    }

    private static byte[] der(int tag, byte[]... parts) {
        int size = 0; for (byte[] part : parts) size += part.length;
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        out.write(tag);
        if (size < 128) out.write(size);
        else if (size <= 255) { out.write(0x81); out.write(size); }
        else { out.write(0x82); out.write(size >>> 8); out.write(size); }
        for (byte[] part : parts) out.write(part, 0, part.length);
        return out.toByteArray();
    }
}
