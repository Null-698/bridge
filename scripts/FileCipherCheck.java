package app.localbridge.relay;

import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;

public final class FileCipherCheck {
    private static final String EXPECTED = "ef86a9e2743f0eaf658a96e5372a147ad25ca7a13af43bb6ac8f5d3bc6ce4710";

    public static void main(String[] args) throws Exception {
        byte[] key = new byte[32];
        byte[] nonce = new byte[12];
        byte[] chunk = new byte[65_536];
        for (int i = 0; i < key.length; i++) key[i] = (byte) i;
        for (int i = 0; i < nonce.length; i++) nonce[i] = (byte) (i + 40);
        for (int i = 0; i < chunk.length; i++) chunk[i] = (byte) (i * 11);
        var hash = MessageDigest.getInstance("SHA-256");
        check(hash, key, nonce, "server-auth", 0, chunk, 16);
        nonce[11]++;
        check(hash, key, nonce, "client", 1, chunk, chunk.length);
        nonce[11]++;
        check(hash, key, nonce, "client", 2, chunk, 0);
        if (!EXPECTED.equals(HexFormat.of().formatHex(hash.digest()))) throw new AssertionError("File record mismatch");
    }

    private static void check(MessageDigest hash, byte[] key, byte[] nonce, String role, int sequence, byte[] chunk, int size)
            throws Exception {
        byte[] record = FileCipher.seal(key, nonce, role, sequence, chunk, size);
        hash.update(record);
        if (record.length != size + FileCipher.OVERHEAD
                || !Arrays.equals(Arrays.copyOf(chunk, size), FileCipher.open(key, role, sequence, record))) {
            throw new AssertionError("File record round trip failed");
        }
        try {
            FileCipher.open(key, role, sequence + 1, record);
            throw new AssertionError("Reordered file record was accepted");
        } catch (GeneralSecurityException expected) {
            // Each record authenticates its position.
        }
    }
}
