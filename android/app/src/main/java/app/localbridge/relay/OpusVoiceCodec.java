package app.localbridge.relay;

final class OpusVoiceCodec implements AutoCloseable {
    static final int FRAME_BYTES = 40;
    private static final boolean AVAILABLE = loadLibrary();
    private long handle;

    private OpusVoiceCodec(long handle) {
        this.handle = handle;
    }

    private static boolean loadLibrary() {
        try {
            System.loadLibrary("bridge_opus");
            return true;
        } catch (LinkageError error) {
            return false;
        }
    }

    static boolean isAvailable() {
        return AVAILABLE;
    }

    static OpusVoiceCodec open() {
        long handle = AVAILABLE ? createNative() : 0;
        return handle == 0 ? null : new OpusVoiceCodec(handle);
    }

    synchronized byte[] encode(byte[] pcm) {
        return handle == 0 ? null : encodeNative(handle, pcm);
    }

    synchronized byte[] decode(byte[] packet) {
        return handle == 0 ? null : decodeNative(handle, packet);
    }

    @Override public synchronized void close() {
        if (handle != 0) destroyNative(handle);
        handle = 0;
    }

    private static native long createNative();
    private static native void destroyNative(long handle);
    private static native byte[] encodeNative(long handle, byte[] input);
    private static native byte[] decodeNative(long handle, byte[] input);
}
