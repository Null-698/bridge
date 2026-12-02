package app.localbridge.relay;

/** Independent IMA ADPCM frames, with a two-to-one conversion between 16 and 8 kHz. */
final class BluetoothVoiceCodec {
    static final int FRAME_BYTES = 83;
    private static final int SAMPLES = 160;
    private static final int[] STEP = {
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253,
        279, 307, 337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166,
        1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428,
        4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289,
        16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    };
    private static final int[] INDEX = {-1, -1, -1, -1, 2, 4, 6, 8};
    private int predictor;
    private int index;

    private BluetoothVoiceCodec(int predictor, int index) {
        this.predictor = predictor;
        this.index = index;
    }

    static byte[] encode(byte[] pcm) {
        byte[] encoded = new byte[FRAME_BYTES];
        boolean silent = true;
        for (byte value : pcm) {
            if (value != 0) { silent = false; break; }
        }
        if (silent) return encoded;
        int first = downsample(pcm, 0);
        // A small initial step avoids clipping the first few samples of each independent frame.
        int index = 30;
        var state = new BluetoothVoiceCodec(first, index);
        put(encoded, 0, first);
        encoded[2] = (byte) index;
        for (int sample = 1; sample < SAMPLES; sample++) {
            int difference = downsample(pcm, sample) - state.predictor;
            int step = STEP[state.index];
            int level = Math.abs(difference);
            int code = difference < 0 ? 8 : 0;
            if (level >= step) { code |= 4; level -= step; }
            if (level >= step / 2) { code |= 2; level -= step / 2; }
            if (level >= step / 4) code |= 1;
            state.apply(code);
            int nibble = sample - 1;
            encoded[3 + nibble / 2] |= (byte) (code << ((nibble & 1) * 4));
        }
        return encoded;
    }

    static byte[] decode(byte[] encoded) {
        if (encoded.length != FRAME_BYTES || (encoded[2] & 255) >= STEP.length) return null;
        byte[] pcm = new byte[SAMPLES * 4];
        int previous = get(encoded, 0);
        var state = new BluetoothVoiceCodec(previous, encoded[2] & 255);
        put(pcm, 0, previous);
        put(pcm, 2, previous);
        for (int sample = 1; sample < SAMPLES; sample++) {
            int nibble = sample - 1;
            int code = (encoded[3 + nibble / 2] >> ((nibble & 1) * 4)) & 15;
            int next = state.apply(code);
            put(pcm, sample * 4, (previous + next) / 2);
            put(pcm, sample * 4 + 2, next);
            previous = next;
        }
        return pcm;
    }

    private int apply(int code) {
        int step = STEP[index];
        int delta = step / 8;
        if ((code & 4) != 0) delta += step;
        if ((code & 2) != 0) delta += step / 2;
        if ((code & 1) != 0) delta += step / 4;
        predictor = Math.max(-32768, Math.min(32767, predictor + ((code & 8) == 0 ? delta : -delta)));
        index = Math.max(0, Math.min(STEP.length - 1, index + INDEX[code & 7]));
        return predictor;
    }

    private static int downsample(byte[] pcm, int sample) {
        return (get(pcm, sample * 4) + get(pcm, sample * 4 + 2)) / 2;
    }

    private static int get(byte[] bytes, int offset) {
        return (short) ((bytes[offset] & 255) | bytes[offset + 1] << 8);
    }

    private static void put(byte[] bytes, int offset, int value) {
        bytes[offset] = (byte) value;
        bytes[offset + 1] = (byte) (value >> 8);
    }
}
