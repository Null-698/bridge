package app.localbridge.relay;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;

public final class BluetoothCodecCheck {
    public static void main(String[] args) throws Exception {
        ByteBuffer pcm = ByteBuffer.allocate(640).order(ByteOrder.LITTLE_ENDIAN);
        for (int i = 0; i < 320; i++) {
            pcm.putShort((short) (((i * 733 + (i % 7) * 2371) % 30000) - 15000));
        }
        byte[] encoded = BluetoothVoiceCodec.encode(pcm.array());
        var sha = MessageDigest.getInstance("SHA-256");
        var hex = HexFormat.of();
        if (!hex.formatHex(sha.digest(encoded)).equals("3ff526dfe0df0726eb9daf5741298b4464586596543c1a68cbecb049707d6491")
                || !hex.formatHex(sha.digest(BluetoothVoiceCodec.decode(encoded))).equals("35a9d8f7733fdec7c9a2e93e5aa8b796d218a0c275932a7a9bd069bdb67897e9")
                || !Arrays.equals(new byte[640], BluetoothVoiceCodec.decode(BluetoothVoiceCodec.encode(new byte[640])))) {
            throw new AssertionError("Bluetooth codec contract failed");
        }
        var wire = new VoiceWire(new byte[16], BluetoothVoiceCodec.FRAME_BYTES);
        byte[] packet = wire.seal(VoiceWire.PCM, encoded);
        if (packet.length != 108) throw new AssertionError("Voice packet no longer fits the minimum GATT payload");
        System.out.println("Android Bluetooth codec vector, silence, and encrypted packet size matched");
    }
}
