package app.localbridge.relay;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.telecom.TelecomManager;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Toast;

public final class BridgeDialerActivity extends Activity {
    private BridgeUi ui;
    private LinearLayout controls;
    private LinearLayout dialForm;
    private EditText number;
    private BridgeInCallService observed;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable refresh = this::renderCalls;
    private final Runnable checkService = new Runnable() {
        @Override public void run() {
            var service = BridgeInCallService.current();
            if (observed != service) {
                if (observed != null) observed.removeObserver(refresh);
                observed = service;
                if (observed != null) observed.observe(refresh);
                renderCalls();
            }
            main.postDelayed(this, 600);
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        ui = new BridgeUi(this);
        getWindow().setDecorFitsSystemWindows(false);
        var screen = new FrameLayout(this);
        screen.setBackgroundColor(ui.background);
        screen.addView(ui.glow(), new FrameLayout.LayoutParams(-1, -1));
        var page = ui.column();
        page.setPadding(ui.dp(18), ui.dp(20), ui.dp(18), ui.dp(28));
        var scroll = new ScrollView(this);
        scroll.setVerticalScrollBarEnabled(false);
        scroll.setFillViewport(true);
        scroll.addView(page, new FrameLayout.LayoutParams(-1, -2));
        screen.addView(scroll, new FrameLayout.LayoutParams(-1, -1));
        screen.setOnApplyWindowInsetsListener((view, insets) -> {
            var bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
            var keyboard = insets.getInsets(WindowInsets.Type.ime());
            scroll.setPadding(bars.left, bars.top, bars.right, Math.max(bars.bottom, keyboard.bottom));
            return insets;
        });
        setContentView(screen);
        var header = ui.row();
        header.addView(ui.iconButton(R.drawable.bridge_back, "Back", this::finish),
                new LinearLayout.LayoutParams(ui.dp(44), ui.dp(44)));
        var title = ui.title("Phone", 26);
        var titleLayout = new LinearLayout.LayoutParams(0, -2, 1);
        titleLayout.setMarginStart(ui.dp(14));
        header.addView(title, titleLayout);
        page.addView(header);
        controls = ui.column();
        ui.add(page, controls, 12);
        dialForm = ui.card(20);
        dialForm.addView(ui.title("Place a call", 17));
        number = new EditText(this);
        number.setSingleLine(true);
        number.setInputType(InputType.TYPE_CLASS_PHONE);
        number.setHint("Phone number");
        number.setContentDescription("Phone number");
        number.setTextColor(ui.text);
        number.setHintTextColor(ui.muted);
        number.setBackground(ui.shape(ui.surface, 16));
        number.setPadding(ui.dp(14), ui.dp(12), ui.dp(14), ui.dp(12));
        number.setMinHeight(ui.dp(48));
        ui.add(dialForm, number, 12);
        button(dialForm, "Call", BridgeUi.Action.PRIMARY, this::dial);
        ui.add(page, dialForm, 12);
        fillNumber(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        fillNumber(intent);
    }

    @Override protected void onResume() {
        super.onResume();
        main.post(checkService);
        renderCalls();
    }

    @Override protected void onPause() {
        main.removeCallbacks(checkService);
        if (observed != null) observed.removeObserver(refresh);
        observed = null;
        super.onPause();
    }

    private void fillNumber(Intent intent) {
        if (Intent.ACTION_DIAL.equals(intent.getAction()) && intent.getData() != null
                && "tel".equalsIgnoreCase(intent.getData().getScheme())) {
            number.setText(intent.getData().getSchemeSpecificPart());
        }
    }

    private void dial() {
        var keyguard = getSystemService(android.app.KeyguardManager.class);
        if (keyguard != null && keyguard.isDeviceLocked()) {
            toast("Unlock Android to place a call.");
            return;
        }
        String value = android.telephony.PhoneNumberUtils.stripSeparators(number.getText().toString());
        if (!value.matches("\\+?[0-9*#]{2,25}")) {
            toast("Enter a phone number.");
            return;
        }
        try {
            var telecom = getSystemService(TelecomManager.class);
            if (telecom == null) throw new IllegalStateException();
            telecom.placeCall(Uri.fromParts("tel", value, null), new Bundle());
        } catch (RuntimeException error) {
            toast("Android could not place the call.");
        }
    }

    private void renderCalls() {
        controls.removeAllViews();
        var service = observed;
        var entries = service != null ? service.localEntries() : java.util.List.<BridgeInCallService.Entry>of();
        dialForm.setVisibility(entries.isEmpty() ? View.VISIBLE : View.GONE);
        for (var call : entries) {
            var panel = ui.card(20);
            var caller = ui.row();
            caller.addView(ui.iconBubble(R.drawable.bridge_call, ui.greenTint, ui.green, 48, 22),
                    new LinearLayout.LayoutParams(ui.dp(48), ui.dp(48)));
            String label = !call.name().isEmpty() ? call.name() : call.number();
            var details = ui.column();
            details.addView(ui.title(label.isEmpty() ? "Phone call" : label, 18));
            String callState = switch (call.state()) {
                case "ringing" -> "Incoming call";
                case "active" -> "Connected";
                case "held" -> "On hold";
                default -> "Connecting";
            };
            ui.add(details, ui.label(callState, 13, ui.muted, 500), 4);
            var detailLayout = new LinearLayout.LayoutParams(0, -2, 1);
            detailLayout.setMarginStart(ui.dp(12));
            caller.addView(details, detailLayout);
            panel.addView(caller);
            if ("ringing".equals(call.state())) {
                button(panel, "Answer", BridgeUi.Action.PRIMARY, () -> control(call.id(), "answer", null));
                button(panel, "Decline", BridgeUi.Action.DESTRUCTIVE, () -> control(call.id(), "hangup", null));
            } else {
                if ("active".equals(call.state())) {
                    if (call.canHold()) button(panel, "Hold", BridgeUi.Action.SECONDARY, () -> control(call.id(), "hold", null));
                    button(panel, "Keypad", BridgeUi.Action.SECONDARY, () -> showKeys(call.id()));
                }
                if (call.canHold() && "held".equals(call.state())) {
                    button(panel, "Resume", BridgeUi.Action.PRIMARY, () -> control(call.id(), "resume", null));
                }
                button(panel, "End call", BridgeUi.Action.DESTRUCTIVE, () -> control(call.id(), "hangup", null));
            }
            ui.add(controls, panel, 12);
        }
    }

    private void showKeys(String id) {
        var pad = ui.column();
        pad.setPadding(ui.dp(20), ui.dp(8), ui.dp(20), 0);
        String digits = "123456789*0#";
        for (int r = 0; r < 4; r++) {
            var row = ui.row();
            row.setGravity(Gravity.CENTER);
            for (int c = 0; c < 3; c++) {
                String digit = String.valueOf(digits.charAt(r * 3 + c));
                var key = ui.button(digit, BridgeUi.Action.SECONDARY, () -> control(id, "dtmf", digit));
                key.setTextSize(22);
                var layout = new LinearLayout.LayoutParams(0, ui.dp(54), 1);
                if (c > 0) layout.setMarginStart(ui.dp(10));
                row.addView(key, layout);
            }
            ui.add(pad, row, 8);
        }
        new android.app.AlertDialog.Builder(this).setTitle("Call keypad").setView(pad)
                .setNegativeButton(getString(R.string.done), null).show();
    }

    private void control(String id, String action, String digit) {
        var service = observed;
        if (service == null || !service.control(id, action, digit, false)) {
            toast("Android could not perform that call action.");
        }
    }

    private void button(LinearLayout parent, String label, BridgeUi.Action style, Runnable action) {
        ui.add(parent, ui.button(label, style, action), 10);
    }

    private void toast(String message) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
    }
}
