package app.localbridge.relay;

import android.Manifest;
import android.annotation.SuppressLint;
import android.content.Context;
import android.content.pm.PackageManager;
import android.provider.CallLog;
import android.provider.Telephony;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

@SuppressLint("MissingPermission")
final class History {
    private static final int LIMIT = 80;

    private History() {}

    static boolean canRead(Context context, String setting, String permission) {
        return RelayState.preferences(context).getBoolean(setting, false)
                && context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED;
    }

    static JSONArray recent(Context context) throws JSONException {
        var rows = new JSONArray();
        if (canRead(context, "callHistory", Manifest.permission.READ_CALL_LOG)) {
            readCalls(context, rows);
        }
        if (canRead(context, "smsHistory", Manifest.permission.READ_SMS)) {
            readSms(context, rows);
        }
        return rows;
    }

    private static void readCalls(Context context, JSONArray rows) throws JSONException {
        var columns = new String[] {CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME,
                CallLog.Calls.TYPE, CallLog.Calls.DATE, CallLog.Calls.DURATION};
        try (var cursor = context.getContentResolver().query(CallLog.Calls.CONTENT_URI, columns, null, null,
                CallLog.Calls.DATE + " DESC")) {
            for (int count = 0; cursor != null && count < LIMIT && cursor.moveToNext(); count++) {
                String type = switch (cursor.getInt(3)) {
                    case CallLog.Calls.OUTGOING_TYPE -> "Outgoing call";
                    case CallLog.Calls.MISSED_TYPE -> "Missed call";
                    case CallLog.Calls.REJECTED_TYPE -> "Declined call";
                    case CallLog.Calls.BLOCKED_TYPE -> "Blocked call";
                    default -> "Incoming call";
                };
                rows.put(new JSONObject().put("id", "call:" + cursor.getLong(0))
                        .put("number", limit(cursor.getString(1), 80)).put("name", limit(cursor.getString(2), 150))
                        .put("historyType", type).put("time", cursor.getLong(4))
                        .put("duration", cursor.getLong(5)));
            }
        }
    }

    private static void readSms(Context context, JSONArray rows) throws JSONException {
        var columns = new String[] {Telephony.Sms._ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY,
                Telephony.Sms.TYPE, Telephony.Sms.DATE};
        try (var cursor = context.getContentResolver().query(Telephony.Sms.CONTENT_URI, columns, null, null,
                Telephony.Sms.DATE + " DESC")) {
            for (int count = 0; cursor != null && count < LIMIT && cursor.moveToNext();) {
                int type = cursor.getInt(3);
                if (type != Telephony.Sms.MESSAGE_TYPE_SENT && type != Telephony.Sms.MESSAGE_TYPE_INBOX) continue;
                rows.put(new JSONObject().put("id", "sms:" + cursor.getLong(0))
                        .put("number", limit(cursor.getString(1), 80)).put("body", limit(cursor.getString(2), 900))
                        .put("historyType", type == Telephony.Sms.MESSAGE_TYPE_SENT ? "Sent SMS" : "Received SMS")
                        .put("time", cursor.getLong(4)));
                count++;
            }
        }
    }

    private static String limit(String value, int length) {
        return value == null ? "" : value.substring(0, Math.min(value.length(), length));
    }
}
