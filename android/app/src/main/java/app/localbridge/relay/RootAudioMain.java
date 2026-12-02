package app.localbridge.relay;

import android.content.Context;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.os.Process;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.InvocationTargetException;

public final class RootAudioMain {
    static final int RATE = 16_000;
    static final int FRAME = RATE / 50 * 2;
    static final byte[] READY = {'B', 'R', 'P', '1'};

    private RootAudioMain() {}

    public static void main(String[] args) {
        if (Process.myUid() != 0) System.exit(1);
        try {
            Class<?> activityThread = Class.forName("android.app.ActivityThread");
            Object thread = activityThread.getMethod("systemMain").invoke(null);
            var context = (Context) activityThread.getMethod("getSystemContext").invoke(thread);
            var manager = context.getSystemService(AudioManager.class);
            if (manager == null) throw new IllegalStateException("audio service unavailable");
            run(manager);
            System.exit(0);
        } catch (Throwable error) {
            Throwable cause = error instanceof InvocationTargetException invocation ? invocation.getCause() : error;
            System.err.println((cause == null ? error : cause).getClass().getSimpleName());
            System.exit(2);
        }
    }

    private static void run(AudioManager manager) throws Exception {
        AudioRecord recorder = null;
        AudioTrack player = null;
        try {
            var input = format(AudioFormat.CHANNEL_IN_MONO);
            var output = format(AudioFormat.CHANNEL_OUT_MONO);
            recorder = (AudioRecord) AudioManager.class.getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class)
                    .invoke(manager, input);
            player = (AudioTrack) AudioManager.class.getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class)
                    .invoke(manager, output);
            if (recorder == null || player == null || recorder.getState() != AudioRecord.STATE_INITIALIZED
                    || player.getState() != AudioTrack.STATE_INITIALIZED) {
                throw new IllegalStateException("cellular audio endpoints unavailable");
            }
            player.play();
            recorder.startRecording();
            if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING
                    || player.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) {
                throw new IllegalStateException("cellular audio endpoints did not start");
            }
            var downlink = recorder;
            var uplink = player;
            var inputThread = new Thread(() -> {
                try (var in = new BufferedInputStream(new FileInputStream(FileDescriptor.in))) {
                    byte[] frame = new byte[FRAME];
                    for (int size = in.readNBytes(frame, 0, frame.length); size == frame.length;
                         size = in.readNBytes(frame, 0, frame.length)) {
                        int offset = 0;
                        while (offset < frame.length) {
                            int written = uplink.write(frame, offset, frame.length - offset, AudioTrack.WRITE_BLOCKING);
                            if (written <= 0) return;
                            offset += written;
                        }
                    }
                } catch (Exception ignored) {
                    // Closing the parent pipe stops the recorder and releases the audio endpoints.
                } finally {
                    try { downlink.stop(); } catch (IllegalStateException ignored) {}
                }
            }, "bridge-root-mic");
            inputThread.setDaemon(true);

            try (var out = new BufferedOutputStream(new FileOutputStream(FileDescriptor.out))) {
                out.write(READY);
                out.flush();
                inputThread.start();
                byte[] frame = new byte[FRAME];
                int offset = 0;
                for (;;) {
                    int count = recorder.read(frame, offset, frame.length - offset, AudioRecord.READ_BLOCKING);
                    if (count <= 0) break;
                    offset += count;
                    if (offset == frame.length) {
                        out.write(frame);
                        out.flush();
                        offset = 0;
                    }
                }
            }
        } finally {
            if (recorder != null) recorder.release();
            if (player != null) player.release();
        }
    }

    private static AudioFormat format(int channel) {
        return new AudioFormat.Builder().setSampleRate(RATE).setChannelMask(channel)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build();
    }
}
