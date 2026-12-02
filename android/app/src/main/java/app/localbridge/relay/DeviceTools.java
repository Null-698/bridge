package app.localbridge.relay;

import android.Manifest;
import android.annotation.SuppressLint;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.media.Ringtone;
import android.media.RingtoneManager;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Handler;
import android.telecom.PhoneAccount;
import android.telecom.PhoneAccountHandle;
import android.telecom.TelecomManager;
import android.telephony.SubscriptionManager;
import android.telephony.TelephonyManager;
import java.util.LinkedHashMap;
import java.util.Map;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

@SuppressLint("MissingPermission")
final class DeviceTools {
    private final Context context;
    private final Handler handler;
    private final Map<String, PhoneAccountHandle> phoneAccounts = new LinkedHashMap<>();
    private Ringtone ringtone;
    private final Runnable silence = this::stopRinging;
    private String activeUssd;
    private WifiManager.LocalOnlyHotspotReservation hotspot;
    private int hotspotGeneration;
    private boolean hotspotStarting;
    private String hotspotStatus = "Hotspot off";

    String hotspotStatus() { return hotspotStatus; }

    void setHotspot(boolean enabled, Runnable update) {
        if (!enabled) {
            hotspotGeneration++;
            hotspotStarting = false;
            if (hotspot != null) hotspot.close();
            hotspot = null;
            hotspotStatus = "Hotspot off";
            update.run();
            return;
        }
        if (hotspot != null || hotspotStarting) return;
        var manager = context.getSystemService(WifiManager.class);
        if (manager == null || context.checkSelfPermission(Manifest.permission.NEARBY_WIFI_DEVICES) != PackageManager.PERMISSION_GRANTED) {
            hotspotStatus = "Allow Nearby Wi-Fi devices to start a hotspot.";
            return;
        }
        int generation = ++hotspotGeneration;
        try {
            hotspotStarting = true;
            hotspotStatus = "Starting local hotspot…";
            manager.startLocalOnlyHotspot(new WifiManager.LocalOnlyHotspotCallback() {
                @Override public void onStarted(WifiManager.LocalOnlyHotspotReservation reservation) {
                    if (hotspotGeneration != generation) {
                        reservation.close();
                        return;
                    }
                    hotspotStarting = false;
                    hotspot = reservation;
                    var config = reservation.getSoftApConfiguration();
                    hotspotStatus = "Wi-Fi: " + config.getSsid() + "\nPassword: " + config.getPassphrase();
                    update.run();
                }

                @Override public void onFailed(int reason) {
                    if (hotspotGeneration != generation) return;
                    hotspotStarting = false;
                    hotspotStatus = "Android couldn’t start a local hotspot.";
                    update.run();
                }

                @Override public void onStopped() {
                    if (hotspotGeneration == generation) setHotspot(false, update);
                }
            }, handler);
        } catch (RuntimeException error) {
            hotspotStarting = false;
            hotspotStatus = "Android couldn’t start a local hotspot. Try with Bridge open.";
            update.run();
        }
    }

    DeviceTools(Context context, Handler handler) {
        this.context = context;
        this.handler = handler;
    }

