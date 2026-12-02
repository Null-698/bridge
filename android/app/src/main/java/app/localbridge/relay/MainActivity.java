package app.localbridge.relay;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.os.Bundle;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import java.util.ArrayList;

public final class MainActivity extends Activity {
    private static final int ACCESS = 1;
    private static final int FILE = 2;
    private static final int HOTSPOT = 3;
    private static final int PHONE_ROLE = 4;
    private TextView fileStatus;
    private TextView hotspotStatus;
    private Button acceptFile;
    private Switch files;
    private final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
    private final Runnable updateFileStatus = new Runnable() {
        @Override public void run() {
            fileStatus.setText(RelayService.fileStatus());
            hotspotStatus.setText(RelayService.hotspotStatus());
            acceptFile.setEnabled(RelayService.incomingFile() != null);
            wirelessAudioStatus.setText(RelayService.wirelessAudioReady() ? "Wireless debugging audio helper connected"
                    : wirelessAudio.isChecked() ? "Wireless debugging audio helper not connected" : "Wireless debugging audio off");
            handler.postDelayed(this, 700);
        }
    };
    private TextView status;
    private TextView code;
    private Switch calls;
    private Switch sms;
    private Switch contacts;
    private Switch answer;
    private Switch sendSms;
    private Switch dial;
    private Switch deviceStatus;
    private Switch remoteRing;
    private Switch ussd;
    private Switch rootAudio;
    private Switch wirelessAudio;
    private TextView wirelessAudioStatus;
    private Switch callHistory;
    private Switch callerID;
    private Switch smsHistory;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        var page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(dp(24), dp(24), dp(24), dp(32));
        var scroll = new ScrollView(this);
        scroll.setOnApplyWindowInsetsListener((view, insets) -> {
            var bars = insets.getInsets(android.view.WindowInsets.Type.systemBars());
            view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return insets;
        });
        scroll.addView(page);
        setContentView(scroll);

        TextView title = text("Bridge", 38);
        title.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        page.addView(title);
        status = text("", 17);
        page.addView(status);
        page.addView(text(getString(R.string.pair_title), 22));
        page.addView(text("Enter this key in Bridge on your iPhone, then choose Bridge in Apple’s accessory picker. Keep this key private.", 16));
        code = text(RelayState.pairingCode(this), 16);
        code.setTypeface(Typeface.MONOSPACE);
        code.setTextIsSelectable(true);
        if (android.os.Build.VERSION.SDK_INT >= 33) getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        page.addView(code);
        button(page, getString(R.string.show_qr), this::showPairingQR);

