package app.localbridge.relay;

import android.content.Context;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import android.os.SystemClock;
import android.util.Base64;
import java.io.BufferedInputStream;
import java.io.IOException;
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
    interface Observer {
        void state(RootCallAudio audio, String status, boolean running, boolean ended);
    }

    private static final byte[] EMPTY = new byte[0];
    private final DatagramSocket socket;
    private final VoiceWire wire;
    private final byte[] key = new byte[16];
    private final Set<String> hosts;
    private final String apk;
    private final Observer observer;
    private final AtomicBoolean closed = new AtomicBoolean();
    private final ArrayBlockingQueue<byte[]> uplink = new ArrayBlockingQueue<>(5);
    private volatile SocketAddress peer;
    private volatile java.lang.Process helper;
    private volatile boolean ready;

    RootCallAudio(Context context, Observer observer) throws IOException {
        this.observer = observer;
        this.apk = context.getApplicationInfo().sourceDir;
        hosts = localAddresses(context);
        if (hosts.isEmpty()) throw new IOException("no local Wi-Fi address");
        new SecureRandom().nextBytes(key);
        wire = new VoiceWire(key);
        socket = new DatagramSocket(new InetSocketAddress("0.0.0.0", 0));
        socket.setSoTimeout(500);
    }

    JSONObject offer() throws JSONException {
        return new JSONObject().put("hosts", new JSONArray(hosts)).put("port", socket.getLocalPort())
                .put("audioKey", Base64.encodeToString(key, Base64.NO_WRAP));
    }

    void start() {
        new Thread(this::receive, "bridge-audio-network").start();
    }

    private void receive() {
        long started = SystemClock.elapsedRealtime();
        long last = started;
        byte[] data = new byte[VoiceWire.OVERHEAD + RootAudioMain.FRAME + 1];
        var packet = new DatagramPacket(data, data.length);
        try {
            while (!closed.get()) {
                long now = SystemClock.elapsedRealtime();
                if ((peer == null && now - started > 12_000) || (peer != null && now - last > 6_000)) {
                    finish("The iPhone’s local audio link timed out.");
                    return;
                }
                if (peer != null && !ready && now - started > 20_000) {
                    finish("The root helper did not start. Check Android’s root prompt.");
                    return;
                }
                try {
                    packet.setLength(data.length);
                    socket.receive(packet);
                } catch (SocketTimeoutException ignored) {
                    continue;
                }
                if (peer != null && !peer.equals(packet.getSocketAddress())) continue;
                // Before a peer is chosen, only an authenticated audio handshake can advance the receive counter.
                if (peer == null && (packet.getLength() != VoiceWire.OVERHEAD || data[0] != VoiceWire.HELLO)) continue;
                VoiceWire.Packet message;
                try {
                    message = wire.open(data, packet.getLength());
                } catch (GeneralSecurityException error) {
                    continue;
                }
                if (message == null) continue;
                last = SystemClock.elapsedRealtime();
                if (peer == null) {
                    peer = packet.getSocketAddress();
                    send(VoiceWire.HELLO, EMPTY);
                    new Thread(this::runHelper, "bridge-root-audio").start();
                } else if (message.kind() == VoiceWire.HELLO) {
                    send(VoiceWire.HELLO, EMPTY);
                } else if (message.kind() == VoiceWire.BYE) {
                    finish("iPhone audio ended. Use Android for the call.");
                } else if (!uplink.offer(message.payload())) {
                    uplink.poll();
                    uplink.offer(message.payload());
                }
            }
        } catch (Exception error) {
            finish("The call audio link stopped.");
        }
    }

    private void runHelper() {
        try {
            if (closed.get()) return;
            var process = new ProcessBuilder("su", "-c", rootCommand(apk))
                    .redirectError(ProcessBuilder.Redirect.DISCARD).start();
            helper = process;
            if (closed.get()) {
                process.destroy();
                return;
            }
            try (var input = new BufferedInputStream(process.getInputStream())) {
                if (!Arrays.equals(input.readNBytes(RootAudioMain.READY.length), RootAudioMain.READY)) {
                    finish("Root was denied or this Android device doesn’t expose its cellular audio endpoints.");
                    return;
                }
                ready = true;
                observer.state(this, "Call audio is on the iPhone.", true, false);
                new Thread(() -> writeMicrophone(process), "bridge-audio-uplink").start();
                byte[] frame = new byte[RootAudioMain.FRAME];
                while (!closed.get() && input.readNBytes(frame, 0, frame.length) == frame.length) {
                    send(VoiceWire.PCM, frame);
                }
            }
            finish("Android stopped supplying cellular audio.");
        } catch (Exception error) {
            finish("Bridge couldn’t start the Android root audio helper.");
        }
    }

    private void writeMicrophone(java.lang.Process process) {
        try (var out = process.getOutputStream()) {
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
        if (closed.get() || peer == null) return;
        byte[] data = wire.seal(kind, payload);
        socket.send(new DatagramPacket(data, data.length, peer));
    }

    void finish(String reason) {
        if (!closed.compareAndSet(false, true)) return;
        socket.close();
        java.lang.Process process = helper;
        if (process != null) process.destroy();
        uplink.clear();
        observer.state(this, reason, false, true);
    }

    private static String rootCommand(String apk) {
        String classpath = apk.replace("'", "'\\''");
        return "exec /system/bin/app_process '-Djava.class.path=" + classpath
                + "' /system/bin --nice-name=bridge_call_audio " + RootAudioMain.class.getName();
    }

    private static Set<String> localAddresses(Context context) throws IOException {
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
