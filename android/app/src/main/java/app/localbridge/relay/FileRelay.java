package app.localbridge.relay;

import android.content.ContentValues;
import android.content.Context;
import android.net.Uri;
import android.os.Handler;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.SecureRandom;
import java.util.Base64;
import java.util.UUID;
import javax.crypto.Cipher;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.SecretKeySpec;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

final class FileRelay {
    static final long LIMIT = 50L * 1024 * 1024;
    private static final int FILE_NOTIFICATION = 203;
    private static final int CHUNK = 64 * 1024;
    private static final SecureRandom RANDOM = new SecureRandom();
    interface Sender { void send(String kind, JSONObject packet); }

    private final Context context;
    private final Handler main;
    private final Sender sender;
    private Transfer current;
    private volatile String status = "No file transfer";
    private volatile String incoming;

    private static final class Transfer {
        final String id;
        final String name;
        final long size;
        final Uri source;
        volatile ServerSocket server;
        volatile Socket socket;
        volatile boolean cancelled;
        boolean started;

        Transfer(String id, String name, long size, Uri source) {
            this.id = id;
            this.name = name;
            this.size = size;
            this.source = source;
        }
    }

    FileRelay(Context context, Handler main, Sender sender) {
        this.context = context;
        this.main = main;
        this.sender = sender;
    }

    String status() { return status; }
    String incoming() { return incoming; }

    static boolean enabled(Context context) {
        return RelayState.preferences(context).getBoolean("files", false);
    }

    private static String safeName(String name) {
        String safe = name.replaceAll("[\\p{Cntrl}/\\\\:]", "_").strip();
        if (safe.equals(".") || safe.equals("..") || safe.isEmpty()) return "Bridge file";
        return safe.substring(0, Math.min(safe.length(), 96));
    }

    private JSONObject info(Transfer transfer) throws JSONException {
        return new JSONObject().put("fileId", transfer.id).put("fileName", transfer.name).put("fileSize", transfer.size);
    }

    void offerAndroid(Uri uri) {
        if (current != null || uri == null || !"content".equals(uri.getScheme())) return;
        try (var row = context.getContentResolver().query(uri,
                new String[] {OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE}, null, null, null)) {
            if (row == null || !row.moveToFirst() || row.isNull(1)) throw new IOException("Unknown size");
            long size = row.getLong(1);
            if (size < 0 || size > LIMIT) throw new IOException("Size outside limit");
            String name = safeName(row.isNull(0) ? "" : row.getString(0));
            current = new Transfer(UUID.randomUUID().toString(), name, size, uri);
            status = "Waiting for iPhone to accept " + name;
            sender.send("file_offer", info(current));
            expire(current);
        } catch (IOException | JSONException | RuntimeException error) {
            cancel("Choose a readable file up to 50 MB.", true);
        }
    }

    void offerFromIPhone(JSONObject message) throws JSONException {
        String id = UUID.fromString(message.getString("fileId")).toString();
        long size = message.getLong("fileSize");
        if (!enabled(context) || size < 0 || size > LIMIT || current != null) {
            sender.send("file_status", new JSONObject().put("fileId", id).put("body", "Android cannot accept this offer."));
            return;
        }
        current = new Transfer(id, safeName(message.getString("fileName")), size, null);
        incoming = current.name;
        status = "Incoming file: " + current.name;
        notifyOffer();
        expire(current);
    }

    private void notifyOffer() {
        var manager = context.getSystemService(android.app.NotificationManager.class);
        if (manager == null) return;
        String channel = "bridge-files";
        manager.createNotificationChannel(new android.app.NotificationChannel(channel, "Bridge files",
                android.app.NotificationManager.IMPORTANCE_DEFAULT));
        var intent = new android.content.Intent(context, MainActivity.class);
        var open = android.app.PendingIntent.getActivity(context, 0, intent, android.app.PendingIntent.FLAG_IMMUTABLE);
        try {
            manager.notify(FILE_NOTIFICATION, new android.app.Notification.Builder(context, channel)
                    .setSmallIcon(android.R.drawable.stat_sys_download)
                    .setContentTitle("Incoming file from iPhone")
                    .setContentText("Open Bridge to review the transfer.").setContentIntent(open).setAutoCancel(true).build());
        } catch (SecurityException ignored) {
            // The offer is also visible in Bridge.
        }
    }