        page.addView(text("Allow your paired iPhone to receive", 21));
        calls = toggle(page, getString(R.string.call_alerts), "calls", true);
        sms = toggle(page, getString(R.string.incoming_sms), "sms", false);
        contacts = toggle(page, "Contacts when requested", "contacts", false);
        callerID = toggle(page, "Caller ID for Android calls", "callerID", false);
        callHistory = toggle(page, "Call history when requested", "callHistory", false);
        smsHistory = toggle(page, "SMS history when requested", "smsHistory", false);
        deviceStatus = toggle(page, "Battery, carrier and signal", "deviceStatus", false);
        page.addView(text("Allow actions from your paired iPhone", 21));
        remoteRing = toggle(page, "Find this Android phone by ringing it", "remoteRing", false);
        ussd = toggle(page, "Send carrier USSD requests", "ussd", false);
        answer = toggle(page, "Answer and end calls on Android", "answer", false);
        dial = toggle(page, "Place voice calls from this Android phone", "dial", false);
        button(page, "Enable hold and call waiting", this::requestPhoneRole);
        rootAudio = toggle(page, "Route active call audio to iPhone using root", "rootAudio", false);
        rootAudio.setOnCheckedChangeListener((view, checked) -> {
            if (!checked) return;
            new AlertDialog.Builder(this)
                    .setTitle("Enable root call audio?")
                    .setMessage("When you choose iPhone audio during a call, Bridge uses your existing Android root manager to access both sides of the call. Audio is sent to the paired iPhone over Bluetooth, or Wi-Fi when you select it.")
                    .setNegativeButton(getString(R.string.cancel), (dialog, which) -> rootAudio.setChecked(false))
                    .setOnCancelListener(dialog -> rootAudio.setChecked(false))
                    .setPositiveButton("Enable", null)
                    .show();
        });
        wirelessAudio = toggle(page, "Route active call audio using Wireless debugging", "wirelessAudio", false);
        wirelessAudioStatus = text("", 15);
        page.addView(wirelessAudioStatus);
        button(page, "Show Wireless debugging setup", this::showWirelessAudioSetup);
        files = toggle(page, "Transfer files over Wi-Fi", "files", false);
        sendSms = toggle(page, "Send SMS using this Android phone’s SIM", "sendSms", false);
        button(page, getString(R.string.start_relay), () -> {
            updateSettings();
            ArrayList<String> permissions = new ArrayList<>();
            require(permissions, Manifest.permission.BLUETOOTH_ADVERTISE);
            require(permissions, Manifest.permission.BLUETOOTH_CONNECT);
            require(permissions, Manifest.permission.POST_NOTIFICATIONS);
            if (calls.isChecked() || answer.isChecked() || rootAudio.isChecked() || wirelessAudio.isChecked() || dial.isChecked() || callerID.isChecked()
                    || files.isChecked() || sendSms.isChecked() || deviceStatus.isChecked() || ussd.isChecked()) {
                require(permissions, Manifest.permission.READ_PHONE_STATE);
            }
            if (answer.isChecked()) require(permissions, Manifest.permission.ANSWER_PHONE_CALLS);
            if (dial.isChecked() || ussd.isChecked()) require(permissions, Manifest.permission.CALL_PHONE);
            if (sendSms.isChecked()) require(permissions, Manifest.permission.SEND_SMS);
            if (sms.isChecked()) require(permissions, Manifest.permission.RECEIVE_SMS);
            if (contacts.isChecked()) require(permissions, Manifest.permission.READ_CONTACTS);
            if (callHistory.isChecked() || callerID.isChecked()) require(permissions, Manifest.permission.READ_CALL_LOG);
            if (smsHistory.isChecked()) require(permissions, Manifest.permission.READ_SMS);
            if (permissions.isEmpty()) startRelay();
            else requestPermissions(permissions.toArray(new String[0]), ACCESS);
        });
        button(page, getString(R.string.stop_relay), () -> {
            stopRelay();
            status.setText("Relay stopped");
        });
        page.addView(text(getString(R.string.files), 22));
        fileStatus = text("", 16);
        page.addView(fileStatus);
        button(page, getString(R.string.file_iphone), () -> {
            if (!RelayService.isRunning() || !FileRelay.enabled(this)) {
                new AlertDialog.Builder(this).setMessage("Enable file transfers and start the relay first.").setPositiveButton(getString(R.string.ok), null).show();
                return;
            }
            startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
                    .addCategory(Intent.CATEGORY_OPENABLE), FILE);
        });
        acceptFile = button(page, getString(R.string.accept), () -> RelayService.acceptFile(true));
        button(page, getString(R.string.file_cancel), () -> RelayService.acceptFile(false));
        page.addView(text(getString(R.string.hotspot), 22));
        hotspotStatus = text("", 16);
        page.addView(hotspotStatus);
        button(page, getString(R.string.hotspot_start), () -> {
            if (checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) == PackageManager.PERMISSION_GRANTED) {
                RelayService.setHotspot(true);
            } else {
                requestPermissions(new String[] {Manifest.permission.NEARBY_WIFI_DEVICES}, HOTSPOT);
            }
        });
        button(page, getString(R.string.hotspot_stop), () -> RelayService.setHotspot(false));
        button(page, getString(R.string.reset_pairing), () -> new AlertDialog.Builder(this)
                .setMessage("This disconnects the paired iPhone and clears pending alerts and messages.")
                .setNegativeButton(getString(R.string.cancel), null)
                .setPositiveButton("Reset", (dialog, which) -> {
                    stopRelay();
                    RelayState.forgetPhone(this);
                    code.setText(RelayState.pairingCode(this));
                    status.setText("Pairing key reset. Start the relay to pair again.");
                }).show());
    }

    private void showWirelessAudioSetup() {
        String command = RelayService.wirelessAudioCommand();
        if (command == null) {
            new AlertDialog.Builder(this).setTitle("Wireless debugging setup")
                    .setMessage("Enable Wireless debugging audio above and start or update the relay first.")
                    .setPositiveButton(getString(R.string.ok), null).show();
            return;
        }
        var instructions = text("Enable Wireless debugging in Android Developer options. Pair and connect with a trusted ADB client, then run this command in that client and leave it running. Use the command shown each time Bridge’s relay is restarted.\n\n" + command, 14);
        instructions.setPadding(dp(20), dp(8), dp(20), dp(8));
        var scroll = new ScrollView(this);
        scroll.addView(instructions);
        var setup = new AlertDialog.Builder(this).setTitle("Wireless debugging setup").setView(scroll)
                .setNegativeButton(getString(R.string.done), null)
                .setPositiveButton("Copy command", (dialog, which) -> {
                    var clipboard = getSystemService(android.content.ClipboardManager.class);
                    if (clipboard == null) return;
                    var clip = android.content.ClipData.newPlainText("Bridge audio helper", command);
                    var extras = new android.os.PersistableBundle();
                    extras.putBoolean(android.content.ClipDescription.EXTRA_IS_SENSITIVE, true);
                    clip.getDescription().setExtras(extras);
                    clipboard.setPrimaryClip(clip);
                }).create();
        if (setup.getWindow() != null) setup.getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        setup.show();
    }

    private void requestPhoneRole() {
        var roles = getSystemService(android.app.role.RoleManager.class);
        String role = android.app.role.RoleManager.ROLE_DIALER;
        if (roles == null || !roles.isRoleAvailable(role)) {
            status.setText("Android doesn't offer the default Phone app role.");
            return;
        }
        if (roles.isRoleHeld(role)) {
            status.setText("Bridge is the default Phone app. Enable Answer and end calls, then update the relay.");
            return;
        }
        new AlertDialog.Builder(this).setTitle("Use Bridge as Android’s Phone app?")
                .setMessage("This lets Bridge manage hold, waiting calls and keypad tones. Bridge also handles the Android call screen and ringtone. You can change the default Phone app in Android Settings.")
                .setNegativeButton(getString(R.string.cancel), null)
                .setPositiveButton("Choose Phone app", (dialog, which) -> startActivityForResult(roles.createRequestRoleIntent(role), PHONE_ROLE))
                .show();
    }

    private void showPairingQR() {
        try {
            var writer = new com.google.zxing.qrcode.QRCodeWriter();
            int side = 320;
            var matrix = writer.encode("bridge-pair:" + RelayState.pairingCode(this),
                    com.google.zxing.BarcodeFormat.QR_CODE, side, side);
            int[] pixels = new int[side * side];
            for (int row = 0; row < side; row++) {
                for (int column = 0; column < side; column++) {
                    pixels[row * side + column] = matrix.get(column, row) ? 0xff000000 : 0xffffffff;
                }
            }
            var image = new android.widget.ImageView(this);
            image.setContentDescription("Bridge pairing QR code");
            image.setImageBitmap(android.graphics.Bitmap.createBitmap(pixels, side, side, android.graphics.Bitmap.Config.ARGB_8888));
            image.setAdjustViewBounds(true);
            var dialog = new AlertDialog.Builder(this).setTitle("Scan from Bridge on iPhone")
                    .setView(image).setPositiveButton(getString(R.string.done), null).create();
            if (dialog.getWindow() != null) dialog.getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
            dialog.show();
        } catch (com.google.zxing.WriterException error) {
            status.setText("Couldn’t show the pairing QR code. Enter the pairing key on your iPhone.");
        }
    }

    @Override protected void onResume() {
        super.onResume();
        handler.post(updateFileStatus);
        var settings = RelayState.preferences(this);
        status.setText(RelayService.isRunning() ? "Relay running" : settings.getString("error", "Relay stopped"));
    }

    @Override protected void onPause() {
        handler.removeCallbacks(updateFileStatus);
        super.onPause();
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == FILE && result == RESULT_OK && data != null) RelayService.offerFile(data.getData());
        if (request == PHONE_ROLE && result == RESULT_OK) {
            answer.setChecked(true);
            status.setText("Bridge is the default Phone app. Tap Start or update relay to enable remote controls.");
        }
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == ACCESS) startRelay();
        if (request == HOTSPOT && checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) == PackageManager.PERMISSION_GRANTED) {
            RelayService.setHotspot(true);
        }
    }

    private void updateSettings() {
        RelayState.preferences(this).edit().putBoolean("calls", calls.isChecked())
                .putBoolean("sms", sms.isChecked()).putBoolean("contacts", contacts.isChecked())
                .putBoolean("answer", answer.isChecked()).putBoolean("sendSms", sendSms.isChecked())
                .putBoolean("rootAudio", rootAudio.isChecked()).putBoolean("wirelessAudio", wirelessAudio.isChecked())
                .putBoolean("dial", dial.isChecked())
                .putBoolean("files", files.isChecked()).putBoolean("deviceStatus", deviceStatus.isChecked()).putBoolean("remoteRing", remoteRing.isChecked())
                .putBoolean("ussd", ussd.isChecked()).putBoolean("callerID", callerID.isChecked()).putBoolean("callHistory", callHistory.isChecked()).putBoolean("smsHistory", smsHistory.isChecked()).commit();
    }

    private void startRelay() {
        if (checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) != PackageManager.PERMISSION_GRANTED
                || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            status.setText("Nearby devices permission is required.");
            return;
        }
        RelayState.preferences(this).edit().putBoolean("running", true).remove("error").commit();
        var service = new Intent(this, RelayService.class);
        stopService(service);
        startForegroundService(service);
        status.setText("Starting the relay…");
        status.postDelayed(() -> status.setText(RelayService.isRunning() ? "Relay running"
                : RelayState.preferences(this).getString("error", "Relay stopped")), 800);
    }

    private void stopRelay() {
        RelayState.preferences(this).edit().putBoolean("running", false).remove("error").commit();
        stopService(new Intent(this, RelayService.class));
    }

    private void require(ArrayList<String> permissions, String permission) {
        if (checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) permissions.add(permission);
    }

    private Switch toggle(LinearLayout layout, String label, String name, boolean defaultValue) {
        var toggle = new Switch(this);
        toggle.setText(label);
        toggle.setTextSize(16);
        toggle.setMinHeight(dp(48));
        toggle.setChecked(RelayState.preferences(this).getBoolean(name, defaultValue));
        layout.addView(toggle);
        return toggle;
    }

    private Button button(LinearLayout layout, String label, Runnable action) {
        var button = new Button(this);
        button.setText(label);
        button.setAllCaps(false);
        button.setOnClickListener(view -> action.run());
        layout.addView(button, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(52)));
        return button;
    }

    private TextView text(String label, int size) {
        var view = new TextView(this);
        view.setText(label);
        view.setTextSize(size);
        view.setTextColor(Color.rgb(21, 46, 38));
        view.setPadding(0, dp(8), 0, dp(8));
        return view;
    }

    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }
}
