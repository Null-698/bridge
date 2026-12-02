package app.localbridge.relay;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import android.os.SystemClock;
import android.util.Base64;
import java.io.BufferedInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.Inet4Address;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.SocketAddress;
import java.net.SocketTimeoutException;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.Set;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

final class RootCallAudio {
    interface BluetoothSender {
        void send(RootCallAudio audio, byte[] packet);
    }

    interface Observer {
        void state(RootCallAudio audio, String status, boolean running, boolean ended);
    }

    private static final byte[] EMPTY = new byte[0];
    private final DatagramSocket socket;
    private final BluetoothSender bluetooth;
    private final long started = SystemClock.elapsedRealtime();
    private volatile long last = started;
    private volatile boolean established;
    private final VoiceWire wire;
    private final OpusVoiceCodec opus;
    private final byte[] key = new byte[16];
    private final Set<String> hosts;
    private final String apk;
    private final Observer observer;
    private final AtomicBoolean closed = new AtomicBoolean();
    private final ArrayBlockingQueue<byte[]> uplink = new ArrayBlockingQueue<>(5);
    private volatile SocketAddress peer;
    private WirelessDebugAudio wirelessDebugging;
    private boolean allowRoot = true;
    private volatile PcmLink helper;
    private volatile boolean ready;

    RootCallAudio(Context context, BluetoothSender bluetooth, Observer observer) throws IOException {
        this(context, bluetooth, false, observer);
    }

    RootCallAudio(Context context, BluetoothSender bluetooth, boolean preferOpus, Observer observer) throws IOException {
        this.observer = observer;
        this.apk = context.getApplicationInfo().sourceDir;
        this.bluetooth = bluetooth;
        new SecureRandom().nextBytes(key);
        if (bluetooth == null) {
            hosts = localAddresses(context);
            if (hosts.isEmpty()) throw new IOException("no local Wi-Fi address");
            socket = new DatagramSocket(new InetSocketAddress("0.0.0.0", 0));
            socket.setSoTimeout(500);
        } else {
            hosts = Set.of();
            socket = null;
        }
        opus = preferOpus ? OpusVoiceCodec.open() : null;
        int frameBytes = opus != null ? OpusVoiceCodec.FRAME_BYTES
                : bluetooth == null ? RootAudioMain.FRAME : BluetoothVoiceCodec.FRAME_BYTES;
        wire = new VoiceWire(key, frameBytes);
    }

    static int packetSize(boolean opus) {
        return VoiceWire.OVERHEAD + (opus ? OpusVoiceCodec.FRAME_BYTES : BluetoothVoiceCodec.FRAME_BYTES);
    }

    int bluetoothPacketSize() {
        return packetSize(opus != null);
    }

    boolean usesBluetooth() {
        return bluetooth != null;
    }

    void useWirelessDebugging(WirelessDebugAudio wirelessDebugging, boolean allowRoot) {
        this.wirelessDebugging = wirelessDebugging;
        this.allowRoot = allowRoot;
    }

    JSONObject offer() throws JSONException {
        var offer = new JSONObject().put("audioTransport", usesBluetooth() ? "bluetooth" : "wifi")
                .put("audioKey", Base64.encodeToString(key, Base64.NO_WRAP));
        if (opus != null) offer.put("audioCodec", "opus");
        if (socket != null) offer.put("hosts", new JSONArray(hosts)).put("port", socket.getLocalPort());
        return offer;
    }

    void start() {
        if (usesBluetooth()) {
            new Thread(this::watchBluetooth, "bridge-audio-bluetooth").start();
        } else {
            new Thread(this::receive, "bridge-audio-network").start();
        }
    }

    private boolean healthy() {
        if (closed.get()) return false;
        long now = SystemClock.elapsedRealtime();
        if ((!established && now - started > 12_000) || (established && now - last > 6_000)) {
            finish(usesBluetooth() ? "Bluetooth call audio timed out." : "The iPhone’s local audio link timed out.");
            return false;
        }
        if (established && !ready && now - started > 20_000) {
            finish("Android did not open both call audio directions. Check the selected helper.");
            return false;
        }
        return true;
    }

    private void watchBluetooth() {
        while (healthy()) SystemClock.sleep(400);
    }

    void receiveBluetooth(byte[] data) {
        if (usesBluetooth() && !closed.get()) receivePacket(data, data.length, null);
    }

    private void receive() {
        byte[] data = new byte[VoiceWire.OVERHEAD + RootAudioMain.FRAME + 1];
        var packet = new DatagramPacket(data, data.length);
        try {
            while (healthy()) {
                try {
                    packet.setLength(data.length);
                    socket.receive(packet);
                } catch (SocketTimeoutException ignored) {
                    continue;
                }
                if (peer != null && !peer.equals(packet.getSocketAddress())) continue;
                receivePacket(data, packet.getLength(), packet.getSocketAddress());
            }
        } catch (IOException error) {
            finish("The Wi-Fi call audio link stopped.");
        }
    }

    private void receivePacket(byte[] data, int length, SocketAddress source) {
        // Before a peer is chosen, only an authenticated hello can advance the receive counter.
        if (!established && (length != VoiceWire.OVERHEAD || data[0] != VoiceWire.HELLO)) return;
        try {
            VoiceWire.Packet message = wire.open(data, length);
            if (message == null) return;
            last = SystemClock.elapsedRealtime();
            if (!established) {
                peer = source;
                established = true;
                send(VoiceWire.HELLO, EMPTY);
                new Thread(this::runHelper, "bridge-android-audio").start();
            } else if (message.kind() == VoiceWire.HELLO) {
                send(VoiceWire.HELLO, EMPTY);
            } else if (message.kind() == VoiceWire.BYE) {
                finish("iPhone audio ended. Use Android for the call.");
            } else {
                byte[] frame = opus != null ? opus.decode(message.payload())
                        : usesBluetooth() ? BluetoothVoiceCodec.decode(message.payload()) : message.payload();
                if (frame != null && !uplink.offer(frame)) {
                    uplink.poll();
                    uplink.offer(frame);
                }
            }
        } catch (GeneralSecurityException ignored) {
            // Reject malformed or unauthenticated packets without interrupting the call.
        } catch (IOException error) {
            finish("The call audio link stopped.");
        }
    }