    private void clearOfferAlert() {
        var manager = context.getSystemService(android.app.NotificationManager.class);
        if (manager != null) manager.cancel(FILE_NOTIFICATION);
    }

    private void expire(Transfer offer) {
        main.postDelayed(() -> {
            if (current == offer && !offer.started) cancel("File offer expired.", true);
        }, 120_000);
    }

    void acceptOnAndroid() {
        if (current != null && current.source == null) open(current);
    }

    void acceptFromIPhone(String id) {
        if (current != null && current.source != null && current.id.equalsIgnoreCase(id)) open(current);
    }

    void stopForCall(String status, boolean notify) {
        if (current != null) cancel(status, notify);
    }

    void cancelFromIPhone(String id) {
        if (current != null && current.id.equalsIgnoreCase(id)) cancel("iPhone cancelled the transfer.", false);
    }

    void cancel(String reason, boolean notify) {
        var transfer = current;
        current = null;
        incoming = null;
        clearOfferAlert();
        status = reason;
        if (transfer == null) return;
        transfer.cancelled = true;
        close(transfer.server);
        close(transfer.socket);
        if (notify) status(transfer, reason, false);
    }

    private void status(Transfer transfer, String message, boolean complete) {
        try {
            sender.send("file_status", new JSONObject().put("fileId", transfer.id).put("body", message).put("success", complete));
        } catch (JSONException ignored) {
            // Values are constructed locally.
        }
    }

    private void open(Transfer transfer) {
        if (transfer.started || transfer.cancelled) return;
        try {
            var hosts = new JSONArray();
            for (String address : RootCallAudio.localAddresses(context)) {
                if (InetAddress.getByName(address).isSiteLocalAddress() && hosts.length() < 8) hosts.put(address);
            }
            if (hosts.length() == 0) throw new IOException("No LAN");
            transfer.server = new ServerSocket();
            transfer.server.bind(new InetSocketAddress("0.0.0.0", 0), 4);
            transfer.server.setSoTimeout(3500);
            byte[] key = new byte[32];
            RANDOM.nextBytes(key);
            transfer.started = true;
            status = "Transferring " + transfer.name;
            incoming = null;
            clearOfferAlert();
            sender.send("file_open", info(transfer).put("hosts", hosts).put("port", transfer.server.getLocalPort())
                    .put("fileKey", Base64.getEncoder().encodeToString(key)));
            new Thread(() -> run(transfer, key), "bridge-file").start();
        } catch (Exception error) {
            cancel("Connect both phones to the same Wi-Fi or hotspot for file transfer.", true);
        }
    }

