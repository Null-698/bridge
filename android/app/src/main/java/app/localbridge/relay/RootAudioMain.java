package app.localbridge.relay;

import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.InvocationTargetException;
import java.net.Socket;
import java.util.concurrent.atomic.AtomicBoolean;

public final class RootAudioMain {
    static final int RATE = 16_000;
    static final int FRAME = RATE / 50 * 2;
    static final byte[] READY = {'B', 'R', 'P', '2'};
    static final int FRAMEWORK = 1;
    static final int TELEPHONY = 2;
    static final int REDIRECTION = 3;

    private static final int SHELL_UID = 2000;
    private static final int[] RATES = {RATE, 48_000, 8_000};
    private static final String CALL_AUDIO = "android.permission.CALL_AUDIO_INTERCEPTION";
    private static final String CAPTURE_OUTPUT = "android.permission.CAPTURE_AUDIO_OUTPUT";

    private RootAudioMain() {}

    @SuppressWarnings("deprecation")
    public static void main(String[] args) {
        int uid = Process.myUid();
        boolean wireless = uid == SHELL_UID && args.length == 3 && "--wireless".equals(args[0]);
        boolean check = uid == 0 && args.length == 1 && "--check".equals(args[0]);
        if (!wireless && !check && (uid != 0 || args.length != 0)) System.exit(1);
        if (Looper.myLooper() == null) Looper.prepareMainLooper();
        try {
            Context context = systemContext();
            if (check) {
                if (context.getSystemService(AudioManager.class) == null) System.exit(3);
                System.out.println("bridge-helper-ready");
                System.exit(0);
                return;
            }
            new Thread(() -> run(context, args, wireless), "bridge-audio-session").start();
            Looper.loop();
        } catch (Exception error) {
            fail(error);
        }
    }

    private static void run(Context context, String[] args, boolean wireless) {
        try {
            if (wireless) {
                Context shell = context.createPackageContext("com.android.shell", 0);
                if (shell.getApplicationInfo().uid != SHELL_UID || (!hasPermission(shell, CALL_AUDIO)
                        && !hasPermission(shell, CAPTURE_OUTPUT))) {
                    System.err.println("This Android build does not grant call audio access to Wireless debugging.");
                    System.exit(3);
                }
                serveWireless(shell, Integer.parseInt(args[1]), WirelessDebugAudio.parseKey(args[2]));
            } else {
                try (var input = new FileInputStream(FileDescriptor.in);
                     var output = new FileOutputStream(FileDescriptor.out)) {
                    runCall(context, input, output, () -> {});
                }
            }
            System.exit(0);
        } catch (Exception error) {
            fail(error);
        }
    }

    private static void fail(Exception error) {
        Throwable cause = error instanceof InvocationTargetException invocation ? invocation.getCause() : error;
        System.err.println((cause == null ? error : cause).getClass().getSimpleName());
        System.exit(2);
    }

    private static Context systemContext() throws ReflectiveOperationException {
        Class<?> activityThread = Class.forName("android.app.ActivityThread");
        Object thread = activityThread.getMethod("systemMain").invoke(null);
        return (Context) activityThread.getMethod("getSystemContext").invoke(thread);
    }

    private static boolean hasPermission(Context context, String permission) {
        return Process.myUid() == 0 || context.checkPermission(permission, Process.myPid(), Process.myUid())
                == PackageManager.PERMISSION_GRANTED;
    }

    private static void serveWireless(Context context, int port, byte[] key) throws Exception {
        System.err.println("Bridge Wireless debugging helper is starting.");
        while (true) {
            try (Socket socket = WirelessDebugAudio.connect(port, key)) {
                if (!WirelessDebugAudio.waitForCall(socket)) return;
                try {
                    runCall(context, socket.getInputStream(), socket.getOutputStream(), () -> {
                        try { socket.shutdownInput(); } catch (IOException ignored) { }
                    });
                } catch (Exception error) {
                    // End this session when the handset has no usable audio route.
                    System.err.println("Bridge could not use both call audio endpoints on this call.");
                }
            }
            // The Android app owns the listener. Stopping it invalidates the key and ends this helper.
            SystemClock.sleep(250);
        }
    }

