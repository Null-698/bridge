package app.localbridge.relay;

import android.provider.Settings;
import android.view.View;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;

final class BridgeSetup {
    enum Step {
        WELCOME("Set up Bridge"),
        ACCESS("Choose what to share"),
        BATTERY("Keep Bridge running"),
        BLUETOOTH("Start the relay"),
        PAIR("Connect your iPhone"),
        AUDIO("Call audio"),
        READY("Open Bridge");

        final String title;

        Step(String title) { this.title = title; }
    }

    private final MainActivity activity;
    private final BridgeUi ui;
    private final ScrollView page;
    private Step step;
    private TextView status;
    private Button primary;
    private boolean starting;

    BridgeSetup(MainActivity activity, BridgeUi ui, FrameLayout body) {
        this.activity = activity;
        this.ui = ui;
        page = new ScrollView(activity);
        page.setFillViewport(true);
        page.setBackgroundColor(ui.background);
        page.setVisibility(View.GONE);
        body.addView(page, new FrameLayout.LayoutParams(-1, -1));
    }

    boolean isShowing() {
        return page.getVisibility() == View.VISIBLE;
    }

    boolean isVisibleStep(Step expected) { return isShowing() && step == expected; }

    void begin() {
        int saved = RelayState.preferences(activity).getInt("bridgeSetupStep", 0);
        Step[] steps = Step.values();
        show(steps[Math.max(0, Math.min(saved, steps.length - 1))]);
    }