    private void runHelper() {
        if (closed.get()) return;
        boolean wirelessReady = wirelessDebugging != null && wirelessDebugging.ready();
        try {
            if (wirelessReady) {
                try {
                    var connection = wirelessDebugging.startCall();
                    if (relayAudio(new PcmLink(connection.getInputStream(), connection.getOutputStream(),
                            connection, "Wireless debugging"))) return;
                } catch (IOException error) {
                    if (ready) throw error;
                }
            }
            if (allowRoot && !closed.get()) {
                var process = new ProcessBuilder("su", "-c", WirelessDebugAudio.helperCommand(apk, ""))
                        .redirectError(ProcessBuilder.Redirect.DISCARD).start();
                if (relayAudio(new PcmLink(process.getInputStream(), process.getOutputStream(),
                        process::destroy, "root"))) return;
                finish("The root helper couldn’t open both cellular audio endpoints. Check Android’s root prompt.");
            } else if (!closed.get()) {
                finish(wirelessReady ? "Wireless debugging couldn’t open both cellular audio endpoints."
                        : "Connect the Wireless debugging helper from Bridge on Android.");
            }
        } catch (IOException | GeneralSecurityException error) {
            finish(ready ? "Android stopped supplying cellular audio." : "Bridge couldn’t start the Android audio helper.");
        }
    }

    private boolean relayAudio(PcmLink link) throws IOException, GeneralSecurityException {
        helper = link;
        try (link; var input = new BufferedInputStream(link.input())) {
            if (closed.get()) return true;
            if (!Arrays.equals(input.readNBytes(RootAudioMain.READY.length), RootAudioMain.READY)) return false;
            int route = input.read();
            String routeName = switch (route) {
                case RootAudioMain.FRAMEWORK -> "system audio";
                case RootAudioMain.REDIRECTION -> "cellular redirection";
                case RootAudioMain.TELEPHONY -> "telephony port";
                default -> null;
            };
            if (routeName == null) return false;
            ready = true;
            observer.state(this, "Call audio connected via " + link.backend() + " · " + routeName, true, false);
            new Thread(() -> writeMicrophone(link.output()), "bridge-audio-uplink").start();
            byte[] frame = new byte[RootAudioMain.FRAME];
            while (!closed.get() && input.readNBytes(frame, 0, frame.length) == frame.length) {
                byte[] payload = opus != null ? opus.encode(frame)
                        : usesBluetooth() ? BluetoothVoiceCodec.encode(frame) : frame;
                if (payload != null) send(VoiceWire.PCM, payload);
            }
            finish("Android stopped supplying cellular audio.");
            return true;
        }
    }

    private void writeMicrophone(OutputStream output) {
        try (var out = output) {
            while (!closed.get()) {
                byte[] frame = uplink.poll(200, TimeUnit.MILLISECONDS);
                if (frame != null) {
                    out.write(frame);
                    out.flush();
                }
            }
        } catch (Exception error) {
            finish("Android stopped accepting the iPhone microphone.");
        }
    }

    private synchronized void send(int kind, byte[] payload) throws IOException, GeneralSecurityException {
        if (closed.get() || !established) return;
        byte[] data = wire.seal(kind, payload);
        if (bluetooth != null) bluetooth.send(this, data);
        else socket.send(new DatagramPacket(data, data.length, peer));
    }

    void finish(String reason) {
        if (!closed.compareAndSet(false, true)) return;
        if (opus != null) opus.close();
        if (socket != null) socket.close();
        PcmLink link = helper;
        if (link != null) link.close();
        uplink.clear();
        observer.state(this, reason, false, true);
    }

    private record PcmLink(InputStream input, OutputStream output, AutoCloseable connection, String backend)
            implements AutoCloseable {
        @Override public void close() {
            try { connection.close(); } catch (Exception ignored) { }
        }
    }

    static Set<String> localAddresses(Context context) throws IOException {
        Set<String> result = new LinkedHashSet<>();
        var manager = context.getSystemService(ConnectivityManager.class);
        if (manager != null) {
            for (var network : manager.getAllNetworks()) {
                var caps = manager.getNetworkCapabilities(network);
                var links = manager.getLinkProperties(network);
                if (caps == null || links == null || caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) continue;
                for (var link : links.getLinkAddresses()) {
                    if (link.getAddress() instanceof Inet4Address ip && !ip.isLoopbackAddress()) result.add(ip.getHostAddress());
                }
            }
        }
        var interfaces = NetworkInterface.getNetworkInterfaces();
        while (interfaces != null && interfaces.hasMoreElements()) {
            var device = interfaces.nextElement();
            String name = device.getName();
            if (!device.isUp() || !(name.startsWith("wlan") || name.startsWith("wifi") || name.startsWith("ap"))) continue;
            var addresses = device.getInetAddresses();
            while (addresses.hasMoreElements()) {
                if (addresses.nextElement() instanceof Inet4Address ip && !ip.isLoopbackAddress()) result.add(ip.getHostAddress());
            }
        }
        return result;
    }
}
