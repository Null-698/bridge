package app.localbridge.relay;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ImageView;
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
    private static final int SETUP_ACCESS = 5;
    private static final int SETUP_BLUETOOTH = 6;
    private static final int FEATURE_ACCESS = 7;
    private boolean rootRequestRunning;
    private boolean changingRootSwitch;
    private TextView rootStatus;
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
            updateDashboard();
            handler.postDelayed(this, 700);
        }
    };
    private TextView status;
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

    private enum Page { HOME, FILES, SETTINGS }

    private BridgeUi ui;
    private BridgeSetup setup;
    private FrameLayout appContent;
    private final ArrayList<LinearLayout> pages = new ArrayList<>();
    private final ArrayList<View> tabs = new ArrayList<>();
    private Page page = Page.HOME;
    private TextView connection;
    private TextView connectionDetail;
    private TextView relayStatus;
    private TextView deviceTitle;
    private View connectionDot;
    private LinearLayout intro;
    private TextView audioTile;
    private TextView callsTile;
    private TextView smsTile;
    private TextView filesTile;
    private Button startOnHome;
    private View callsSection;
    private View audioSection;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        ui = new BridgeUi(this);
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        getWindow().setDecorFitsSystemWindows(false);

        var screen = new FrameLayout(this);
        screen.setBackgroundColor(ui.background);
        screen.addView(ui.glow(), new FrameLayout.LayoutParams(-1, -1));
        var content = new FrameLayout(this);
        screen.addView(content, new FrameLayout.LayoutParams(-1, -1));
        appContent = new FrameLayout(this);
        content.addView(appContent, new FrameLayout.LayoutParams(-1, -1));
        var footer = navigation();
        var footerLayout = new FrameLayout.LayoutParams(-1, ui.dp(62), Gravity.BOTTOM);
        appContent.addView(footer, footerLayout);

        addPage(appContent, home());
        addPage(appContent, fileTools());
        addPage(appContent, settings());
        setup = new BridgeSetup(this, ui, content);
        for (Switch setting : new Switch[]{calls, sms, contacts, callerID, callHistory, smsHistory, deviceStatus,
                answer, dial, sendSms, remoteRing, ussd, files, wirelessAudio}) {
            setting.setOnCheckedChangeListener((view, checked) -> applyFeatureSetting(checked));
        }
        footer.bringToFront();
        screen.setOnApplyWindowInsetsListener((view, insets) -> {
            var bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            content.setPadding(bars.left, bars.top, bars.right, bars.bottom);
            return insets;
        });
        setContentView(screen);
        viewPage(state != null ? Page.valueOf(state.getString("page", Page.HOME.name())) : Page.HOME);
        var preferences = RelayState.preferences(this);
        boolean setupInterrupted = preferences.contains("bridgeSetupStep");
        boolean firstRun = !preferences.getBoolean("bridgeSetupGuideSeen", false)
                && (setupInterrupted || !preferences.getBoolean("uiSetupComplete", false));
        if (firstRun || state != null && state.getBoolean("setupOpen")) setup.begin();
        getOnBackInvokedDispatcher().registerOnBackInvokedCallback(0, this::handleBack);
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        state.putString("page", page.name());
        state.putBoolean("setupOpen", setup.isShowing());
    }

    @SuppressWarnings("deprecation")
    @Override public void onBackPressed() { handleBack(); }

    private void handleBack() {
        if (setup.isShowing()) setup.back();
        else if (page == Page.HOME) finish();
        else viewPage(Page.HOME);
    }

    void coverForSetup() { appContent.setVisibility(View.GONE); }

    void restoreAfterSetup() { appContent.setVisibility(View.VISIBLE); }

    private void addPage(FrameLayout body, LinearLayout contents) {
        var scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.setClipToPadding(false);
        scroll.setOverScrollMode(View.OVER_SCROLL_IF_CONTENT_SCROLLS);
        contents.setPadding(ui.dp(18), ui.dp(16), ui.dp(18), ui.dp(96));
        scroll.addView(contents, new FrameLayout.LayoutParams(-1, -2));
        body.addView(scroll, new FrameLayout.LayoutParams(-1, -1));
        pages.add(contents);
    }

    private void viewPage(Page destination) {
        page = destination;
        for (int i = 0; i < pages.size(); i++) {
            boolean selected = i == destination.ordinal();
            ((View) pages.get(i).getParent()).setVisibility(selected ? View.VISIBLE : View.GONE);
            var tab = (LinearLayout) tabs.get(i);
            tab.setSelected(selected);
            tab.setBackground(selected ? ui.shape(ui.brandTint, 22) : null);
            var icon = (ImageView) tab.getChildAt(0);
            var label = (TextView) tab.getChildAt(1);
            int tint = selected ? ui.accent : ui.muted;
            icon.setImageTintList(android.content.res.ColorStateList.valueOf(tint));
            label.setTextColor(tint);
        }
    }

    private LinearLayout navigation() {
        var footer = ui.row();
        footer.setPaddingRelative(ui.dp(18), 0, ui.dp(18), 0);
        footer.setClipChildren(false);
        var bar = ui.row();
        var pill = ui.shape(ui.surface, 30);
        pill.setStroke(ui.dp(1), BridgeUi.alpha(ui.text, 0.06f));
        bar.setBackground(pill);
        bar.setPadding(ui.dp(5), ui.dp(5), ui.dp(5), ui.dp(5));
        bar.setElevation(ui.dp(6));
        footer.addView(bar, new LinearLayout.LayoutParams(0, -1, 1));
        addTab(bar, "Home", R.drawable.bridge_home, Page.HOME);
        addTab(bar, getString(R.string.files), R.drawable.bridge_files, Page.FILES);
        addTab(bar, "Settings", R.drawable.bridge_settings, Page.SETTINGS);
        var qr = ui.iconBubble(R.drawable.bridge_qr, ui.primary, Color.WHITE, 62, 24);
        qr.setBackground(ui.ripple(ui.brandGradient(100), 100, Color.WHITE));
        qr.setFocusable(true);
        qr.setContentDescription(getString(R.string.show_qr));
        qr.setOnClickListener(view -> openPairing());
        var qrLayout = new LinearLayout.LayoutParams(ui.dp(62), ui.dp(62));
        qrLayout.setMarginStart(ui.dp(10));
        footer.addView(qr, qrLayout);
        return footer;
    }

    private void addTab(LinearLayout bar, String caption, int icon, Page destination) {
        var tab = ui.column();
        tab.setGravity(Gravity.CENTER);
        tab.addView(ui.icon(icon, ui.muted), new LinearLayout.LayoutParams(ui.dp(22), ui.dp(22)));
        var label = ui.label(caption, 11, ui.muted, 500);
        label.setMaxLines(1);
        var labelLayout = new LinearLayout.LayoutParams(-2, -2);
        labelLayout.topMargin = ui.dp(2);
        tab.addView(label, labelLayout);
        tab.setContentDescription(caption);
        label.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        tab.setFocusable(true);
        tab.setOnClickListener(view -> viewPage(destination));
        bar.addView(tab, new LinearLayout.LayoutParams(0, -1, 1));
        tabs.add(tab);
    }

    private LinearLayout home() {
        var address = ui.column();
        address.addView(header());
        intro = ui.column();
        intro.setPaddingRelative(ui.dp(4), 0, ui.dp(4), 0);
        intro.addView(ui.title("Set up this phone", 28));
        ui.add(intro, ui.body("A few one-time steps. Then you pair your iPhone and leave this phone in your bag."), 6);
        ui.add(address, intro, 20);
        ui.add(address, deviceCard(), 22);

        var call = tile("Calls", R.drawable.bridge_call, ui.green, () -> openSettings(callsSection));
        callsTile = call.detail();
        var messages = tile("SMS", R.drawable.bridge_chat, ui.violet, () -> openSettings(callsSection));
        smsTile = messages.detail();
        tileRow(address, call.view(), messages.view());
        var audio = tile("Call Audio", R.drawable.bridge_bluetooth, ui.primary, () -> openSettings(audioSection));
        audioTile = audio.detail();
        var transfer = tile(getString(R.string.files), R.drawable.bridge_folder, ui.accent, () -> viewPage(Page.FILES));
        filesTile = transfer.detail();
        tileRow(address, audio.view(), transfer.view());

        var setup = ui.card(14);
        setup.addView(linkRow("Permissions", "Choose what to share", R.drawable.bridge_shield, () -> openSettings(callsSection)));
        setup.addView(linkRow(getString(R.string.pair_title), "Show the pairing code", R.drawable.bridge_iphone, this::openPairing));
        setup.addView(linkRow("Call audio", "Root or Wireless debugging", R.drawable.bridge_bluetooth, () -> openSettings(audioSection)));
        ui.add(address, setup, 14);

        status = ui.body("");
        status.setVisibility(View.GONE);
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        ui.add(address, status, 10);
        return address;
    }

    private LinearLayout header() {
        var header = ui.row();
        header.setPaddingRelative(ui.dp(4), 0, ui.dp(4), 0);
        var mark = new ImageView(this);
        mark.setImageResource(R.drawable.bridge_brand);
        mark.setBackground(ui.shape(ui.primary, 12));
        mark.setClipToOutline(true);
        mark.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        header.addView(mark, new LinearLayout.LayoutParams(ui.dp(44), ui.dp(44)));
        var label = ui.column();
        label.addView(ui.title("Bridge", 24));
        ui.add(label, ui.label("This phone’s SIM, on your iPhone", 13.5f, ui.muted, 400), 2);
        var labelLayout = new LinearLayout.LayoutParams(0, -2, 1);
        labelLayout.setMarginStart(ui.dp(14));
        labelLayout.setMarginEnd(ui.dp(8));
        header.addView(label, labelLayout);
        header.addView(ui.iconButton(R.drawable.bridge_help, "Guide", this::showGuide),
                new LinearLayout.LayoutParams(ui.dp(44), ui.dp(44)));
        return header;
    }

    private LinearLayout deviceCard() {
        var device = ui.card(20);
        var line = ui.row();
        line.addView(ui.iconBubble(R.drawable.bridge_iphone, ui.brandTint, ui.accent, 48, 24));
        var text = ui.column();
        deviceTitle = ui.title(getString(R.string.pair_title), 17);
        text.addView(deviceTitle);
        var state = ui.row();
        connectionDot = new View(this);
        var dotLayout = new LinearLayout.LayoutParams(ui.dp(8), ui.dp(8));
        dotLayout.setMarginEnd(ui.dp(5));
        state.addView(connectionDot, dotLayout);
        connection = ui.label("", 13, ui.muted, 500);
        state.addView(connection);
        ui.add(text, state, 4);
        var caption = new LinearLayout.LayoutParams(0, -2, 1);
        caption.setMarginStart(ui.dp(12));
        line.addView(text, caption);
        device.addView(line);
        connectionDetail = ui.body("");
        ui.add(device, connectionDetail, 12);
        startOnHome = action(device, "Start", BridgeUi.Action.PRIMARY, this::primaryAction);
        return device;
    }

    private Tile tile(String title, int icon, int color, Runnable onClick) {
        var panel = ui.row();
        panel.setPaddingRelative(ui.dp(12), ui.dp(12), ui.dp(10), ui.dp(12));
        panel.setMinimumHeight(ui.dp(72));
        panel.setBackground(ui.ripple(ui.tileShape(), 22, ui.text));
        panel.setFocusable(true);
        panel.setOnClickListener(view -> onClick.run());
        panel.addView(ui.iconBubble(icon, color == ui.accent && ui.dark ? ui.primary : color, Color.WHITE, 40, 20));
        var text = ui.column();
        text.addView(ui.label(title, 15, ui.text, 500));
        var detail = ui.label("", 12.5f, ui.muted, 500);
        ui.add(text, detail, 2);
        var caption = new LinearLayout.LayoutParams(0, -2, 1);
        caption.setMarginStart(ui.dp(10));
        panel.addView(text, caption);
        return new Tile(panel, detail);
    }

    private void tileRow(LinearLayout page, View first, View second) {
        var config = getResources().getConfiguration();
        if (config.screenWidthDp < 360 || config.fontScale > 1.25f) {
            ui.add(page, first, 12);
            ui.add(page, second, 12);
            return;
        }
        var row = ui.row();
        row.addView(first, new LinearLayout.LayoutParams(0, -1, 1));
        var secondLayout = new LinearLayout.LayoutParams(0, -1, 1);
        secondLayout.setMarginStart(ui.dp(12));
        row.addView(second, secondLayout);
        ui.add(page, row, 12);
    }

    private LinearLayout linkRow(String title, String subtitle, int icon, Runnable callback) {
        var row = ui.row();
        row.setMinimumHeight(ui.dp(54));
        row.setPaddingRelative(ui.dp(6), ui.dp(6), ui.dp(6), ui.dp(6));
        row.setBackground(ui.ripple(ui.shape(Color.TRANSPARENT, 13), 13, ui.text));
        row.setFocusable(true);
        row.setOnClickListener(view -> callback.run());
        row.addView(ui.iconBubble(icon, ui.surface, ui.accent, 36, 20));
        var text = ui.column();
        text.addView(ui.label(title, 15, ui.text, 500));
        ui.add(text, ui.label(subtitle, 12.5f, ui.muted, 400), 2);
        var layout = new LinearLayout.LayoutParams(0, -2, 1);
        layout.setMarginStart(ui.dp(10));
        row.addView(text, layout);
        row.addView(ui.icon(R.drawable.bridge_chevron, ui.muted), new LinearLayout.LayoutParams(ui.dp(18), ui.dp(18)));
        return row;
    }

    private LinearLayout fileTools() {
        var page = ui.column();
        page.addView(pageHeader(getString(R.string.files)));
        var transfers = section(page, "File transfer");
        fileStatus = ui.body("");
        ui.add(transfers, fileStatus, 8);
        action(transfers, getString(R.string.file_iphone), BridgeUi.Action.PRIMARY, this::pickFile);
        acceptFile = action(transfers, getString(R.string.accept), BridgeUi.Action.SECONDARY, () -> RelayService.acceptFile(true));
        action(transfers, getString(R.string.file_cancel), BridgeUi.Action.QUIET, () -> RelayService.acceptFile(false));
        var hotspot = section(page, getString(R.string.hotspot));
        hotspotStatus = ui.body("");
        ui.add(hotspot, hotspotStatus, 8);
        action(hotspot, getString(R.string.hotspot_start), BridgeUi.Action.PRIMARY, this::startHotspot);
        action(hotspot, getString(R.string.hotspot_stop), BridgeUi.Action.SECONDARY, () -> RelayService.setHotspot(false));
        return page;
    }

    private LinearLayout settings() {
        var page = ui.column();
        page.addView(pageHeader("Settings"));
        var connection = section(page, getString(R.string.pair_title));
        connection.addView(linkRow("Pairing code", "Use the code shown on this phone", R.drawable.bridge_qr, this::openPairing));
        action(connection, getString(R.string.reset_pairing), BridgeUi.Action.QUIET, this::resetPairing);
        var share = section(page, "Permissions");
        callsSection = share;
        calls = toggle(share, getString(R.string.call_alerts), "calls", true);
        sms = toggle(share, getString(R.string.incoming_sms), "sms", false);
        contacts = toggle(share, "Contacts when requested", "contacts", false);
        callerID = toggle(share, "Caller ID for Android calls", "callerID", false);
        callHistory = toggle(share, "Call history when requested", "callHistory", false);
        smsHistory = toggle(share, "SMS history when requested", "smsHistory", false);
        deviceStatus = toggle(share, "Battery, carrier and signal", "deviceStatus", false);
        var actions = section(page, "iPhone controls");
        answer = toggle(actions, "Answer and end calls on Android", "answer", false);
        dial = toggle(actions, "Place voice calls from this Android phone", "dial", false);
        sendSms = toggle(actions, "Send SMS using this Android phone’s SIM", "sendSms", false);
        remoteRing = toggle(actions, "Find this Android phone by ringing it", "remoteRing", false);
        ussd = toggle(actions, "Send carrier USSD requests", "ussd", false);
        files = toggle(actions, "Transfer files over Wi-Fi", "files", false);
        action(actions, "Enable hold and call waiting", BridgeUi.Action.SECONDARY, this::requestPhoneRole);

        var audio = section(page, "Call audio");
        audioSection = audio;
        rootAudio = toggle(audio, "Route active call audio using root", "rootAudio", false);
        rootStatus = ui.body(rootAudio.isChecked() ? "Check root to verify access on this phone." : "Root audio is off.");
        ui.add(audio, rootStatus, 6);
        rootAudio.setOnCheckedChangeListener((view, checked) -> {
            if (changingRootSwitch) return;
            if (!checked) {
                RelayState.preferences(this).edit().putBoolean("rootVerified", false).apply();
                rootStatus.setText("Root audio is off.");
                updateSettings();
                RelayService.settingsChanged();
                return;
            }
            showRootConsent();
        });
        action(audio, "Check root access", BridgeUi.Action.SECONDARY, this::showRootConsent);
        wirelessAudio = toggle(audio, "Route active call audio using Wireless debugging", "wirelessAudio", false);
        wirelessAudioStatus = ui.body("");
        ui.add(audio, wirelessAudioStatus, 6);
        action(audio, "Show Wireless debugging setup", BridgeUi.Action.SECONDARY, this::showWirelessAudioSetup);
        var relay = section(page, "Relay");
        relayStatus = ui.body("");
        relayStatus.setVisibility(View.GONE);
        relayStatus.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        ui.add(relay, relayStatus, 8);
        action(relay, getString(R.string.start_relay), BridgeUi.Action.PRIMARY, this::applyRelaySettings);
        action(relay, getString(R.string.stop_relay), BridgeUi.Action.DESTRUCTIVE, this::haltRelay);
        return page;
    }

    private LinearLayout pageHeader(String title) {
        var header = ui.row();
        header.addView(ui.iconButton(R.drawable.bridge_back, "Back", () -> viewPage(Page.HOME)),
                new LinearLayout.LayoutParams(ui.dp(44), ui.dp(44)));
        var text = ui.title(title, 26);
        var layout = new LinearLayout.LayoutParams(0, -2, 1);
        layout.setMarginStart(ui.dp(14));
        header.addView(text, layout);
        return header;
    }

    private LinearLayout section(LinearLayout page, String title) {
        var card = ui.card(18);
        card.addView(ui.title(title, 17));
        ui.add(page, card, 14);
        return card;
    }

    private void openSettings(View anchor) {
        viewPage(Page.SETTINGS);
        var settings = pages.get(Page.SETTINGS.ordinal());
        var scroll = (ScrollView) settings.getParent();
        scroll.post(() -> scroll.smoothScrollTo(0, anchor.getTop()));
    }

    private void showGuide() { setup.begin(); }

    void openSetupAudioSettings() { openSettings(audioSection); }

    void setSetupShareOption(String option, boolean checked) {
        (option.equals("calls") ? calls : sms).setChecked(checked);
        updateSettings();
    }

    void openSetupSetting(String action, boolean appSpecific) {
        var intent = new Intent(action);
        if (appSpecific) intent.setData(android.net.Uri.fromParts("package", getPackageName(), null));
        try {
            startActivity(intent);
        } catch (android.content.ActivityNotFoundException error) {
            setup.setStatus("This setting is unavailable on this Android phone.");
        }
    }

    void requestSetupPermissions() {
        updateSettings();
        var permissions = relayPermissions();
        if (permissions.isEmpty()) setup.show(BridgeSetup.Step.BATTERY);
        else requestPermissions(permissions.toArray(new String[0]), SETUP_ACCESS);
    }

    void startSetupRelay() {
        if (RelayService.isRunning()) {
            setup.show(BridgeSetup.Step.PAIR);
        } else if (!hasNearbyAccess()) {
            setup.show(BridgeSetup.Step.ACCESS);
            setup.setStatus("Allow Nearby devices to pair your iPhone.");
        } else {
            var manager = getSystemService(android.bluetooth.BluetoothManager.class);
            var adapter = manager == null ? null : manager.getAdapter();
            if (adapter == null) {
                setup.setStatus("Bluetooth is unavailable on this phone.");
            } else if (adapter.isEnabled()) {
                startRelay();
            } else {
                try {
                    startActivityForResult(new Intent(android.bluetooth.BluetoothAdapter.ACTION_REQUEST_ENABLE), SETUP_BLUETOOTH);
                } catch (android.content.ActivityNotFoundException error) {
                    setup.setStatus("Turn on Bluetooth in Android Settings, then try again.");
                }
            }
        }
    }

    private boolean hasNearbyAccess() {
        return checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED;
    }

    private void resetPairing() {
        new AlertDialog.Builder(this)
                .setTitle(getString(R.string.reset_pairing))
                .setMessage("This disconnects the paired iPhone and clears pending alerts and messages.")
                .setNegativeButton(getString(R.string.cancel), null)
                .setPositiveButton("Reset", (dialog, which) -> {
                    stopRelay();
                    RelayState.forgetPhone(this);
                    RelayState.preferences(this).edit().remove("uiSetupComplete").apply();
                    showStatus("Pairing key reset. Start the relay to pair again.");
                }).show();
    }

    private void startHotspot() {
        if (checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) == PackageManager.PERMISSION_GRANTED) {
            RelayService.setHotspot(true);
        } else {
            requestPermissions(new String[] {Manifest.permission.NEARBY_WIFI_DEVICES}, HOTSPOT);
        }
    }

    private void pickFile() {
        if (!RelayService.isRunning() || !FileRelay.enabled(this)) {
            new AlertDialog.Builder(this).setMessage("Enable file transfers and start the relay first.")
                    .setPositiveButton(getString(R.string.ok), null).show();
            return;
        }
        startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
                .addCategory(Intent.CATEGORY_OPENABLE), FILE);
    }

    private void primaryAction() {
        if (RelayService.hasAuthenticatedPeer()) {
            openSettings(callsSection);
        } else if (RelayService.isRunning()) {
            openPairing();
        } else {
            applyRelaySettings();
        }
    }

    private void openPairing() {
        showPairingQR();
    }

    private void showRootConsent() { showRootConsent(false); }

    void requestSetupRoot() { showRootConsent(false); }

    void checkSetupAudio() {
        if (RelayService.wirelessAudioReady()) {
            setup.setStatus("Wireless debugging helper is connected. A live call is needed to check its audio route.");
        } else if (rootAudio.isChecked()) {
            requestRoot(false, false, true);
        } else {
            setup.setStatus("Enable root or connect the Wireless debugging helper before testing a call.");
        }
    }

    private void showRootConsent(boolean startAfter) {
        if (rootRequestRunning) return;
        new AlertDialog.Builder(this)
                .setTitle("Request root access?")
                .setMessage("Approve Bridge in your root manager. Bridge will use root for call audio, grant its own permissions for features you enabled, and ask Android to keep the relay out of battery optimization.")
                .setNegativeButton(getString(R.string.cancel), (dialog, which) -> restoreRootSwitch())
                .setOnCancelListener(dialog -> restoreRootSwitch())
                .setPositiveButton("Request root", (dialog, which) -> requestRoot(true, startAfter, true))
                .show();
    }

    private void restoreRootSwitch() {
        changingRootSwitch = true;
        rootAudio.setChecked(RelayState.preferences(this).getBoolean("rootVerified", false));
        changingRootSwitch = false;
    }

    private void requestRoot(boolean setupBattery, boolean startAfter) {
        requestRoot(setupBattery, startAfter, false);
    }

    private void requestRoot(boolean setupBattery, boolean startAfter, boolean verifyHelper) {
        if (rootRequestRunning) return;
        rootRequestRunning = true;
        rootAudio.setEnabled(false);
        rootStatus.setText("Waiting for your root manager…");
        if (setup.isShowing()) setup.setStatus("Waiting for your root manager…");
        var missing = relayPermissions();
        new Thread(() -> {
            var result = RootAccess.request(getApplicationContext(), missing, setupBattery, verifyHelper);
            handler.post(() -> {
                var options = RelayState.preferences(this);
                options.edit().putBoolean("rootVerified", result.granted())
                        .putBoolean("rootAudio", result.granted()).apply();
                if (isDestroyed()) return;
                rootRequestRunning = false;
                rootAudio.setEnabled(true);
                restoreRootSwitch();
                String message = result.message();
                if (result.granted() && verifyHelper) {
                    message += result.helperReady() ? " Audio helper started. Test the route on a live call."
                            : " The audio helper could not start on this phone.";
                }
                if (result.granted() && setupBattery) {
                    message += result.batteryUnrestricted() ? " Battery optimization is off for Bridge."
                            : " Review Bridge’s battery settings on Android.";
                }
                rootStatus.setText(message);
                if (setup.isShowing()) setup.setStatus(message);
                updateSettings();
                RelayService.settingsChanged();
                if (startAfter) applyRuntimePermissions(true);
                else if (result.granted() && !setup.isShowing()) applyRuntimePermissions(false);
            });
        }, "bridge-root-access").start();
    }

    private void applyFeatureSetting(boolean enabled) {
        updateSettings();
        RelayService.settingsChanged();
        if (enabled && !setup.isShowing()) {
            if (rootAudio.isChecked() && RelayState.preferences(this).getBoolean("rootVerified", false)
                    && !relayPermissions().isEmpty()) requestRoot(false, false);
            else applyRuntimePermissions(false);
        }
    }

    private void applyRelaySettings() {
        boolean approveRoot = rootAudio.isChecked() && !RelayState.preferences(this).getBoolean("rootVerified", false);
        updateSettings();
        if (approveRoot) {
            showRootConsent(true);
        } else if (rootAudio.isChecked() && !relayPermissions().isEmpty()) {
            requestRoot(false, true);
        } else {
            applyRuntimePermissions(true);
        }
    }

    private void applyRuntimePermissions(boolean startAfter) {
        var permissions = relayPermissions();
        if (!permissions.isEmpty()) {
            requestPermissions(permissions.toArray(new String[0]), startAfter ? ACCESS : FEATURE_ACCESS);
        } else if (startAfter) {
            startRelay();
        }
    }

    private ArrayList<String> relayPermissions() {
        var permissions = new ArrayList<String>();
        require(permissions, Manifest.permission.BLUETOOTH_ADVERTISE);
        require(permissions, Manifest.permission.BLUETOOTH_CONNECT);
        require(permissions, Manifest.permission.POST_NOTIFICATIONS);
        if (calls.isChecked() || answer.isChecked() || rootAudio.isChecked() || wirelessAudio.isChecked() || dial.isChecked()
                || callerID.isChecked() || files.isChecked() || sendSms.isChecked() || deviceStatus.isChecked() || ussd.isChecked()) {
            require(permissions, Manifest.permission.READ_PHONE_STATE);
        }
        if (answer.isChecked()) require(permissions, Manifest.permission.ANSWER_PHONE_CALLS);
        if (dial.isChecked() || ussd.isChecked()) require(permissions, Manifest.permission.CALL_PHONE);
        if (sendSms.isChecked()) require(permissions, Manifest.permission.SEND_SMS);
        if (sms.isChecked()) require(permissions, Manifest.permission.RECEIVE_SMS);
        if (contacts.isChecked()) require(permissions, Manifest.permission.READ_CONTACTS);
        if (callHistory.isChecked() || callerID.isChecked()) require(permissions, Manifest.permission.READ_CALL_LOG);
        if (smsHistory.isChecked()) require(permissions, Manifest.permission.READ_SMS);
        return permissions;
    }

    private void haltRelay() {
        stopRelay();
        showStatus("Relay stopped");
    }

    private record Tile(LinearLayout view, TextView detail) { }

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
            showStatus("Android doesn't offer the default Phone app role.");
            return;
        }
        if (roles.isRoleHeld(role)) {
            showStatus("Bridge is the default Phone app. Enable Answer and end calls, then update the relay.");
            return;
        }
        new AlertDialog.Builder(this).setTitle("Use Bridge as Android’s Phone app?")
                .setMessage("This lets Bridge manage hold, waiting calls and keypad tones. Bridge also handles the Android call screen and ringtone. You can change the default Phone app in Android Settings.")
                .setNegativeButton(getString(R.string.cancel), null)
                .setPositiveButton("Choose Phone app", (dialog, which) -> startActivityForResult(roles.createRequestRoleIntent(role), PHONE_ROLE))
                .show();
    }

    LinearLayout pairingCodeContent() {
        String key = RelayState.pairingCode(this);
        var content = ui.column();
        content.setGravity(Gravity.CENTER_HORIZONTAL);
        var instruction = ui.body("Open Bridge on your iPhone, then scan this code or enter the pairing key.");
        instruction.setGravity(Gravity.CENTER);
        ui.add(content, instruction, 0);
        try {
            var writer = new com.google.zxing.qrcode.QRCodeWriter();
            int side = 320;
            var matrix = writer.encode("bridge-pair:" + key, com.google.zxing.BarcodeFormat.QR_CODE, side, side);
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
            var imageLayout = new LinearLayout.LayoutParams(dp(190), dp(190));
            imageLayout.topMargin = dp(14);
            image.setScaleType(ImageView.ScaleType.FIT_CENTER);
            content.addView(image, imageLayout);
        } catch (com.google.zxing.WriterException error) {
            instruction.setText("Enter this pairing key in Bridge on your iPhone.");
        }
        var code = ui.label(key, 15, ui.accent, 500);
        code.setTypeface(Typeface.MONOSPACE);
        code.setTextIsSelectable(true);
        code.setGravity(Gravity.CENTER);
        code.setTextDirection(View.TEXT_DIRECTION_LTR);
        code.setPadding(dp(12), dp(14), dp(12), dp(14));
        code.setBackground(ui.shape(ui.brandTint, 14));
        ui.add(content, code, 14);
        return content;
    }

    private void showPairingQR() {
        var content = pairingCodeContent();
        content.setPadding(dp(22), dp(8), dp(22), dp(12));
        boolean running = RelayService.isRunning();
        if (!running) {
            var waiting = ui.body("Start the relay so your iPhone can find this phone.");
            waiting.setGravity(Gravity.CENTER);
            ui.add(content, waiting, 12);
        }
        var scroll = new ScrollView(this);
        scroll.addView(content);
        var builder = new AlertDialog.Builder(this).setTitle(getString(R.string.pair_title)).setView(scroll);
        if (running) builder.setPositiveButton(getString(R.string.done), null);
        else builder.setNegativeButton(getString(R.string.cancel), null)
                .setPositiveButton("Start", (dialog, which) -> applyRelaySettings());
        var dialog = builder.create();
        if (dialog.getWindow() != null) dialog.getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE);
        dialog.show();
    }

    @Override protected void onResume() {
        super.onResume();
        handler.post(updateFileStatus);
        var settings = RelayState.preferences(this);
        RelayService.settingsChanged();
        showStatus(settings.getString("error", ""));
    }

    @Override protected void onPause() {
        handler.removeCallbacks(updateFileStatus);
        super.onPause();
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == FILE && result == RESULT_OK && data != null) RelayService.offerFile(data.getData());
        if (request == SETUP_BLUETOOTH && setup.isVisibleStep(BridgeSetup.Step.BLUETOOTH)) {
            if (result == RESULT_OK) startRelay();
            else setup.setStatus("Turn on Bluetooth to continue.");
        }
        if (request == PHONE_ROLE && result == RESULT_OK) {
            answer.setChecked(true);
            showStatus("Bridge is the default Phone app.");
        }
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == ACCESS) startRelay();
        if (request == FEATURE_ACCESS) {
            RelayService.settingsChanged();
            if (!relayPermissions().isEmpty()) showStatus("Some features still need Android permissions.");
        }
        if (request == SETUP_ACCESS && setup.isVisibleStep(BridgeSetup.Step.ACCESS)) {
            if (hasNearbyAccess()) setup.show(BridgeSetup.Step.BATTERY);
            else setup.setStatus("Allow Nearby devices to continue. You can also enable it from App permissions.");
        }
        if (request == HOTSPOT && checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) == PackageManager.PERMISSION_GRANTED) {
            RelayService.setHotspot(true);
        }
    }

    private void updateSettings() {
        RelayState.preferences(this).edit().putBoolean("calls", calls.isChecked())
                .putBoolean("sms", sms.isChecked()).putBoolean("contacts", contacts.isChecked())
                .putBoolean("answer", answer.isChecked()).putBoolean("sendSms", sendSms.isChecked())
                .putBoolean("rootAudio", RelayState.preferences(this).getBoolean("rootVerified", false) && rootAudio.isChecked()).putBoolean("wirelessAudio", wirelessAudio.isChecked())
                .putBoolean("dial", dial.isChecked())
                .putBoolean("files", files.isChecked()).putBoolean("deviceStatus", deviceStatus.isChecked()).putBoolean("remoteRing", remoteRing.isChecked())
                .putBoolean("ussd", ussd.isChecked()).putBoolean("callerID", callerID.isChecked()).putBoolean("callHistory", callHistory.isChecked()).putBoolean("smsHistory", smsHistory.isChecked()).commit();
    }

    private void startRelay() {
        if (!hasNearbyAccess()) {
            showStatus("Nearby devices permission is required.");
            return;
        }
        RelayState.preferences(this).edit().putBoolean("running", true).remove("error").commit();
        var service = new Intent(this, RelayService.class);
        startForegroundService(service);
        showStatus("Starting the relay…");
        status.postDelayed(() -> showStatus(RelayState.preferences(this).getString("error", "")), 800);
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
        toggle.setTextColor(ui.text);
        toggle.setTextSize(15);
        toggle.setSwitchPadding(ui.dp(16));
        toggle.setPadding(0, ui.dp(9), 0, ui.dp(9));
        toggle.setMinHeight(ui.dp(48));
        toggle.setChecked(RelayState.preferences(this).getBoolean(name, defaultValue));
        ui.add(layout, toggle, 0);
        return toggle;
    }

    private Button action(LinearLayout layout, String caption, BridgeUi.Action style, Runnable callback) {
        var button = ui.button(caption, style, callback);
        ui.add(layout, button, 10);
        return button;
    }

    private TextView text(String label, int size) {
        return ui.label(label, size, ui.text, 400);
    }

    private int dp(int value) { return ui.dp(value); }

    private void showStatus(String message) {
        status.setText(message);
        relayStatus.setText(message);
        if (setup.isVisibleStep(BridgeSetup.Step.BLUETOOTH)) setup.setStatus(message);
        status.setVisibility(message.isEmpty() ? View.GONE : View.VISIBLE);
        relayStatus.setVisibility(status.getVisibility());
        updateDashboard();
    }

    private void updateDashboard() {
        boolean running = RelayService.isRunning();
        boolean connected = RelayService.hasAuthenticatedPeer();
        var preferences = RelayState.preferences(this);
        boolean finished = preferences.getBoolean("uiSetupComplete", false);
        if (connected && !finished) {
            preferences.edit().putBoolean("uiSetupComplete", true).apply();
            finished = true;
        }
        intro.setVisibility(finished ? View.GONE : View.VISIBLE);
        int tint = connected ? ui.green : running ? ui.accent : ui.muted;
        setTextIfChanged(deviceTitle, finished ? "Paired iPhone" : getString(R.string.pair_title));
        setTextIfChanged(connection, connected ? "Connected · Encrypted" : running ? "Waiting for iPhone" : "Stopped");
        if (connection.getCurrentTextColor() != tint || connectionDot.getBackground() == null) {
            connection.setTextColor(tint);
            connectionDot.setBackground(ui.shape(tint, 4));
        }
        setTextIfChanged(connectionDetail, connected ? "Your calls and messages are available on your iPhone."
                : running ? "Scan the pairing QR code in Bridge on your iPhone."
                : "Start the relay to connect your iPhone over Bluetooth.");
        setTextIfChanged(startOnHome, connected ? "Manage connection" : running ? getString(R.string.show_qr) : "Start");
        setTextIfChanged(callsTile, featureState(running, preferences.getBoolean("calls", true)));
        setTextIfChanged(smsTile, featureState(running, preferences.getBoolean("sms", false)));
        boolean audioReady = preferences.getBoolean("rootAudio", false) || RelayService.wirelessAudioReady();
        setTextIfChanged(audioTile, running ? (audioReady ? "Ready to try" : "Set up") : "Stopped");
        setTextIfChanged(filesTile, featureState(running, preferences.getBoolean("files", false)));
        setup.refresh();
    }

    private void setTextIfChanged(TextView label, String value) {
        if (!android.text.TextUtils.equals(label.getText(), value)) label.setText(value);
    }

    private String featureState(boolean running, boolean enabled) {
        return !running ? "Stopped" : enabled ? "On" : "Off";
    }
}
