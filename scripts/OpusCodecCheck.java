package app.localbridge.relay;

import java.util.Arrays;
import java.util.HexFormat;

public final class OpusCodecCheck {
    public static void main(String[] args) throws Exception {
        var reference = HexFormat.of().parseHex(
                "4883f8f32e1138c6c2f5225b89201e83d63cb286acaaebcaea1a47fb3a60ca6abd072eef6cc07ac8");
        try (var codec = OpusVoiceCodec.open()) {
            if (codec == null) throw new AssertionError("Opus library did not load.");
            byte[] decoded = codec.decode(reference);
            if (decoded == null || decoded.length != 640 || Arrays.equals(decoded, new byte[640])
                    || codec.decode(new byte[39]) != null || codec.encode(new byte[639]) != null) {
                throw new AssertionError("Opus PCM framing failed.");
            }
            var wire = new VoiceWire(new byte[16], OpusVoiceCodec.FRAME_BYTES);
            byte[] encoded = codec.encode(decoded);
            if (encoded == null || encoded.length != 40 || wire.seal(VoiceWire.PCM, encoded).length != 65) {
                throw new AssertionError("Encrypted Opus packet must fit the 65-byte GATT payload.");
            }
        }
        System.out.println("Android Opus codec decoded the reference frame and produced a 65-byte encrypted packet.");
    }
}
