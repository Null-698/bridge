package app.localbridge.relay;

import android.content.Context;
import android.content.SharedPreferences;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.security.SecureRandom;
import java.util.UUID;

final class RelayState {
    private static final SecureRandom RANDOM = new SecureRandom();

    private RelayState() {}

    static SharedPreferences preferences(Context context) {
        return context.getSharedPreferences("relay", Context.MODE_PRIVATE);
    }

    static synchronized String pairingCode(Context context) {
        var preferences = preferences(context);
        String code = preferences.getString("pairing", null);
        if (code == null) {
            code = newCode();
            preferences.edit().putString("pairing", code).commit();
        }
        return code;
    }

    static synchronized void forgetPhone(Context context) {
        preferences(context).edit().putString("pairing", newCode()).remove("events").commit();
        SmsSentReceiver.clear(context);
    }

    private static String newCode() {
        byte[] bytes = new byte[16];
        RANDOM.nextBytes(bytes);
        char[] digits = "0123456789abcdef".toCharArray();
        StringBuilder code = new StringBuilder(32);
        for (byte value : bytes) {
            code.append(digits[(value & 0xff) >>> 4]).append(digits[value & 0xf]);
        }
        return code.toString();
    }

    static JSONObject event(String kind, String from, String body) throws JSONException {
        return new JSONObject().put("kind", kind).put("id", UUID.randomUUID().toString())
                .put("from", from).put("body", body).put("time", System.currentTimeMillis());
    }

    static void result(Context context, String request, String status) {
        result(context, request, false, status);
    }

    static void result(Context context, String request, boolean success, String status) {
        try {
            record(context, event("command_result", "", status).put("request", request).put("success", success));
            RelayService.flushPending();
        } catch (JSONException ignored) {
            // Status fields are locally generated strings.
        }
    }

    static void delivery(Context context, String request) {
        try {
            record(context, event("command_result", "", "Carrier confirmed SMS delivery.")
                    .put("request", request).put("success", true).put("delivery", true));
            RelayService.flushPending();
        } catch (JSONException ignored) {
            // Status fields are locally generated strings.
        }
    }

    static synchronized JSONArray pending(Context context) {
        try {
            return new JSONArray(preferences(context).getString("events", "[]"));
        } catch (JSONException ignored) {
            return new JSONArray();
        }
    }

    static synchronized void record(Context context, JSONObject event) {
        JSONArray events = pending(context);
        while (events.length() >= 80) events.remove(0);
        events.put(event);
        preferences(context).edit().putString("events", events.toString()).commit();
    }

    static synchronized void acknowledge(Context context, String id) {
        JSONArray events = pending(context);
        for (int i = 0; i < events.length(); i++) {
            JSONObject event = events.optJSONObject(i);
            if (event != null && id.equals(event.optString("id"))) {
                events.remove(i);
                preferences(context).edit().putString("events", events.toString()).commit();
                return;
            }
        }
    }
}
