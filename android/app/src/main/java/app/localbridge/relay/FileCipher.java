package app.localbridge.relay;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

final class FileCipher {
    static final int OVERHEAD = 28;

    private FileCipher() {}

    private static Cipher cipher(int mode, byte[] key, byte[] nonce, String role, int sequence)
            throws GeneralSecurityException {
        var cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
        cipher.updateAAD(("bridge-file/1/" + role + "/" + sequence).getBytes(StandardCharsets.UTF_8));
        return cipher;
    }

    static byte[] seal(byte[] key, byte[] nonce, String role, int sequence, byte[] bytes, int count)
            throws GeneralSecurityException {
        byte[] body = cipher(Cipher.ENCRYPT_MODE, key, nonce, role, sequence).doFinal(bytes, 0, count);
        byte[] record = Arrays.copyOf(nonce, nonce.length + body.length);
        System.arraycopy(body, 0, record, nonce.length, body.length);
        return record;
    }

    static byte[] open(byte[] key, String role, int sequence, byte[] record)
            throws GeneralSecurityException {
        if (record.length < OVERHEAD) throw new GeneralSecurityException("Incomplete record");
        byte[] nonce = Arrays.copyOf(record, 12);
        return cipher(Cipher.DECRYPT_MODE, key, nonce, role, sequence).doFinal(record, 12, record.length - 12);
    }
}