    void show(Step destination) {
        starting = false;
        step = destination;
        RelayState.preferences(activity).edit().putInt("bridgeSetupStep", step.ordinal()).apply();
        page.removeAllViews();
        var content = ui.column();
        content.setPaddingRelative(ui.dp(22), ui.dp(18), ui.dp(22), ui.dp(24));
        var header = ui.row();
        if (step != Step.WELCOME) {
            header.addView(ui.iconButton(R.drawable.bridge_back, "Back", this::back),
                    new LinearLayout.LayoutParams(ui.dp(44), ui.dp(44)));
            header.addView(new View(activity), new LinearLayout.LayoutParams(ui.dp(10), 1));
        }
        var progress = new ProgressBar(activity, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(Step.values().length);
        progress.setProgress(step.ordinal() + 1);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(ui.accent));
        progress.setContentDescription("Setup progress");
        header.addView(progress, new LinearLayout.LayoutParams(0, ui.dp(5), 1));
        content.addView(header);

        var heading = ui.title(step.title, 30);
        heading.setAccessibilityHeading(true);
        ui.add(content, heading, 22);
        var panel = ui.card(20);
        ui.add(content, panel, 16);
        switch (step) {
            case WELCOME -> welcome(panel);
            case ACCESS -> access(panel);
            case BATTERY -> battery(panel);
            case BLUETOOTH -> bluetooth(panel);
            case PAIR -> pair(panel);
            case AUDIO -> audio(panel);
            case READY -> ready(panel);
        }
        status = ui.body("");
        status.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_POLITE);
        ui.add(content, status, 14);
        configureActions(content);
        page.addView(content, new FrameLayout.LayoutParams(-1, -2));
        page.setVisibility(View.VISIBLE);
        page.bringToFront();
        activity.coverForSetup();
        page.scrollTo(0, 0);
        refresh();
        heading.sendAccessibilityEvent(android.view.accessibility.AccessibilityEvent.TYPE_VIEW_FOCUSED);
    }

    private void welcome(LinearLayout panel) {
        panel.addView(new SetupPhonePreview(ui), new LinearLayout.LayoutParams(-1, ui.dp(175)));
        var hint = ui.label("Drag to rotate", 12, ui.muted, 500);
        hint.setGravity(android.view.Gravity.CENTER);
        hint.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        ui.add(panel, hint, 4);
        ui.add(panel, ui.body("Use this Android phone’s SIM for calls and texts on your iPhone. Bridge connects the phones over an encrypted Bluetooth link."), 14);
        addButton(panel, "App language", BridgeUi.Action.QUIET, () -> activity.openSetupSetting(Settings.ACTION_APP_LOCALE_SETTINGS, true));
    }

    private void access(LinearLayout panel) {
        panel.addView(ui.body("Choose which incoming activity to relay. Android will ask for the permissions Bridge needs."));
        addChoice(panel, "Incoming calls", "calls", true);
        addChoice(panel, "Incoming texts", "sms", false);
        addButton(panel, "App permissions", BridgeUi.Action.QUIET,
                () -> activity.openSetupSetting(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, true));
    }

    private void addChoice(LinearLayout panel, String caption, String option, boolean fallback) {
        var toggle = new Switch(activity);
        toggle.setText(caption);
        toggle.setTextColor(ui.text);
        toggle.setMinHeight(ui.dp(48));
        toggle.setChecked(RelayState.preferences(activity).getBoolean(option, fallback));
        toggle.setOnCheckedChangeListener((view, checked) -> activity.setSetupShareOption(option, checked));
        ui.add(panel, toggle, 8);
    }

    private void battery(LinearLayout panel) {
        panel.addView(ui.body("If Android stops Bridge in the background, incoming calls and texts may stop reaching your iPhone. You can review Bridge’s battery settings before continuing."));
        addButton(panel, "Review battery settings", BridgeUi.Action.SECONDARY,
                () -> activity.openSetupSetting(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS, false));
    }

    private void bluetooth(LinearLayout panel) {
        panel.addView(ui.body("Turn on Bluetooth and start the relay so Bridge can be found from your iPhone. Keep the phones nearby."));
    }

    private void pair(LinearLayout panel) {
        panel.addView(activity.pairingCodeContent());
    }

    private void audio(LinearLayout panel) {
        panel.addView(ui.body("Check the Android helper first. Then place a short call to someone you know and use Test Call Audio in Bridge on your iPhone to check the route and both directions."));
        addButton(panel, "Request root access", BridgeUi.Action.SECONDARY, activity::requestSetupRoot);
        addButton(panel, "Check audio helper", BridgeUi.Action.SECONDARY, activity::checkSetupAudio);
        addButton(panel, "Open call audio settings", BridgeUi.Action.SECONDARY, () -> {
            leave(false);
            activity.openSetupAudioSettings();
        });
    }

    private void ready(LinearLayout panel) {
        boolean paired = RelayService.hasAuthenticatedPeer()
                || RelayState.preferences(activity).getBoolean("uiSetupComplete", false);
        panel.addView(ui.title(paired ? "Your phones are paired" : "Pairing can be finished later", 19));
        ui.add(panel, ui.body(paired
                ? "Leave Bridge running on Android and open Keypad or Messages on your iPhone."
                : "Open Pairing code from Home when you have both phones nearby."), 8);
    }

    private void configureActions(LinearLayout content) {
        primary = switch (step) {
            case WELCOME -> addButton(content, "Get started", BridgeUi.Action.PRIMARY, () -> show(Step.ACCESS));
            case ACCESS -> addButton(content, "Continue", BridgeUi.Action.PRIMARY, activity::requestSetupPermissions);
            case BATTERY -> addButton(content, "Continue", BridgeUi.Action.PRIMARY, () -> show(Step.BLUETOOTH));
            case BLUETOOTH -> addButton(content, "Start Bluetooth relay", BridgeUi.Action.PRIMARY, () -> {
                starting = true;
                activity.startSetupRelay();
            });
            case PAIR -> addButton(content, "Continue", BridgeUi.Action.PRIMARY, () -> show(Step.AUDIO));
            case AUDIO -> addButton(content, "Continue", BridgeUi.Action.PRIMARY, () -> show(Step.READY));
            case READY -> addButton(content, "Open Bridge", BridgeUi.Action.PRIMARY, () -> leave(true));
        };
        if (step == Step.PAIR) {
            addButton(content, "Pair later", BridgeUi.Action.QUIET, () -> show(Step.AUDIO));
        } else if (step != Step.READY) {
            addButton(content, "Set up later", BridgeUi.Action.QUIET, () -> leave(true));
        }
    }

    void back() {
        if (step == Step.WELCOME) leave(true);
        else show(Step.values()[step.ordinal() - 1]);
    }

    void refresh() {
        if (!isShowing()) return;
        boolean running = RelayService.isRunning();
        boolean connected = RelayService.hasAuthenticatedPeer();
        if (step == Step.BLUETOOTH && running && starting) {
            show(Step.PAIR);
            return;
        }
        if (step == Step.BLUETOOTH) {
            String title = running ? "Show pairing code" : "Start Bluetooth relay";
            if (!android.text.TextUtils.equals(primary.getText(), title)) primary.setText(title);
        }
        if (step == Step.PAIR) {
            primary.setEnabled(connected);
            setStatus(connected ? "Connected · Encrypted" : running ? "Waiting for iPhone" : "Go back and start the relay.");
        }
    }

    void setStatus(String message) {
        if (!isShowing()) return;
        if (!android.text.TextUtils.equals(status.getText(), message)) status.setText(message);
        status.setVisibility(message.isEmpty() ? View.GONE : View.VISIBLE);
    }

    private void leave(boolean finished) {
        var preferences = RelayState.preferences(activity).edit();
        if (finished) preferences.putBoolean("bridgeSetupGuideSeen", true).remove("bridgeSetupStep");
        else preferences.putInt("bridgeSetupStep", Step.AUDIO.ordinal());
        preferences.apply();
        page.setVisibility(View.GONE);
        activity.restoreAfterSetup();
    }

    private Button addButton(LinearLayout panel, String caption, BridgeUi.Action style, Runnable action) {
        var button = ui.button(caption, style, action);
        ui.add(panel, button, 10);
        return button;
    }
}
