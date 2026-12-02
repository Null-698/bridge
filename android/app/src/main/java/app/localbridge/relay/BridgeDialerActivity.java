package app.localbridge.relay;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.telecom.TelecomManager;
import android.text.InputType;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

public final class BridgeDialerActivity extends Activity {
    private LinearLayout controls;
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
        var page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        int padding = Math.round(20 * getResources().getDisplayMetrics().density);
        page.setPadding(padding, padding * 2, padding, padding * 2);
        var scroll = new ScrollView(this);
        scroll.addView(page);
        setContentView(scroll);
        var title = new TextView(this);
        title.setText("Bridge Phone");
        title.setTextSize(24);
        page.addView(title);
        controls = new LinearLayout(this);
        controls.setOrientation(LinearLayout.VERTICAL);
        page.addView(controls);
        number = new EditText(this);
        number.setSingleLine(true);
        number.setInputType(InputType.TYPE_CLASS_PHONE);
        number.setHint("Phone number");
        page.addView(number);
        button(page, "Place call on this phone", this::dial);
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
        if (service == null) return;
        for (var call : service.entries(false)) {
            var title = new TextView(this);
            String label = !call.name().isEmpty() ? call.name() : call.number();
            title.setText((label.isEmpty() ? "Phone call" : label) + " · " + call.state());
            title.setTextSize(18);
            controls.addView(title);
            if ("ringing".equals(call.state())) {
                button(controls, "Answer", () -> control(call.id(), "answer", null));
                button(controls, "Decline", () -> control(call.id(), "hangup", null));
                continue;
            }
            button(controls, "End call", () -> control(call.id(), "hangup", null));
            if ("active".equals(call.state())) {
                if (call.canHold()) button(controls, "Hold", () -> control(call.id(), "hold", null));
                button(controls, "Keypad", () -> showKeys(call.id()));
            }
            if (call.canHold() && "held".equals(call.state())) {
                button(controls, "Resume", () -> control(call.id(), "resume", null));
            }
        }
    }

    private void showKeys(String id) {
        String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
        new android.app.AlertDialog.Builder(this).setTitle("Call keypad")
                .setItems(digits, (dialog, index) -> control(id, "dtmf", digits[index]))
                .setNegativeButton("Done", null).show();
    }

    private void control(String id, String action, String digit) {
        var service = observed;
        if (service == null || !service.control(id, action, digit, false)) {
            toast("Android could not perform that call action.");
        }
    }

    private void button(LinearLayout parent, String label, Runnable action) {
        var button = new Button(this);
        button.setText(label);
        button.setOnClickListener(view -> action.run());
        parent.addView(button);
    }

    private void toast(String message) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
    }
}
