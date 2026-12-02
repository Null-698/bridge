package app.localbridge.relay;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.json.JSONException;
import org.json.JSONObject;

final class Wire {
    static final int MAX_PACKET = 8192;
    private static final SecureRandom RANDOM = new SecureRandom();
    private final SecretKeySpec key;

    Wire(String code) {
        if (!code.matches("[0-9a-f]{32}")) throw new IllegalArgumentException("Invalid pairing key");
        byte[] raw = new byte[16];
        for (int i = 0; i < raw.length; i++) {
            raw[i] = (byte) Integer.parseInt(code.substring(i * 2, i * 2 + 2), 16);
        }
        key = new SecretKeySpec(raw, "AES");
    }

    byte[] seal(JSONObject message) throws GeneralSecurityException {
        byte[] nonce = new byte[12];
        RANDOM.nextBytes(nonce);
        var cipher = cipher(Cipher.ENCRYPT_MODE, nonce, "android");
        byte[] sealed = cipher.doFinal(message.toString().getBytes(StandardCharsets.UTF_8));
        int length = nonce.length + sealed.length;
        if (length > MAX_PACKET) throw new IllegalArgumentException("Packet too long");
        return ByteBuffer.allocate(2 + length).putShort((short) length).put(nonce).put(sealed).array();
    }

    JSONObject open(byte[] packet) throws GeneralSecurityException, JSONException {
        var cipher = cipher(Cipher.DECRYPT_MODE, Arrays.copyOf(packet, 12), "ios");
        byte[] clear = cipher.doFinal(packet, 12, packet.length - 12);
        return new JSONObject(new String(clear, StandardCharsets.UTF_8));
    }

    private Cipher cipher(int operation, byte[] nonce, String sender) throws GeneralSecurityException {
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(operation, key, new GCMParameterSpec(128, nonce));
        cipher.updateAAD(("bridge/1/" + sender).getBytes(StandardCharsets.US_ASCII));
        return cipher;
    }

    static final class Inbound {
        private final ByteArrayOutputStream buffer = new ByteArrayOutputStream();

        byte[] add(byte[] bytes) {
            if (buffer.size() + bytes.length > MAX_PACKET + 2) throw new IllegalArgumentException();
            buffer.writeBytes(bytes);
            if (buffer.size() < 2) return null;
            byte[] frame = buffer.toByteArray();
            int length = Short.toUnsignedInt(ByteBuffer.wrap(frame).getShort());
            if (length < 28 || length > MAX_PACKET || frame.length > length + 2) {
                throw new IllegalArgumentException();
            }
            if (frame.length < length + 2) return null;
            buffer.reset();
            return Arrays.copyOfRange(frame, 2, frame.length);
        }
    }
}