    private static void runCall(Context context, InputStream input, OutputStream output, Runnable interruptInput)
            throws Exception {
        var manager = context.getSystemService(AudioManager.class);
        if (manager == null) throw new IOException("Android audio service is unavailable");
        awaitCellularMode(manager);

        InputStream in = new BufferedInputStream(input);
        OutputStream out = new BufferedOutputStream(output);
        try (var route = selectRoute(context, manager)) {
            var running = new AtomicBoolean(true);
            var inputWorker = new Thread(() -> {
                byte[] pcm = new byte[FRAME];
                short[] wireSamples = new short[FRAME / 2];
                short[] deviceSamples = new short[route.rate / 50];
                try {
                    while (running.get() && in.readNBytes(pcm, 0, pcm.length) == pcm.length) {
                        decode(pcm, wireSamples);
                        resample(wireSamples, deviceSamples);
                        route.write(deviceSamples);
                    }
                } catch (IOException | RuntimeException ignored) {
                    // A stopped call or closed app connection ends both streams.
                } finally {
                    if (running.getAndSet(false)) route.stopRecording();
                }
            }, "bridge-audio-input");
            inputWorker.setDaemon(true);
            byte[] pcm = new byte[FRAME];
            short[] wireSamples = new short[FRAME / 2];
            short[] deviceSamples = route.firstDownlink;
            out.write(READY);
            out.write(route.type);
            out.flush();
            inputWorker.start();
            try {
                do {
                    resample(deviceSamples, wireSamples);
                    encode(wireSamples, pcm);
                    out.write(pcm);
                    out.flush();
                } while (running.get() && route.read(deviceSamples));
            } finally {
                running.set(false);
                interruptInput.run();
                route.stopPlayback();
                inputWorker.join(1000);
            }
        }
    }

    private static void awaitCellularMode(AudioManager manager) throws IOException {
        long deadline = SystemClock.elapsedRealtime() + 4_000;
        do {
            if (manager.getMode() == AudioManager.MODE_IN_CALL) return;
            SystemClock.sleep(100);
        } while (SystemClock.elapsedRealtime() < deadline);
        throw new IOException("No active cellular audio");
    }

    private static Route selectRoute(Context context, AudioManager manager) throws Exception {
        if (hasPermission(context, CALL_AUDIO)) {
            if (Process.myUid() == 0) {
                for (int rate : RATES) {
                    Route configured = tryRoute(() -> framework(manager, rate));
                    if (configured != null) return configured;
                }
            }
            if (canRedirect(manager)) {
                for (int rate : RATES) {
                    Route configured = tryRoute(() -> redirection(context, rate));
                    if (configured != null) return configured;
                }
            }
        }

        if (hasPermission(context, CAPTURE_OUTPUT)) {
            var devices = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS);
            for (var device : devices) {
                if (device.getType() != AudioDeviceInfo.TYPE_TELEPHONY || !device.isSink()) continue;
                for (int rate : RATES) {
                    Route configured = tryRoute(() -> telephony(context, device, rate));
                    if (configured != null) return configured;
                }
            }
        }