    JSONObject snapshot(boolean canDial, boolean canSendSMS) throws JSONException {
        boolean status = enabled("deviceStatus");
        boolean phoneState = context.checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
        var data = new JSONObject().put("canRing", enabled("remoteRing")).put("canUssd", canUssd());
        phoneAccounts.clear();
        var sims = new JSONArray();
        var accounts = new JSONArray();
        if (phoneState) {
            var subscriptions = context.getSystemService(SubscriptionManager.class);
            var telephony = context.getSystemService(TelephonyManager.class);
            if (subscriptions != null && (canSendSMS || status || canUssd())) {
                try {
                    var active = subscriptions.getActiveSubscriptionInfoList();
                    if (active != null) for (var sim : active) {
                        if (sims.length() >= 8) break;
                        int id = sim.getSubscriptionId();
                        var item = new JSONObject().put("id", id).put("slot", sim.getSimSlotIndex())
                                .put("label", label(sim.getDisplayName()));
                        if (status) {
                            item.put("carrier", label(sim.getCarrierName()));
                            var modem = telephony == null ? null : telephony.createForSubscriptionId(id);
                            try {
                                var signal = modem == null ? null : modem.getSignalStrength();
                                if (signal != null) item.put("signal", signal.getLevel());
                            } catch (RuntimeException ignored) {
                                // Some devices withhold this value.
                            }
                        }
                        sims.put(item);
                    }
                } catch (RuntimeException ignored) {
                    // Devices without active subscriptions still report battery status.
                }
            }
            var telecom = context.getSystemService(TelecomManager.class);
            if (canDial && telecom != null) {
                try {
                    for (PhoneAccountHandle handle : telecom.getCallCapablePhoneAccounts()) {
                        if (accounts.length() >= 8) break;
                        var account = telecom.getPhoneAccount(handle);
                        if (account == null || !account.hasCapabilities(PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION)) continue;
                        String key = handle.getComponentName().flattenToShortString() + "/" + handle.getId();
                        if (key.length() > 200) continue;
                        phoneAccounts.put(key, handle);
                        accounts.put(new JSONObject().put("id", key).put("label", label(account.getLabel())));
                    }
                } catch (RuntimeException ignored) {
                    // The default Android call account is still available.
                }
            }
        }
        if (status) {
            var battery = context.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
            if (battery != null) {
                int level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1);
                int scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, 0);
                if (level >= 0 && scale > 0) data.put("battery", Math.round(100f * level / scale));
                data.put("charging", battery.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0);
            }
        }
        if (hotspot != null) {
            var config = hotspot.getSoftApConfiguration();
            data.put("hotspotName", config.getSsid()).put("hotspotPassword", config.getPassphrase());
        }
        return data.put("sims", sims).put("callAccounts", accounts);
    }

    PhoneAccountHandle phoneAccount(String key) {
        return phoneAccounts.get(key);
    }

    static boolean activeSIM(Context context, int subscription) {
        var manager = context.getSystemService(SubscriptionManager.class);
        try {
            return manager != null && manager.getActiveSubscriptionInfo(subscription) != null;
        } catch (RuntimeException error) {
            return false;
        }
    }

    private boolean canUssd() {
        return enabled("ussd") && context.checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED;
    }

    private boolean enabled(String key) {
        return RelayState.preferences(context).getBoolean(key, false);
    }

    void ussd(String request, String code, int subscription) {
        if (!canUssd() || !code.matches("[*#][0-9*#]{1,29}#")) {
            RelayState.result(context, request, "Enable USSD on Android and enter a valid carrier code.");
            return;
        }
        if (activeUssd != null) {
            RelayState.result(context, request, "Android is already waiting for a carrier response.");
            return;
        }
        var telephony = context.getSystemService(TelephonyManager.class);
        if (telephony == null || (subscription >= 0 && !activeSIM(context, subscription))) {
            RelayState.result(context, request, "The selected SIM is no longer available.");
            return;
        }
        if (subscription >= 0) telephony = telephony.createForSubscriptionId(subscription);
        activeUssd = request;
        try {
            telephony.sendUssdRequest(code, new TelephonyManager.UssdResponseCallback() {
                @Override public void onReceiveUssdResponse(TelephonyManager phone, String code, CharSequence result) {
                    finishUssd(request, result == null || result.length() == 0 ? "Carrier returned an empty response."
                            : result.subSequence(0, Math.min(1200, result.length())).toString());
                }
                @Override public void onReceiveUssdResponseFailed(TelephonyManager phone, String code, int failureCode) {
                    finishUssd(request, "The carrier or Android device declined the USSD request.");
                }
            }, handler);
            handler.postDelayed(() -> finishUssd(request, "The carrier did not respond."), 35_000);
        } catch (RuntimeException error) {
            finishUssd(request, "Android couldn’t send the carrier request.");
        }
    }

    private void finishUssd(String request, String response) {
        if (!request.equals(activeUssd)) return;
        activeUssd = null;
        RelayState.result(context, request, response);
    }

    boolean ring() {
        if (!enabled("remoteRing")) return false;
        stopRinging();
        try {
            var uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE);
            ringtone = uri == null ? null : RingtoneManager.getRingtone(context, uri);
            if (ringtone == null) return false;
            ringtone.play();
            handler.postDelayed(silence, 15_000);
            return true;
        } catch (RuntimeException error) {
            stopRinging();
            return false;
        }
    }

    void stopRinging() {
        handler.removeCallbacks(silence);
        if (ringtone != null) {
            ringtone.stop();
            ringtone = null;
        }
    }

    private static String label(CharSequence text) {
        return text == null ? "" : text.subSequence(0, Math.min(80, text.length())).toString();
    }
}
