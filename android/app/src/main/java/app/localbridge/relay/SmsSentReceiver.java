package app.localbridge.relay;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.net.Uri;
import android.telephony.SmsManager;
import android.telephony.SmsMessage;
import android.telephony.SubscriptionManager;
import java.util.ArrayList;

public final class SmsSentReceiver extends BroadcastReceiver {
    private static final String ACTION = "app.localbridge.relay.SMS_SENT";
    private static final String DELIVERED = "app.localbridge.relay.SMS_DELIVERED";
    private static final String DELIMITER = ":";
    private static final long EXPIRY_MS = 24 * 60 * 60 * 1000L;

    private static SharedPreferences tracking(Context context) {
        return context.getSharedPreferences("sentSms", Context.MODE_PRIVATE);
    }

    static void clear(Context context) {
        tracking(context).edit().clear().commit();
    }

    @SuppressLint("MissingPermission")
    static void send(Context context, String request, String number, String body, int selectedSubscription) {
        SmsManager manager = context.getSystemService(SmsManager.class);
        if (selectedSubscription >= 0 && !DeviceTools.activeSIM(context, selectedSubscription)) {
            RelayState.result(context, request, "The selected SMS SIM is no longer available.");
            return;
        }
        int subscription = selectedSubscription >= 0 ? selectedSubscription : SubscriptionManager.getDefaultSmsSubscriptionId();
        if (manager == null || !SubscriptionManager.isValidSubscriptionId(subscription)) {
            RelayState.result(context, request, "Choose a default SMS SIM on Android, then try again.");
            return;
        }
        if (!number.matches("\\+?[0-9]{3,20}") || body.isBlank() || body.length() > 900) {
            RelayState.result(context, request, "Android couldn’t send this SMS. Check the number and message length.");
            return;
        }
        var state = tracking(context);
        if (state.contains(request)) return;
        try {
            manager = manager.createForSubscriptionId(subscription);
            ArrayList<String> parts = manager.divideMessage(body);
            if (parts.isEmpty() || parts.size() > 25) {
                RelayState.result(context, request, "Android couldn’t send this message. Try a shorter one.");
                return;
            }
            var write = state.edit();
            long now = System.currentTimeMillis();
            for (var entry : state.getAll().entrySet()) {
                if (entry.getValue() instanceof String value && timestamp(value) < now - EXPIRY_MS) {
                    write.remove(entry.getKey());
                }
            }
            String progress = now + DELIMITER + parts.size() + DELIMITER + "0";
            if (!write.putString(request, progress).putString(request + ":delivery", progress).commit()) {
                RelayState.result(context, request, "Android couldn’t prepare the SMS.");
                return;
            }

            var sent = new ArrayList<PendingIntent>();
            var delivered = new ArrayList<PendingIntent>();
            for (int i = 0; i < parts.size(); i++) {
                var intent = new Intent(context, SmsSentReceiver.class).setAction(ACTION)
                        .setData(Uri.parse("bridge://sms/" + request + "/" + i));
                sent.add(PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_ONE_SHOT));
                // The system SMS dispatcher fills this explicit, one-shot intent with the status PDU.
                var receipt = new Intent(intent).setAction(DELIVERED);
                delivered.add(PendingIntent.getBroadcast(context, 0, receipt, PendingIntent.FLAG_MUTABLE | PendingIntent.FLAG_ONE_SHOT));
            }
            if (parts.size() == 1) manager.sendTextMessage(number, null, parts.get(0), sent.get(0), delivered.get(0));
            else manager.sendMultipartTextMessage(number, null, parts, sent, delivered);
        } catch (RuntimeException error) {
            state.edit().putString(request, System.currentTimeMillis() + DELIMITER + "done").remove(request + ":delivery").commit();
            RelayState.result(context, request, "Android couldn’t send the SMS. Check its SMS permission and SIM.");
        }
    }

    private static long timestamp(String value) {
        int separator = value.indexOf(DELIMITER);
        if (separator < 0) return 0;
        try {
            return Long.parseLong(value.substring(0, separator));
        } catch (NumberFormatException error) {
            return 0;
        }
    }

    private static boolean delivered(Intent intent) {
        var pdu = intent.getByteArrayExtra("pdu");
        if (pdu == null) return false;
        try {
            var message = SmsMessage.createFromPdu(pdu, intent.getStringExtra("format"));
            if (message == null || !message.isStatusReportMessage()) return false;
            // 3GPP TP-Status zero means received by the destination. 3GPP2 reports use the same zero success value.
            return message.getStatus() == 0;
        } catch (RuntimeException error) {
            return false;
        }
    }

    @Override public void onReceive(Context context, Intent intent) {
        Uri data = intent.getData();
        boolean delivery = DELIVERED.equals(intent.getAction());
        if ((!delivery && !ACTION.equals(intent.getAction())) || data == null || data.getPathSegments().size() != 2) return;
        String request = data.getPathSegments().get(0);
        var state = tracking(context);
        String key = delivery ? request + ":delivery" : request;
        String record = state.getString(key, "");
        String[] progress = record.split(DELIMITER);
        if (progress.length != 3) return;
        int outstanding = Integer.parseInt(progress[1]) - 1;
        boolean success = delivery ? delivered(intent) : getResultCode() == Activity.RESULT_OK;
        int failed = Integer.parseInt(progress[2]) + (success ? 0 : 1);
        if (outstanding != 0) {
            state.edit().putString(key, progress[0] + DELIMITER + outstanding + DELIMITER + failed).commit();
            return;
        }
        state.edit().putString(key, progress[0] + DELIMITER + "done").commit();
        if (delivery) {
            if (failed == 0) RelayState.delivery(context, request);
            return;
        }
        if (failed != 0) state.edit().remove(request + ":delivery").commit();
        RelayState.result(context, request, failed == 0, failed == 0
                ? "SMS sent from Android." : "Android reported that one or more SMS parts failed to send.");
    }
}