        throw new IOException("No usable pair of cellular audio endpoints");
    }

    private interface Candidate {
        Route open() throws ReflectiveOperationException, IOException;
    }

    private static Route tryRoute(Candidate candidate) {
        Route route = null;
        try {
            route = candidate.open();
            route.probe();
            return route;
        } catch (ReflectiveOperationException | IOException | RuntimeException error) {
            if (route != null) route.close();
            return null;
        }
    }

    private static Route framework(AudioManager manager, int rate) throws ReflectiveOperationException {
        AudioRecord downlink = (AudioRecord) AudioManager.class
                .getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat.class)
                .invoke(manager, format(rate, AudioFormat.CHANNEL_IN_MONO));
        try {
            AudioTrack uplink = (AudioTrack) AudioManager.class
                    .getMethod("getCallUplinkInjectionAudioTrack", AudioFormat.class)
                    .invoke(manager, format(rate, AudioFormat.CHANNEL_OUT_MONO));
            return new Route(downlink, uplink, rate, FRAMEWORK, null);
        } catch (ReflectiveOperationException | RuntimeException error) {
            if (downlink != null) downlink.release();
            throw error;
        }
    }

    private static boolean canRedirect(AudioManager manager) {
        try {
            return Boolean.TRUE.equals(AudioManager.class.getMethod("isPstnCallAudioInterceptable").invoke(manager));
        } catch (ReflectiveOperationException | RuntimeException unavailable) {
            return false;
        }
    }

    /**
     * Build the framework redirection endpoints with the caller's own context. The shell
     * process uses its OS-assigned package attribution and granted interception permission.
     */
    private static Route redirection(Context context, int rate) throws ReflectiveOperationException {
        int pstn = AudioManager.class.getField("CALL_REDIRECT_PSTN").getInt(null);
        int assistant = AudioAttributes.class.getField("USAGE_CALL_ASSISTANT").getInt(null);
        var capture = new AudioAttributes.Builder();
        AudioAttributes.Builder.class.getMethod("setInternalCapturePreset", int.class)
                .invoke(capture, MediaRecorder.AudioSource.VOICE_DOWNLINK);
        var recording = new AudioRecord.Builder().setContext(context)
                .setAudioFormat(format(rate, AudioFormat.CHANNEL_IN_MONO));
        AudioRecord.Builder.class.getMethod("setAudioAttributes", AudioAttributes.class).invoke(recording, capture.build());
        AudioRecord.Builder.class.getMethod("setCallRedirectionMode", int.class).invoke(recording, pstn);
        var downlink = recording.build();
        try {
            var playback = new AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
            AudioAttributes.Builder.class.getMethod("setSystemUsage", int.class).invoke(playback, assistant);
            var track = new AudioTrack.Builder().setContext(context).setAudioAttributes(playback.build())
                    .setAudioFormat(format(rate, AudioFormat.CHANNEL_OUT_MONO))
                    .setTransferMode(AudioTrack.MODE_STREAM);
            AudioTrack.Builder.class.getMethod("setCallRedirectionMode", int.class).invoke(track, pstn);
            return new Route(downlink, track.build(), rate, REDIRECTION, null);
        } catch (ReflectiveOperationException | RuntimeException error) {
            downlink.release();
            throw error;
        }
    }

    private static Route telephony(Context context, AudioDeviceInfo device, int rate) {
        int minInput = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
        int minOutput = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT);
        int frameBytes = rate / 50 * 2;
        AudioRecord downlink = new AudioRecord.Builder().setContext(context)
                .setAudioSource(MediaRecorder.AudioSource.VOICE_DOWNLINK)
                .setAudioFormat(format(rate, AudioFormat.CHANNEL_IN_MONO))
                .setBufferSizeInBytes(Math.max(minInput, frameBytes * 2)).build();
        try {
            AudioTrack uplink = new AudioTrack.Builder().setContext(context)
                    .setAudioAttributes(new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
                    .setAudioFormat(format(rate, AudioFormat.CHANNEL_OUT_MONO))
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setBufferSizeInBytes(Math.max(minOutput, frameBytes * 2)).build();
            return new Route(downlink, uplink, rate, TELEPHONY, device);
        } catch (RuntimeException error) {
            downlink.release();
            throw error;
        }
    }

    private static final class Route implements AutoCloseable {
        private final AudioRecord downlink;
        private final AudioTrack uplink;
        private final int rate;
        private final int type;
        private final AudioDeviceInfo target;
        private final short[] firstDownlink;
        private volatile boolean redirected = true;

        Route(AudioRecord downlink, AudioTrack uplink, int rate, int type, AudioDeviceInfo target) {
            this.downlink = downlink;
            this.uplink = uplink;
            this.rate = rate;
            this.type = type;
            this.target = target;
            this.firstDownlink = new short[rate / 50];
        }

        void probe() throws IOException {
            if (downlink == null || uplink == null || downlink.getState() != AudioRecord.STATE_INITIALIZED
                    || uplink.getState() != AudioTrack.STATE_INITIALIZED
                    || downlink.getSampleRate() != rate || uplink.getSampleRate() != rate
                    || downlink.getChannelCount() != 1 || uplink.getChannelCount() != 1) {
                throw new IOException("Cellular endpoint did not initialize");
            }
            if (target != null && !uplink.setPreferredDevice(target)) throw new IOException("No telephony output route");
            downlink.startRecording();
            uplink.play();
            if (downlink.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING
                    || uplink.getPlayState() != AudioTrack.PLAYSTATE_PLAYING) {
                throw new IOException("Cellular endpoint did not start");
            }

            var silence = new short[rate / 50];
            long deadline = SystemClock.elapsedRealtime() + 1_200;
            int recorded = 0;
            int written = 0;
            while (SystemClock.elapsedRealtime() < deadline) {
                if (written < silence.length) {
                    int count = uplink.write(silence, written, silence.length - written, AudioTrack.WRITE_NON_BLOCKING);
                    if (count < 0) throw new IOException("Cellular output refused audio");
                    written += count;
                }
                if (recorded < firstDownlink.length) {
                    int count = downlink.read(firstDownlink, recorded, firstDownlink.length - recorded, AudioRecord.READ_NON_BLOCKING);
                    if (count < 0) throw new IOException("Cellular input did not return audio");
                    recorded += count;
                }
                if (written == silence.length && recorded == firstDownlink.length && routeMatches()) return;
                SystemClock.sleep(10);
            }
            throw new IOException("Cellular audio probe timed out");
        }

        boolean read(short[] frame) {
            int received = 0;
            while (received < frame.length) {
                int count = downlink.read(frame, received, frame.length - received, AudioRecord.READ_BLOCKING);
                if (count <= 0) return false;
                received += count;
            }
            return true;
        }

        void write(short[] frame) throws IOException {
            int written = 0;
            while (written < frame.length) {
                // Stop supplying microphone samples if the audio policy reroutes this track.
                if (!redirected || !routeMatches()) throw new IOException("Telephony output changed");
                int count = uplink.write(frame, written, frame.length - written, AudioTrack.WRITE_BLOCKING);
                if (count <= 0) throw new IOException("Cellular output stopped");
                written += count;
            }
        }

        private boolean routeMatches() {
            if (target == null) return true;
            var routed = uplink.getRoutedDevice();
            return routed != null && routed.getType() == AudioDeviceInfo.TYPE_TELEPHONY && routed.getId() == target.getId();
        }

        void stopRecording() {
            try { if (downlink != null) downlink.stop(); } catch (IllegalStateException ignored) { }
        }

        void stopPlayback() {
            redirected = false;
            try { if (uplink != null) uplink.stop(); } catch (IllegalStateException ignored) { }
        }

        @Override public void close() {
            stopRecording();
            stopPlayback();
            if (downlink != null) downlink.release();
            if (uplink != null) uplink.release();
        }
    }

    private static AudioFormat format(int rate, int channel) {
        return new AudioFormat.Builder().setSampleRate(rate).setChannelMask(channel)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build();
    }

    static void resample(short[] from, short[] to) {
        if (from.length == to.length) {
            System.arraycopy(from, 0, to, 0, from.length);
        } else if (from.length > to.length) {
            int step = from.length / to.length;
            for (int i = 0; i < to.length; i++) {
                int sum = 0;
                for (int j = 0; j < step; j++) sum += from[i * step + j];
                to[i] = (short) (sum / step);
            }
        } else {
            int step = to.length / from.length;
            for (int i = 0; i < to.length; i++) {
                int position = i / step;
                int remainder = i % step;
                int left = from[position];
                int right = from[Math.min(position + 1, from.length - 1)];
                to[i] = (short) ((left * (step - remainder) + right * remainder) / step);
            }
        }
    }

    private static void decode(byte[] pcm, short[] samples) {
        for (int i = 0; i < samples.length; i++) {
            samples[i] = (short) ((pcm[i * 2] & 0xff) | (pcm[i * 2 + 1] << 8));
        }
    }

    private static void encode(short[] samples, byte[] pcm) {
        for (int i = 0; i < samples.length; i++) {
            pcm[i * 2] = (byte) samples[i];
            pcm[i * 2 + 1] = (byte) (samples[i] >> 8);
        }
    }
}
