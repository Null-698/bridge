package app.localbridge.relay;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.provider.Telephony;
import android.telephony.SmsMessage;
import org.json.JSONException;

public final class SmsReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        if (!Telephony.Sms.Intents.SMS_RECEIVED_ACTION.equals(intent.getAction())) return;
        var settings = RelayState.preferences(context);
        if (!settings.getBoolean("running", false) || !settings.getBoolean("sms", false)) return;
        SmsMessage[] messages = Telephony.Sms.Intents.getMessagesFromIntent(intent);
        if (messages == null || messages.length == 0) return;
        StringBuilder body = new StringBuilder();
        for (SmsMessage part : messages) {
            if (part != null && part.getDisplayMessageBody() != null) body.append(part.getDisplayMessageBody());
        }
        String sender = messages[0] == null ? null : messages[0].getDisplayOriginatingAddress();
        try {
            RelayState.record(context, RelayState.event("sms", sender == null ? "" : sender, body.substring(0, Math.min(900, body.length()))));
            RelayService.flushPending();
        } catch (JSONException ignored) {
            // The intent is ignored if it cannot be represented.
        }
    }
}