    private void run(Transfer transfer, byte[] key) {
        boolean success = false;
        long deadline = android.os.SystemClock.elapsedRealtime() + 30_000;
        try {
            while (!transfer.cancelled && android.os.SystemClock.elapsedRealtime() < deadline) {
                boolean authorized = false;
                try (Socket socket = transfer.server.accept()) {
                    transfer.socket = socket;
                    if (transfer.cancelled || !socket.getInetAddress().isSiteLocalAddress()) continue;
                    socket.setSoTimeout(3000);
                    var input = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
                    var output = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream()));
                    if (read(input, key, "client", 0, 1)[0] != 1) continue;
                    authorized = true;
                    socket.setSoTimeout(15_000);
                    write(output, key, "server", 0, new byte[] {1}, 1);
                    if (transfer.source == null) receive(transfer, input, output, key);
                    else send(transfer, input, output, key);
                    success = true;
                    break;
                } catch (IOException | GeneralSecurityException error) {
                    if (authorized) break;
                }
            }
        } catch (RuntimeException ignored) {
            // A document or network provider stopped responding.
        } finally {
            close(transfer.server);
            close(transfer.socket);
            boolean complete = success;
            main.post(() -> {
                if (current != transfer) return;
                current = null;
                status = complete ? (transfer.source == null ? "Saved to Downloads: " : "Sent: ") + transfer.name
                        : "File transfer failed. Check Wi-Fi on both phones and try again.";
                status(transfer, status, complete);
            });
        }
    }

    private void send(Transfer transfer, DataInputStream input, DataOutputStream output, byte[] key)
            throws IOException, GeneralSecurityException {
        try (var file = context.getContentResolver().openInputStream(transfer.source)) {
            if (file == null) throw new IOException("No document");
            try (var stream = new DataInputStream(new BufferedInputStream(file))) {
                var bytes = new byte[CHUNK];
                int sequence = 1;
                for (long remaining = transfer.size; remaining > 0; ) {
                    int count = (int) Math.min(CHUNK, remaining);
                    stream.readFully(bytes, 0, count);
                    write(output, key, "server", sequence++, bytes, count);
                    remaining -= count;
                }
                if (stream.read() != -1) throw new IOException("Document changed");
                write(output, key, "server", sequence, new byte[0], 0);
                if (read(input, key, "client", 1, 1)[0] != 1) {
                    throw new IOException("Incomplete transfer");
                }
            }
        }
    }

    private void receive(Transfer transfer, DataInputStream input, DataOutputStream output, byte[] key)
            throws IOException, GeneralSecurityException {
        var resolver = context.getContentResolver();
        var fields = new ContentValues();
        fields.put(MediaStore.MediaColumns.DISPLAY_NAME, transfer.name);
        fields.put(MediaStore.MediaColumns.MIME_TYPE, "application/octet-stream");
        fields.put(MediaStore.MediaColumns.IS_PENDING, 1);
        Uri uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, fields);
        if (uri == null) throw new IOException("No storage");
        boolean published = false;
        try {
            try (var file = resolver.openOutputStream(uri)) {
                if (file == null) throw new IOException("No output");
                int sequence = 1;
                for (long remaining = transfer.size; remaining > 0; ) {
                    int count = (int) Math.min(CHUNK, remaining);
                    file.write(read(input, key, "client", sequence++, count));
                    remaining -= count;
                }
            }
            // A final empty record proves the sender finished the selected file, including empty files.
            read(input, key, "client", 1 + (int) ((transfer.size + CHUNK - 1) / CHUNK), 0);
            if (transfer.cancelled) throw new IOException("Cancelled");
            fields.clear();
            fields.put(MediaStore.MediaColumns.IS_PENDING, 0);
            if (resolver.update(uri, fields, null, null) != 1) throw new IOException("Could not publish");
            published = true;
            write(output, key, "server", 1, new byte[] {1}, 1);
        } finally {
            if (!published) resolver.delete(uri, null, null);
        }
    }

    private static Cipher cipher(int mode, byte[] key, byte[] nonce, String direction, int sequence)
            throws GeneralSecurityException {
        var cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(mode, new SecretKeySpec(key, "AES"), new GCMParameterSpec(128, nonce));
        cipher.updateAAD(("bridge-file/1/" + direction + "/" + sequence).getBytes(StandardCharsets.UTF_8));
        return cipher;
    }

    private static byte[] read(DataInputStream input, byte[] key, String direction, int sequence, int size)
            throws IOException, GeneralSecurityException {
        var nonce = new byte[12];
        input.readFully(nonce);
        var body = new byte[size + 16];
        input.readFully(body);
        return cipher(Cipher.DECRYPT_MODE, key, nonce, direction, sequence).doFinal(body);
    }

    private static void write(DataOutputStream output, byte[] key, String direction, int sequence, byte[] bytes, int count)
            throws IOException, GeneralSecurityException {
        var nonce = new byte[12];
        RANDOM.nextBytes(nonce);
        byte[] body = cipher(Cipher.ENCRYPT_MODE, key, nonce, direction, sequence).doFinal(bytes, 0, count);
        output.write(nonce);
        output.write(body);
        output.flush();
    }

    private static void close(AutoCloseable resource) {
        if (resource != null) try { resource.close(); } catch (Exception ignored) { }
    }
}
