package app.localbridge.relay;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Person;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.RingtoneManager;
import android.net.Uri;
import android.os.Build;
import android.os.SystemClock;
import android.os.Handler;
import android.os.Looper;
import android.telecom.Call;
import android.telecom.InCallService;
import android.telecom.TelecomManager;
import android.telecom.VideoProfile;
import android.telephony.TelephonyManager;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.UUID;

/** Receives Telecom callbacks when the owner has selected Bridge as the default Phone app. */
public final class BridgeInCallService extends InCallService {
    private static final String INCOMING_CHANNEL = "bridge-incoming-calls";
    private static final String ONGOING_CHANNEL = "bridge-ongoing-calls";
    private static final int NOTIFICATION_ID = 302;
    static final String RELAY_CALL = "app.localbridge.relay.OUTGOING_REQUEST";
    private static BridgeInCallService current;
    private record PendingRelayCall(String request, String number, long deadline) { }
    private static PendingRelayCall pendingRelayCall;

    private final Handler main = new Handler(Looper.getMainLooper());
    private final LinkedHashMap<Call, String> calls = new LinkedHashMap<>();
    private final HashSet<Call> relayedOutgoing = new HashSet<>();
    private final HashMap<Call, Call.Callback> callbacks = new HashMap<>();
    private final HashMap<Call, Runnable> tones = new HashMap<>();
    private Runnable display;
    private String lastRung;

    record Entry(String id, String state, String number, String name, boolean canHold) {}

    static BridgeInCallService current() {
        return current;
    }

    static void expectRelayCall(String request, String number) {
        pendingRelayCall = new PendingRelayCall(request, number, SystemClock.elapsedRealtime() + 10_000);
    }

    static void cancelExpectedRelayCall(String request) {
        if (pendingRelayCall != null && pendingRelayCall.request().equals(request)) pendingRelayCall = null;
    }

    private static PendingRelayCall liveRelayRequest() {
        if (pendingRelayCall != null && SystemClock.elapsedRealtime() >= pendingRelayCall.deadline()) pendingRelayCall = null;
        return pendingRelayCall;
    }

