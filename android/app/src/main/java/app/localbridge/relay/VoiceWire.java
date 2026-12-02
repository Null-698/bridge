package app.localbridge.relay;

import java.nio.ByteBuffer;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;

final class VoiceWire {
    static final int HELLO = 0, PCM = 1, BYE = 2;
    static final int OVERHEAD = 25;
    private static final int FROM_ANDROID = 0x42524441;
    private static final int FROM_IPHONE = 0x42524449;
    private final SecretKeySpec key;
    private final int frameBytes;
    private long sent;
    private long received;

    VoiceWire(byte[] key, int frameBytes) {
        this.frameBytes = frameBytes;
        this.key = new SecretKeySpec(key.clone(), "AES");
    }

    synchronized byte[] seal(int kind, byte[] payload) throws GeneralSecurityException {
        long sequence = ++sent;
        byte[] header = ByteBuffer.allocate(9).put((byte) kind).putLong(sequence).array();
        Cipher cipher = cipher(Cipher.ENCRYPT_MODE, FROM_ANDROID, sequence, header);
        byte[] sealed = cipher.doFinal(payload);
        return ByteBuffer.allocate(header.length + sealed.length).put(header).put(sealed).array();
    }

    synchronized Packet open(byte[] datagram, int length) throws GeneralSecurityException {
        if (length != OVERHEAD && length != OVERHEAD + frameBytes) return null;
        byte[] header = Arrays.copyOf(datagram, 9);
        var bytes = ByteBuffer.wrap(header);
        int kind = bytes.get() & 0xff;
        long sequence = bytes.getLong();
        if (sequence <= received || kind > BYE || (kind == PCM) != (length > OVERHEAD)) return null;
        Cipher cipher = cipher(Cipher.DECRYPT_MODE, FROM_IPHONE, sequence, header);
        byte[] payload = cipher.doFinal(datagram, 9, length - 9);
        received = sequence;
        return new Packet(kind, payload);
    }

    private Cipher cipher(int mode, int direction, long sequence, byte[] header) throws GeneralSecurityException {
        byte[] nonce = ByteBuffer.allocate(12).putInt(direction).putLong(sequence).array();
        var cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, key, new GCMParameterSpec(128, nonce));
        cipher.updateAAD(header);
        return cipher;
    }

    record Packet(int kind, byte[] payload) {}
}
