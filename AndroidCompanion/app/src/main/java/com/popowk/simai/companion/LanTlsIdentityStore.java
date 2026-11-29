package com.popowk.simai.companion;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import java.io.*;
import java.security.*;
import java.util.Arrays;
import javax.crypto.*;
import javax.crypto.spec.GCMParameterSpec;

/** The TLS signing key is used in memory by standard JSSE, not by the
 * vendor's hardware signing callback. At rest it is authenticated-encrypted
 * with a non-exportable AndroidKeyStore AES key in the app-private directory. */
final class LanTlsIdentityStore {
    private static final String ALIAS = "simai_wifi_storage_aes_v3";
    private static final byte[] AAD = "SIMAI-LAN-IDENTITY-V3".getBytes(java.nio.charset.StandardCharsets.US_ASCII);
    private static final int MAX_BYTES = 32768;
    private static SecretKey storageKey(boolean existing) throws Exception {
        KeyStore keys = KeyStore.getInstance("AndroidKeyStore");
        keys.load(null);
        if (!keys.containsAlias(ALIAS)) {
            if (existing) throw new KeyStoreException("LAN_STORAGE_KEY_MISSING");
            KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
            generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build());
            generator.generateKey(); keys.load(null);
        }
        return (SecretKey) keys.getKey(ALIAS, null);
    }
    static synchronized LanTlsIdentity loadOrCreate(Context context) throws Exception {
        AtomicFile file = new AtomicFile(new File(context.getFilesDir(), "lan-identity-v3.enc"));
        byte[] encrypted = null;
        try (FileInputStream in = file.openRead()) {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            byte[] buffer = new byte[4096]; int n;
            while ((n = in.read(buffer)) != -1) {
                if (bytes.size() + n > MAX_BYTES) throw new IOException("LAN_IDENTITY_TOO_LARGE");
                bytes.write(buffer, 0, n);
            }
            encrypted = bytes.toByteArray();
        } catch (FileNotFoundException missing) {
            if (file.getBaseFile().exists()) throw missing;
        }
        SecretKey key = storageKey(encrypted != null);
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        if (encrypted != null) {
            if (encrypted.length < 29 || encrypted[0] != 3) throw new IOException("LAN_IDENTITY_FORMAT");
            cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, encrypted, 1, 12));
            cipher.updateAAD(AAD);
            byte[] plain = cipher.doFinal(encrypted, 13, encrypted.length - 13);
            try { return LanTlsIdentity.load(plain); }
            finally { Arrays.fill(plain, (byte)0); }
        }
        LanTlsIdentity identity = LanTlsIdentity.create();
        cipher.init(Cipher.ENCRYPT_MODE, key);
        cipher.updateAAD(AAD);
        byte[] iv = cipher.getIV();
        if (iv == null || iv.length != 12) throw new GeneralSecurityException("LAN_STORAGE_IV");
        byte[] plain = identity.encode();
        byte[] sealed;
        try { sealed = cipher.doFinal(plain); }
        finally { Arrays.fill(plain, (byte)0); }
        FileOutputStream out = file.startWrite();
        try {
            out.write(3); out.write(iv); out.write(sealed); file.finishWrite(out);
        } catch (IOException failure) { file.failWrite(out); throw failure; }
        return identity;
    }
}