    private void markRelayOrigin(Call call) {
        var pending = liveRelayRequest();
        if (pending == null) return;
        var details = call.getDetails();
        if (details.getCallDirection() != Call.Details.DIRECTION_OUTGOING || isPrivateCall(details)) return;
        var origin = details.getIntentExtras();
        var nested = origin == null ? null : origin.getBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS);
        String token = origin == null ? null : origin.getString(RELAY_CALL);
        if (token == null && nested != null) token = nested.getString(RELAY_CALL);
        Uri handle = details.getHandle();
        String number = handle == null || !"tel".equals(handle.getScheme()) ? ""
                : android.telephony.PhoneNumberUtils.stripSeparators(handle.getSchemeSpecificPart());
        if (pending.request().equals(token) || (token == null && pending.number().equals(number))) {
            relayedOutgoing.add(call);
            pendingRelayCall = null;
        }
    }

    private boolean showLocally(Call call) {
        return !relayedOutgoing.contains(call) || !RelayService.hasAuthenticatedPeer();
    }

    List<Entry> localEntries() {
        if (!RelayService.hasAuthenticatedPeer()) return entries(false);
        var hidden = new HashSet<String>();
        for (Call call : relayedOutgoing) {
            String id = calls.get(call);
            if (id != null) hidden.add(id);
        }
        return entries(false).stream().filter(row -> !hidden.contains(row.id())).collect(java.util.stream.Collectors.toList());
    }

    void refreshLocalPresentation() {
        updateNotification();
        if (display != null) display.run();
    }

    @Override public void onCreate() {
        super.onCreate();
        current = this;
        var notifications = getSystemService(NotificationManager.class);
        if (notifications != null) {
            var incoming = new NotificationChannel(INCOMING_CHANNEL, "Incoming Bridge calls", NotificationManager.IMPORTANCE_HIGH);
            incoming.setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                    new AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build());
            incoming.enableVibration(true);
            notifications.createNotificationChannel(incoming);
            notifications.createNotificationChannel(new NotificationChannel(ONGOING_CHANNEL, "Bridge calls",
                    NotificationManager.IMPORTANCE_LOW));
        }
    }

    @Override public void onCallAdded(Call call) {
        super.onCallAdded(call);
        var callback = new Call.Callback() {
            @Override public void onStateChanged(Call target, int state) { changed(); }
            @Override public void onDetailsChanged(Call target, Call.Details details) { changed(); }
            @Override public void onChildrenChanged(Call target, List<Call> children) { changed(); }
        };
        calls.put(call, UUID.randomUUID().toString());
        callbacks.put(call, callback);
        call.registerCallback(callback, main);
        changed();
    }

    @Override public void onCallRemoved(Call call) {
        super.onCallRemoved(call);
        var callback = callbacks.remove(call);
        if (callback != null) call.unregisterCallback(callback);
        calls.remove(call);
        relayedOutgoing.remove(call);
        var tone = tones.remove(call);
        if (tone != null) main.removeCallbacks(tone);
        changed();
    }

    @Override public void onBringToForeground(boolean showDialpad) {
        for (Call call : calls.keySet()) markRelayOrigin(call);
        if (RelayService.hasAuthenticatedPeer()
                && (liveRelayRequest() != null || !relayedOutgoing.isEmpty())
                && calls.keySet().stream().noneMatch(this::showLocally)) return;
        var intent = new Intent(this, BridgeDialerActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        if (showDialpad) intent.putExtra("showDialpad", true);
        startActivity(intent);
    }

    @Override public void onDestroy() {
        for (var entry : callbacks.entrySet()) entry.getKey().unregisterCallback(entry.getValue());
        callbacks.clear();
        calls.clear();
        relayedOutgoing.clear();
        if (current == this) current = null;
        changed();
        main.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    void observe(Runnable callback) {
        display = callback;
    }

    void removeObserver(Runnable callback) {
        if (display == callback) display = null;
    }

    private void changed() {
        for (Call call : calls.keySet()) markRelayOrigin(call);
        RelayService.phoneCallsChanged(this);
        refreshLocalPresentation();
    }

    List<Entry> entries(boolean remote) {
        List<Entry> result = new ArrayList<>();
        for (var row : calls.entrySet()) {
            Call call = row.getKey();
            var details = call.getDetails();
            String state = stateOf(details.getState());
            if (state == null || call.getParent() != null || (remote && isPrivateCall(details))) continue;
            boolean canHold = details.can(Call.Details.CAPABILITY_HOLD);
            String number = details.getHandlePresentation() == TelecomManager.PRESENTATION_ALLOWED && details.getHandle() != null
                    ? details.getHandle().getSchemeSpecificPart() : "";
            String name = details.getCallerDisplayNamePresentation() == TelecomManager.PRESENTATION_ALLOWED
                    ? details.getCallerDisplayName() : "";
            result.add(new Entry(row.getValue(), state, limit(number, 80), limit(name, 150), canHold));
            if (remote && result.size() >= 8) break;
        }
        return result;
    }

    boolean control(String id, String action, String digit, boolean remote) {
        Call call = null;
        for (var entry : calls.entrySet()) {
            if (entry.getValue().equals(id)) {
                call = entry.getKey();
                break;
            }
        }
        if (call == null || call.getParent() != null) return false;
        var details = call.getDetails();
        if (remote && isPrivateCall(details)) return false;
        int state = details.getState();
        try {
            switch (action) {
                case "answer" -> {
                    if (state != Call.STATE_RINGING && state != Call.STATE_SIMULATED_RINGING) return false;
                    call.answer(VideoProfile.STATE_AUDIO_ONLY);
                }
                case "hangup" -> {
                    if (state == Call.STATE_DISCONNECTED || state == Call.STATE_DISCONNECTING) return false;
                    if (state == Call.STATE_RINGING || state == Call.STATE_SIMULATED_RINGING) call.reject(false, null);
                    else call.disconnect();
                }
                case "hold" -> {
                    if (state != Call.STATE_ACTIVE || !details.can(Call.Details.CAPABILITY_HOLD)) return false;
                    call.hold();
                }
                case "resume" -> {
                    if (state != Call.STATE_HOLDING || !details.can(Call.Details.CAPABILITY_HOLD)) return false;
                    call.unhold();
                }
                case "dtmf" -> {
                    if (state != Call.STATE_ACTIVE || digit == null || !digit.matches("[0-9*#]")) return false;
                    var target = call;
                    var previous = tones.remove(target);
                    if (previous != null) {
                        main.removeCallbacks(previous);
                        target.stopDtmfTone();
                    }
                    target.playDtmfTone(digit.charAt(0));
                    Runnable stop = () -> {
                        tones.remove(target);
                        target.stopDtmfTone();
                    };
                    tones.put(target, stop);
                    main.postDelayed(stop, 150);
                }
                default -> { return false; }
            }
            return true;
        } catch (RuntimeException error) {
            return false;
        }
    }

    private boolean isPrivateCall(Call.Details details) {
        if (details.hasProperty(Call.Details.PROPERTY_EMERGENCY_CALLBACK_MODE)
                || details.hasProperty(Call.Details.PROPERTY_SELF_MANAGED)) return true;
        Uri handle = details.getHandle();
        if (handle == null || !"tel".equals(handle.getScheme())) return false;
        var telephony = getSystemService(TelephonyManager.class);
        try {
            return telephony != null && telephony.isEmergencyNumber(handle.getSchemeSpecificPart());
        } catch (RuntimeException error) {
            return true;
        }
    }

    private static String stateOf(int state) {
        return switch (state) {
            case Call.STATE_RINGING, Call.STATE_SIMULATED_RINGING -> "ringing";
            case Call.STATE_ACTIVE -> "active";
            case Call.STATE_HOLDING -> "held";
            case Call.STATE_NEW, Call.STATE_CONNECTING, Call.STATE_DIALING, Call.STATE_SELECT_PHONE_ACCOUNT,
                    Call.STATE_PULLING_CALL, Call.STATE_AUDIO_PROCESSING -> "dialing";
            default -> null;
        };
    }

    private static String limit(String value, int maximum) {
        return value == null ? "" : value.substring(0, Math.min(maximum, value.length()));
    }

    private void updateNotification() {
        var manager = getSystemService(NotificationManager.class);
        if (manager == null) return;
        var entries = localEntries();
        var ringing = entries.stream().filter(call -> call.state().equals("ringing")).findFirst().orElse(null);
        var focused = ringing;
        if (focused == null) focused = entries.stream().filter(call -> call.state().equals("active")).findFirst().orElse(null);
        if (focused == null && !entries.isEmpty()) focused = entries.get(0);
        if (focused == null) {
            lastRung = null;
            manager.cancel(NOTIFICATION_ID);
            return;
        }
        if (ringing == null && lastRung != null) manager.cancel(NOTIFICATION_ID);
        boolean firstRing = ringing != null && !ringing.id().equals(lastRung);
        lastRung = ringing == null ? null : ringing.id();
        try {
            var intent = new Intent(this, BridgeDialerActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP);
            var open = PendingIntent.getActivity(this, 20, intent, PendingIntent.FLAG_IMMUTABLE);
            String label = focused.name().isBlank() ? focused.number() : focused.name();
            var caller = new Person.Builder().setName(label.isBlank() ? "Phone call" : label).setImportant(true).build();
            var end = callButton(focused.id(), "hangup");
            var style = ringing != null
                    ? Notification.CallStyle.forIncomingCall(caller, end, callButton(focused.id(), "answer"))
                    : Notification.CallStyle.forOngoingCall(caller, end);
            var builder = new Notification.Builder(this, ringing == null ? ONGOING_CHANNEL : INCOMING_CHANNEL)
                    .setSmallIcon(android.R.drawable.sym_action_call).setStyle(style).setCategory(Notification.CATEGORY_CALL)
                    .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(!firstRing)
                    .setVisibility(Notification.VISIBILITY_PRIVATE);
            if (firstRing && (Build.VERSION.SDK_INT < 34 || manager.canUseFullScreenIntent())) {
                builder.setFullScreenIntent(open, true);
            }
            var notification = builder.build();
            if (ringing != null) notification.flags |= Notification.FLAG_INSISTENT;
            manager.notify(NOTIFICATION_ID, notification);
        } catch (RuntimeException error) {
            // The dialer still exposes the live call controls when notification settings hide alerts.
        }
    }

    private PendingIntent callButton(String id, String command) {
        var intent = new Intent(this, ActionReceiver.class).setAction(command)
                .setData(Uri.fromParts("bridge-call", id, null));
        return PendingIntent.getBroadcast(this, 0, intent, PendingIntent.FLAG_IMMUTABLE);
    }

    public static final class ActionReceiver extends BroadcastReceiver {
        @Override public void onReceive(Context context, Intent intent) {
            var service = current;
            Uri data = intent.getData();
            if (service != null && data != null && "bridge-call".equals(data.getScheme())) {
                service.control(data.getSchemeSpecificPart(), intent.getAction(), null, false);
            }
        }
    }

}
