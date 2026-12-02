package app.localbridge.relay;

import android.content.Context;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * An opt-in, local-only channel for the audio helper the owner launched with Android platform tools.
 * The app never stores an ADB key, discovers ADB hosts, or accepts debugging commands.
 */
final class WirelessDebugAudio implements AutoCloseable {
    private static final String LOOPBACK = "127.0.0.1";
    private static final byte SERVER = 1;
    private static final byte HELPER = 2;
    private static final int START_CALL = 1;
    private static final int NONCE_BYTES = 32;
    private static final SecureRandom RANDOM = new SecureRandom();

    private final byte[] key = new byte[32];
    private final ServerSocket listener;
    private final String command;
    private Socket standby;
    private Socket active;
    private boolean closed;

    WirelessDebugAudio(Context context) throws IOException {
        RANDOM.nextBytes(key);
        listener = new ServerSocket();
        try {
            listener.bind(new InetSocketAddress(InetAddress.getByName(LOOPBACK), 0), 2);
        } catch (IOException error) {
            listener.close();
            throw error;
        }
        String start = helperCommand(context.getApplicationInfo().sourceDir,
                " --wireless " + listener.getLocalPort() + " " + hex(key));
        command = "adb shell " + quote(start);
        var worker = new Thread(this::acceptHelpers, "bridge-wireless-audio");
        worker.setDaemon(true);
        worker.start();
    }

    String command() {
        return command;
    }

    synchronized boolean ready() {
        return !closed && standby != null;
    }

    synchronized Socket startCall() throws IOException {
        if (closed || standby == null) throw new IOException("Wireless debugging audio helper is not connected");
        var socket = standby;
        standby = null;
        try {
            socket.getOutputStream().write(START_CALL);
            close(active);
            active = socket;
            return socket;
        } catch (IOException error) {
            close(socket);
            throw error;
        }
    }

    private void acceptHelpers() {
        while (!listener.isClosed()) {
            Socket candidate = null;
            try {
                candidate = listener.accept();
                candidate.setSoTimeout(2_000);
                candidate.setTcpNoDelay(true);
                authenticateServer(candidate, key);
                candidate.setSoTimeout(0);
                synchronized (this) {
                    if (!closed) {
                        close(standby);
                        standby = candidate;
                        candidate = null;
                    }
                }
            } catch (IOException | GeneralSecurityException ignored) {
                // The listener is local and requires the session key shown by Bridge.
            } finally {
                close(candidate);
            }
        }
    }

    @Override public synchronized void close() {
        closed = true;
        close(standby);
        standby = null;
        close(active);
        active = null;
        close(listener);
    }

    static String helperCommand(String apk, String args) {
        return "exec /system/bin/app_process " + quote("-Djava.class.path=" + apk)
                + " /system/bin --nice-name=bridge_call_audio " + RootAudioMain.class.getName() + args;
    }

    private static String quote(String text) {
        return "'" + text.replace("'", "'\\''") + "'";
    }

    static Socket connect(int port, byte[] key) throws IOException, GeneralSecurityException {
        if (port < 1024 || port > 65535 || key.length != 32) throw new IOException("Invalid Bridge setup");
        Socket socket = new Socket();
        try {
            socket.connect(new InetSocketAddress(InetAddress.getByName(LOOPBACK), port), 2_000);
            socket.setSoTimeout(2_000);
            socket.setTcpNoDelay(true);
            InputStream input = socket.getInputStream();
            OutputStream output = socket.getOutputStream();
            var helperNonce = new byte[NONCE_BYTES];
            RANDOM.nextBytes(helperNonce);
            output.write(helperNonce);
            var serverNonce = read(input);
            var serverProof = read(input);
            verify(serverProof, proof(key, SERVER, helperNonce, serverNonce));
            output.write(proof(key, HELPER, helperNonce, serverNonce));
            socket.setSoTimeout(0);
            return socket;
        } catch (IOException | GeneralSecurityException error) {
            close(socket);
            throw error;
        }
    }

    static boolean waitForCall(Socket socket) throws IOException {
        return socket.getInputStream().read() == START_CALL;
    }

    private static void authenticateServer(Socket socket, byte[] key) throws IOException, GeneralSecurityException {
        InputStream input = socket.getInputStream();
        OutputStream output = socket.getOutputStream();
        var helperNonce = read(input);
        var serverNonce = new byte[NONCE_BYTES];
        RANDOM.nextBytes(serverNonce);
        output.write(serverNonce);
        output.write(proof(key, SERVER, helperNonce, serverNonce));
        verify(read(input), proof(key, HELPER, helperNonce, serverNonce));
    }

    private static byte[] read(InputStream input) throws IOException {
        var bytes = input.readNBytes(NONCE_BYTES);
        if (bytes.length != NONCE_BYTES) throw new IOException("Incomplete Bridge setup");
        return bytes;
    }

    private static byte[] proof(byte[] key, byte role, byte[] helperNonce, byte[] serverNonce)
            throws GeneralSecurityException {
        var hmac = Mac.getInstance("HmacSHA256");
        hmac.init(new SecretKeySpec(key, "HmacSHA256"));
        hmac.update(role);
        hmac.update(helperNonce);
        return hmac.doFinal(serverNonce);
    }

    private static void verify(byte[] observed, byte[] expected) throws GeneralSecurityException {
        if (!MessageDigest.isEqual(observed, expected)) throw new GeneralSecurityException("Invalid Bridge setup key");
    }

    static byte[] parseKey(String text) {
        if (text.length() != 64) throw new IllegalArgumentException("Invalid Bridge setup key");
        byte[] bytes = new byte[32];
        for (int i = 0; i < bytes.length; i++) {
            int high = Character.digit(text.charAt(i * 2), 16);
            int low = Character.digit(text.charAt(i * 2 + 1), 16);
            if (high < 0 || low < 0) throw new IllegalArgumentException("Invalid Bridge setup key");
            bytes[i] = (byte) (high << 4 | low);
        }
        return bytes;
    }

    private static String hex(byte[] bytes) {
        var result = new StringBuilder(bytes.length * 2);
        for (byte value : bytes) {
            result.append(Character.forDigit((value >>> 4) & 15, 16));
            result.append(Character.forDigit(value & 15, 16));
        }
        return result.toString();
    }

    private static void close(AutoCloseable connection) {
        if (connection != null) {
            try {
                connection.close();
            } catch (Exception ignored) {
            }
        }
    }
}
