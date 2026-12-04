package app.localbridge.relay;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelUuid;
import android.provider.ContactsContract.CommonDataKinds.Phone;
import android.telecom.TelecomManager;
import android.telephony.TelephonyCallback;
import android.telephony.TelephonyManager;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.util.ArrayDeque;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicReference;

@SuppressLint("MissingPermission")
public final class RelayService extends Service {
    static final String STOP = "app.localbridge.relay.STOP";
    private static final String CHANNEL = "bridge";
    private static final UUID SERVICE = UUID.fromString("fc8cbe53-dae4-4dae-a19a-5fe64d91c37e");
    private static final UUID WRITE = UUID.fromString("fc8cbe54-dae4-4dae-a19a-5fe64d91c37e");
    private static final UUID EVENTS = UUID.fromString("fc8cbe55-dae4-4dae-a19a-5fe64d91c37e");
    private static final UUID VOICE_WRITE = UUID.fromString("fc8cbe56-dae4-4dae-a19a-5fe64d91c37e");
    private static final UUID VOICE_EVENTS = UUID.fromString("fc8cbe57-dae4-4dae-a19a-5fe64d91c37e");
    private static final int VOICE_PACKET = VoiceWire.OVERHEAD + BluetoothVoiceCodec.FRAME_BYTES;
    private static final UUID CCC = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");

    private static volatile RelayService instance;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final FileRelay files = new FileRelay(this, handler, this::send);
    private final DeviceTools deviceTools = new DeviceTools(this, handler);
    private final ArrayDeque<byte[]> outgoing = new ArrayDeque<>();
    private final HashSet<String> sent = new HashSet<>();
    private BluetoothGattServer server;
    private BluetoothGattCharacteristic eventCharacteristic;
    private BluetoothGattCharacteristic voiceCharacteristic;
    private record VoiceFrame(RootCallAudio session, byte[] value) {}
    private final AtomicReference<VoiceFrame> latestVoice = new AtomicReference<>();
    private final AtomicBoolean voiceWake = new AtomicBoolean();
    private boolean voiceSubscribed;
    private boolean voiceInFlight;
    private int consecutiveVoice;
    private android.bluetooth.le.BluetoothLeAdvertiser advertiser;
    private BluetoothDevice peer;
    private Wire.Inbound inbound = new Wire.Inbound();
    private Wire wire;
    private String session;
    private long outSequence;
    private long inSequence;
    private int payloadSize = 20;
    private int chunkSize;
    private int cursor;
    private int transientSendFailures;
    private boolean subscribed;
    private volatile boolean authenticated;
    private TelephonyManager telephony;
    private CallWatcher calls;
    private boolean listeningForCalls;
    private android.telephony.PhoneStateListener callerID;
    private String incomingNumber;
    private String incomingName;
    private boolean callWaiting;
    private String ringingCall;
    private String pendingAnswer;
    private String activeCall;
    private List<BridgeInCallService.Entry> managedCalls = List.of();
    private final HashSet<String> alertedCalls = new HashSet<>();
    private record PendingPhoneAction(String request, String callId, String command) {}
    private PendingPhoneAction pendingPhoneAction;
    private RootCallAudio callAudio;
    private WirelessDebugAudio wirelessAudio;
    private String audioAttempt;
    private boolean sendingAudio;

    static void flushPending() {
        RelayService service = instance;
        if (service != null) service.handler.post(service::flush);
    }

    static void offerFile(Uri uri) {
        var relay = instance;
        if (relay != null && relay.filesAvailable()) relay.files.offerAndroid(uri);
    }

    static void acceptFile(boolean accept) {
        var relay = instance;
        if (relay == null) return;
        if (accept && relay.filesAvailable()) relay.files.acceptOnAndroid();
        if (!accept) relay.files.cancel("Android cancelled the transfer.", true);
    }

    static String fileStatus() {
        var relay = instance;
        return relay == null ? "Start the relay to transfer files." : relay.files.status();
    }

    static String incomingFile() {
        var relay = instance;
        return relay == null ? null : relay.files.incoming();
    }

    private boolean filesAvailable() {
        return authenticated && activeCall == null && ringingCall == null && managedCalls.isEmpty() && FileRelay.enabled(this);
    }

    static void setHotspot(boolean enabled) {
        var relay = instance;
        if (relay != null) relay.deviceTools.setHotspot(enabled, relay::publishDevice);
    }

    static String hotspotStatus() {
        var relay = instance;
        return relay == null ? "Start the relay to use a local hotspot." : relay.deviceTools.hotspotStatus();
    }

    static String wirelessAudioCommand() {
        var relay = instance;
        return relay == null || relay.wirelessAudio == null ? null : relay.wirelessAudio.command();
    }

    static boolean wirelessAudioReady() {
        var relay = instance;
        return relay != null && relay.wirelessAudio != null && relay.wirelessAudio.ready();
    }

    static void phoneCallsChanged(BridgeInCallService source) {
        var relay = instance;
        if (relay == null) return;
        if (relay.usesPhoneRole()) relay.refreshManagedCalls(source.entries(true));
        else if (!relay.managedCalls.isEmpty()) relay.refreshManagedCalls(List.of());
    }

    private boolean usesPhoneRole() {
        var roles = getSystemService(android.app.role.RoleManager.class);
        return roles != null && roles.isRoleHeld(android.app.role.RoleManager.ROLE_DIALER);
    }

    static boolean isRunning() {
        return instance != null;
    }

    static boolean hasAuthenticatedPeer() {
        var relay = instance;
        return relay != null && relay.authenticated;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int id) {
        if (intent != null && STOP.equals(intent.getAction())) {
            stopSelf();
            return START_NOT_STICKY;
        }
        if (!RelayState.preferences(this).getBoolean("running", false) || !canUseBluetooth()) {
            stopSelf();
            return START_NOT_STICKY;
        }
        if (instance == this) {
            reloadSettings();
            return START_STICKY;
        }
        startForeground(1, notification());
        var manager = getSystemService(BluetoothManager.class);
        var adapter = manager == null ? null : manager.getAdapter();
        if (adapter == null || !adapter.isEnabled() || adapter.getBluetoothLeAdvertiser() == null) {
            fail("This Android phone cannot advertise over Bluetooth. Check that Bluetooth is on.");
            return START_NOT_STICKY;
        }
        try {
            wire = new Wire(RelayState.pairingCode(this));
            advertiser = adapter.getBluetoothLeAdvertiser();
            server = manager.openGattServer(this, callbacks);
            if (server == null) {
                fail("Could not open the Bluetooth service.");
                return START_NOT_STICKY;
            }
            var write = new BluetoothGattCharacteristic(WRITE, BluetoothGattCharacteristic.PROPERTY_WRITE,
                    BluetoothGattCharacteristic.PERMISSION_WRITE);
            eventCharacteristic = new BluetoothGattCharacteristic(EVENTS, BluetoothGattCharacteristic.PROPERTY_INDICATE, 0);
            eventCharacteristic.addDescriptor(new BluetoothGattDescriptor(CCC,
                    BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
            var voiceWrite = new BluetoothGattCharacteristic(VOICE_WRITE,
                    BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE, BluetoothGattCharacteristic.PERMISSION_WRITE);
            voiceCharacteristic = new BluetoothGattCharacteristic(VOICE_EVENTS, BluetoothGattCharacteristic.PROPERTY_NOTIFY, 0);
            voiceCharacteristic.addDescriptor(new BluetoothGattDescriptor(CCC,
                    BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE));
            var service = new BluetoothGattService(SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY);
            service.addCharacteristic(write);
            service.addCharacteristic(eventCharacteristic);
            service.addCharacteristic(voiceWrite);
            service.addCharacteristic(voiceCharacteristic);
            if (!server.addService(service)) {
                fail("Could not publish the Bluetooth service.");
                return START_NOT_STICKY;
            }
            instance = this;
            RelayState.preferences(this).edit().remove("error").apply();
            telephony = getSystemService(TelephonyManager.class);
            reloadSettings();
            return START_STICKY;
        } catch (RuntimeException error) {
            fail("Bridge could not start with the current phone permissions or Bluetooth state.");
            return START_NOT_STICKY;
        }
    }

    static void settingsChanged() {
        var relay = instance;
        if (relay != null) relay.handler.post(() -> {
            if (instance == relay) relay.reloadSettings();
        });
    }

    private void reloadSettings() {
        var prefs = RelayState.preferences(this);
        if (prefs.getBoolean("wirelessAudio", false) && wirelessAudio == null) {
            try {
                wirelessAudio = new WirelessDebugAudio(this);
            } catch (java.io.IOException ignored) {
                // Root audio and Bluetooth remain available when this optional helper cannot start.
            }
        } else if (!prefs.getBoolean("wirelessAudio", false) && wirelessAudio != null) {
            wirelessAudio.close();
            wirelessAudio = null;
        }

        boolean watch = telephony != null
                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
        boolean showNumber = watch && History.canRead(this, "callerID", Manifest.permission.READ_CALL_LOG);
        if ((!watch || showNumber) && listeningForCalls) {
            telephony.unregisterTelephonyCallback(calls);
            listeningForCalls = false;
        }
        if ((!watch || !showNumber) && callerID != null) unregisterCallerID();
        try {
            if (showNumber && callerID == null) {
                registerCallerID();
            } else if (watch && !showNumber && !listeningForCalls && callerID == null) {
                calls = new CallWatcher();
                telephony.registerTelephonyCallback(getMainExecutor(), calls);
                listeningForCalls = true;
            }
        } catch (RuntimeException ignored) {
            // Telecom callbacks and SMS continue if a device rejects phone-state registration.
            callerID = null;
        }
        if (callAudio != null && !wantsAudio()) stopAudio("Android call audio was disabled.");
        if (authenticated) send("capabilities", capabilities());
        var phone = BridgeInCallService.current();
        if (phone != null && usesPhoneRole()) refreshManagedCalls(phone.entries(true));
        else publishCallState();
        publishDevice();
    }

    private JSONObject capabilities() {
        try {
            return new JSONObject().put("canAnswer", canAnswer()).put("canManageCalls", usesPhoneRole() && canAnswer())
                    .put("canSendSMS", canSendSms()).put("canFiles", FileRelay.enabled(this))
                    .put("canDial", canDial()).put("canRootAudio", wantsAudio())
                    .put("bluetoothAudio", true).put("opusAudio", OpusVoiceCodec.isAvailable());
        } catch (JSONException error) {
            throw new IllegalStateException(error);
        }
    }

    @SuppressWarnings("deprecation")
    private void registerCallerID() {
        callerID = new android.telephony.PhoneStateListener(getMainExecutor()) {
            @Override public void onCallStateChanged(int state, String phoneNumber) {
                handleCallState(state, phoneNumber);
            }
        };
        telephony.listen(callerID, android.telephony.PhoneStateListener.LISTEN_CALL_STATE);
    }

    @SuppressWarnings("deprecation")
    private void unregisterCallerID() {
        if (callerID != null) {
            telephony.listen(callerID, android.telephony.PhoneStateListener.LISTEN_NONE);
            callerID = null;
        }
    }

    private boolean canUseBluetooth() {
        return checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED;
    }

    private void fail(String message) {
        RelayState.preferences(this).edit().putString("error", message).putBoolean("running", false).apply();
        stopSelf();
    }

    private Notification notification() {
        var manager = getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel(CHANNEL, "Bridge relay", NotificationManager.IMPORTANCE_LOW));
        var open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle("Bridge is listening")
                .setContentText(sendingAudio ? "Cellular call audio is being shared with your paired iPhone."
                        : "Your paired iPhone can receive enabled updates.")
                .setContentIntent(open).setOngoing(true).build();
    }

    private final AdvertiseCallback advertising = new AdvertiseCallback() {
        @Override public void onStartFailure(int code) {
            fail("Bluetooth advertising failed (" + code + ").");
        }
    };

    private void advertise() {
        if (server == null) return;
        var settings = new AdvertiseSettings.Builder().setConnectable(true)
                .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY).build();
        var uuid = new ParcelUuid(SERVICE);
        var primary = new AdvertiseData.Builder().addServiceUuid(uuid).build();
        var response = new AdvertiseData.Builder().addServiceData(uuid, new byte[] {0x42, 0x01}).build();
        try {
            advertiser.startAdvertising(settings, primary, response, advertising);
        } catch (RuntimeException error) {
            fail("Bluetooth advertising could not start.");
        }
    }

    private final BluetoothGattServerCallback callbacks = new BluetoothGattServerCallback() {
        @Override public void onServiceAdded(int status, BluetoothGattService service) {
            handler.post(() -> {
                if (status == BluetoothGatt.GATT_SUCCESS) advertise();
                else fail("Could not register the Bluetooth service.");
            });
        }

        @Override public void onConnectionStateChange(BluetoothDevice device, int status, int state) {
            handler.post(() -> {
                if (server == null) return;
                if (state == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                    if (peer == null) {
                        peer = device;
                        handler.postDelayed(authTimeout, 25_000);
                    } else if (!peer.equals(device)) {
                        server.cancelConnection(device);
                    }
                } else if (device.equals(peer)) reset();
            });
        }

        @Override public void onMtuChanged(BluetoothDevice device, int mtu) {
            handler.post(() -> {
                if (device.equals(peer)) payloadSize = Math.max(20, Math.min(244, mtu - 3));
            });
        }

        @Override public void onDescriptorReadRequest(BluetoothDevice device, int request, int offset, BluetoothGattDescriptor descriptor) {
            handler.post(() -> {
                if (server == null) return;
                boolean valid = CCC.equals(descriptor.getUuid()) && offset == 0;
                boolean voice = VOICE_EVENTS.equals(descriptor.getCharacteristic().getUuid());
                byte[] value = BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE;
                if (device.equals(peer) && (voice ? voiceSubscribed : subscribed)) {
                    value = voice ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
                }
                server.sendResponse(device, request, valid ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_FAILURE, 0, valid ? value : null);
            });
        }

        @Override public void onDescriptorWriteRequest(BluetoothDevice device, int request, BluetoothGattDescriptor descriptor,
                                                       boolean prepared, boolean response, int offset, byte[] value) {
            handler.post(() -> {
                if (server == null) return;
                boolean voice = VOICE_EVENTS.equals(descriptor.getCharacteristic().getUuid());
                boolean enable = Arrays.equals(value, voice
                        ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE);
                boolean disable = Arrays.equals(value, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE);
                boolean valid = device.equals(peer) && CCC.equals(descriptor.getUuid()) && !prepared && offset == 0 && (enable || disable);
                if (response) server.sendResponse(device, request, valid ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_FAILURE, 0, null);
                if (!valid) return;
                if (voice) {
                    voiceSubscribed = enable;
                    if (!enable && callAudio != null && callAudio.usesBluetooth()) stopAudio("Bluetooth audio was unsubscribed.");
                    return;
                }
                if (enable && !subscribed) {
                    subscribed = true;
                    session = UUID.randomUUID().toString();
                    send("hello", new JSONObject());
                } else if (disable && subscribed) {
                    disconnect();
                }
            });
        }

        @Override public void onCharacteristicWriteRequest(BluetoothDevice device, int request, BluetoothGattCharacteristic characteristic,
                                                           boolean prepared, boolean response, int offset, byte[] value) {
            handler.post(() -> {
                if (server == null) return;
                boolean voice = VOICE_WRITE.equals(characteristic.getUuid());
                if (voice) {
                    boolean validVoice = device.equals(peer) && authenticated && voiceSubscribed && !prepared && offset == 0
                            && callAudio != null && callAudio.usesBluetooth() && value.length <= VOICE_PACKET;
                    if (response) server.sendResponse(device, request, validVoice ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_FAILURE, 0, null);
                    if (validVoice) callAudio.receiveBluetooth(value);
                    return;
                }
                boolean valid = device.equals(peer) && subscribed && WRITE.equals(characteristic.getUuid()) && !prepared && offset == 0;
                if (response) server.sendResponse(device, request, valid ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_FAILURE, 0, null);
                if (!valid) return;
                try {
                    byte[] packet = inbound.add(value);
                    if (packet != null) receive(wire.open(packet));
                } catch (Exception error) {
                    disconnect();
                }
            });
        }

        @Override public void onNotificationSent(BluetoothDevice device, int status) {
            handler.post(() -> {
                if (!device.equals(peer)) return;
                if (voiceInFlight) {
                    voiceInFlight = false;
                    transmit();
                    return;
                }
                if (chunkSize == 0 || outgoing.isEmpty()) return;
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    disconnect();
                    return;
                }
                cursor += chunkSize;
                chunkSize = 0;
                transientSendFailures = 0;
                if (cursor == outgoing.peekFirst().length) {
                    outgoing.removeFirst();
                    cursor = 0;
                }
                transmit();
            });
        }
    };

    private final Runnable authTimeout = () -> {
        if (!authenticated) disconnect();
    };

    private void receive(JSONObject message) throws JSONException {
        long sequence = message.getLong("seq");
        if (!session.equals(message.getString("session")) || sequence != inSequence + 1) {
            disconnect();
            return;
        }
        inSequence = sequence;
        String kind = message.getString("kind");
        if (!authenticated) {
            String challenge = message.optString("challenge");
            if (!"auth".equals(kind) || !challenge.matches("[0-9a-fA-F-]{36}")) {
                disconnect();
                return;
            }
            authenticated = true;
            handler.removeCallbacks(authTimeout);
            send("ready", capabilities().put("challenge", challenge));
            publishCallState();
            publishDevice();
            handler.postDelayed(deviceUpdates, 60_000);
            flush();
            return;
        }
        if ("ack".equals(kind)) RelayState.acknowledge(this, message.getString("id"));
        if ("file_offer".equals(kind)) {
            if (filesAvailable()) {
                try {
                    files.offerFromIPhone(message);
                } catch (IllegalArgumentException error) {
                    return;
                }
            } else {
                send("file_status", new JSONObject().put("fileId", message.optString("fileId"))
                        .put("body", "File transfers are unavailable on Android during a call or while disabled."));
            }
        }
        if ("file_accept".equals(kind) && filesAvailable()) files.acceptFromIPhone(message.optString("fileId"));
        if ("hotspot_stop".equals(kind)) deviceTools.setHotspot(false, this::publishDevice);
        if ("file_cancel".equals(kind)) files.cancelFromIPhone(message.optString("fileId"));
        if ("device_status".equals(kind)) publishDevice();
        if ("contacts".equals(kind)) sendContacts();
        if ("contact_photo".equals(kind)) sendContactPhoto(message.optString("number"));
        if ("history".equals(kind)) sendHistory();
        String callId = message.optString("callId");
        String attempt = message.optString("audioID", null);
        if ("audio_start".equals(kind)) startAudio(callId, message.optString("audioTransport", "wifi"),
                "opus".equals(message.optString("audioCodec")), attempt);
        if ("audio_stop".equals(kind) && callId.equals(activeCall) && java.util.Objects.equals(audioAttempt, attempt)) {
            stopAudio("iPhone audio ended.");
        }
        if ("dtmf".equals(kind)) {
            var phone = BridgeInCallService.current();
            if (phone != null && usesPhoneRole() && canAnswer()) phone.control(callId, kind, message.optString("body"), true);
            return;
        }
        if (switch (kind) {
            case "hold", "resume", "answer", "send_sms", "dial", "hangup", "ussd", "find_phone", "quick_reply" -> true;
            default -> false;
        }) {
            String request = message.getString("request");
            if (!request.matches("[0-9a-fA-F-]{36}")) return;
            switch (kind) {
                case "hold", "resume" -> controlPhoneCall(request, callId, kind);
                case "answer" -> {
                    if (usesPhoneRole()) controlPhoneCall(request, callId, kind);
                    else answer(request, callId);
                }
                case "dial" -> dial(request, message.optString("number"), message.optString("account"));
                case "hangup" -> {
                    if (usesPhoneRole()) controlPhoneCall(request, callId, kind);
                    else hangup(request, callId);
                }
                case "quick_reply" -> quickReply(request, callId, message.optString("body"),
                        message.optInt("subscription", -1));
                case "ussd" -> deviceTools.ussd(request, message.optString("body"), message.optInt("subscription", -1));
                case "find_phone" -> RelayState.result(this, request, deviceTools.ring()
                        ? "Android started ringing." : "Enable Find this Android phone in Bridge on Android.");
                case "send_sms" -> {
                    if (canSendSms()) {
                        SmsSentReceiver.send(this, request, message.optString("number"), message.optString("body"),
                                message.optInt("subscription", -1));
                    } else {
                        RelayState.result(this, request, "Allow SMS sending in Bridge on Android.");
                    }
                }
            }
        }
    }

    private final Runnable deviceUpdates = new Runnable() {
        @Override public void run() {
            if (!authenticated) return;
            publishDevice();
            handler.postDelayed(this, 60_000);
        }
    };

    private void publishDevice() {
        if (!authenticated) return;
        try {
            send("device", deviceTools.snapshot(canDial(), canSendSms()));
        } catch (JSONException ignored) {
            // Device values will be requested again on the next refresh.
        }
    }

    private boolean canAnswer() {
        return RelayState.preferences(this).getBoolean("answer", false)
                && (usesPhoneRole() || (checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED));
    }

    private boolean canSendSms() {
        return RelayState.preferences(this).getBoolean("sendSms", false)
                && checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED;
    }

    private void publishCallState() {
        if (!authenticated) return;
        try {
            var state = new JSONObject().put("callId", ringingCall).put("activeCall", activeCall)
                    .put("callWaiting", callWaiting)
                    .put("number", incomingNumber).put("name", incomingName)
                    .put("callAlerts", RelayState.preferences(this).getBoolean("calls", true));
            if (usesPhoneRole() && canAnswer()) {
                var entries = new JSONArray();
                boolean shareCaller = History.canRead(this, "callerID", Manifest.permission.READ_CALL_LOG);
                for (var call : managedCalls) {
                    entries.put(new JSONObject().put("id", call.id()).put("state", call.state())
                            .put("number", shareCaller ? call.number() : "").put("name", shareCaller ? call.name() : "")
                            .put("canHold", call.canHold()));
                }
                state.put("phoneCalls", entries);
            }
            send("call_state", state);
        } catch (JSONException ignored) {
            // The ringing identifier is created locally.
        }
    }

    private boolean canDial() {
        return RelayState.preferences(this).getBoolean("dial", false)
                && checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED;
    }

    private boolean wantsAudio() {
        return (rootAudioEnabled() || wirelessAudio != null)
                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
    }

    private boolean rootAudioEnabled() {
        var prefs = RelayState.preferences(this);
        return prefs.getBoolean("rootAudio", false) && prefs.getBoolean("rootVerified", false);
    }

    private void dial(String request, String number, String account) {
        if (!canDial()) {
            RelayState.result(this, request, "Allow calling in Bridge on Android.");
            return;
        }
        if (!number.matches("\\+?[0-9]{3,20}")) {
            RelayState.result(this, request, "Enter a valid phone number.");
            return;
        }
        try {
            var telecom = getSystemService(TelecomManager.class);
            if (telephony == null || telecom == null || telephony.isEmergencyNumber(number)) {
                RelayState.result(this, request, "Place this call directly on Android.");
                return;
            }
            if (activeCall != null || ringingCall != null || managedCalls.stream().anyMatch(call -> "dialing".equals(call.state()))) {
                RelayState.result(this, request, "There is already a call on Android.");
                return;
            }
            var options = new android.os.Bundle();
            if (!account.isEmpty()) {
                var handle = deviceTools.phoneAccount(account);
                if (handle == null || !telecom.getCallCapablePhoneAccounts().contains(handle)) {
                    RelayState.result(this, request, "The selected Android SIM is no longer available.");
                    return;
                }
                options.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, handle);
            } else if (usesPhoneRole()
                    && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
                var defaultLine = telecom.getDefaultOutgoingPhoneAccount("tel");
                if (defaultLine == null) {
                    var lines = telecom.getCallCapablePhoneAccounts().stream().filter(handle -> {
                        var phoneAccount = telecom.getPhoneAccount(handle);
                        return phoneAccount != null && phoneAccount.hasCapabilities(android.telecom.PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION);
                    }).collect(java.util.stream.Collectors.toList());
                    if (lines.size() > 1) {
                        RelayState.result(this, request, "Choose the Android SIM from the iPhone keypad first.");
                        return;
                    }
                    if (lines.size() == 1) defaultLine = lines.get(0);
                }
                if (defaultLine != null) options.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, defaultLine);
            }
            if (usesPhoneRole()) {
                var origin = new android.os.Bundle();
                origin.putString(BridgeInCallService.RELAY_CALL, request);
                options.putBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS, origin);
                BridgeInCallService.expectRelayCall(request, number);
            }
            telecom.placeCall(Uri.fromParts("tel", number, null), options);
            RelayState.result(this, request, "Android received the request to dial.");
        } catch (RuntimeException error) {
            BridgeInCallService.cancelExpectedRelayCall(request);
            RelayState.result(this, request, "Android could not place the call.");
        }
    }

    @SuppressWarnings("deprecation")
    private void quickReply(String request, String callId, String body, int subscription) {
        if (!canAnswer() || !canSendSms() || (callWaiting && !usesPhoneRole()) || !callId.equals(ringingCall) || incomingNumber == null
                || !incomingNumber.matches("\\+?[0-9]{3,20}") || body.isBlank() || body.length() > 900) {
            RelayState.result(this, request, "That call doesn’t have a usable SMS number, or SMS sending is disabled.");
            return;
        }
        try {
            var telecom = getSystemService(TelecomManager.class);
            String number = incomingNumber;
            if (subscription >= 0 && !DeviceTools.activeSIM(this, subscription)) {
                RelayState.result(this, request, "The selected SMS SIM is no longer available.");
                return;
            }
            var phone = BridgeInCallService.current();
            boolean declined = usesPhoneRole() ? phone != null && phone.control(callId, "hangup", null, true)
                    : telecom != null && telecom.endCall();
            if (!declined) {
                RelayState.result(this, request, "Android couldn’t decline the call.");
                return;
            }
            SmsSentReceiver.send(this, request, number, body, subscription);
        } catch (RuntimeException error) {
            RelayState.result(this, request, "Android couldn’t reply to the call.");
        }
    }

    @SuppressWarnings("deprecation")
    private void hangup(String request, String callId) {
        String current = ringingCall != null ? ringingCall : activeCall;
        if (!canAnswer() || callWaiting || current == null || !current.equals(callId)) {
            RelayState.result(this, request, "That Android call isn’t available to end.");
            return;
        }
        try {
            var telecom = getSystemService(TelecomManager.class);
            RelayState.result(this, request, telecom != null && telecom.endCall()
                    ? "The Android call ended." : "Android could not end the call.");
        } catch (RuntimeException error) {
            RelayState.result(this, request, "Android could not end the call.");
        }
    }

    private void startAudio(String callId, String transport, boolean requestedOpus, String attempt) {
        if (attempt != null && !attempt.matches("[0-9a-fA-F-]{36}")) return;
        if (!wantsAudio() || activeCall == null || !activeCall.equals(callId)) {
            audioState("Enable call audio on Android and connect an active call first.", false, true, attempt);
            return;
        }
        if (!"bluetooth".equals(transport) && !"wifi".equals(transport)) {
            audioState("This audio connection is unsupported.", false, true, attempt);
            return;
        }
        if (callAudio != null) return;
        boolean bluetooth = "bluetooth".equals(transport);
        boolean preferOpus = requestedOpus && OpusVoiceCodec.isAvailable();
        if (!rootAudioEnabled() && !wirelessAudioReady()) {
            audioState("Start the Wireless debugging helper from Bridge on Android.", false, true, attempt);
            return;
        }
        if (bluetooth && (!voiceSubscribed || payloadSize < RootCallAudio.packetSize(preferOpus))) {
            audioState("The Bluetooth audio channel is unavailable on this link. Reconnect or choose Wi-Fi.", false, true, attempt);
            return;
        }
        try {
            audioAttempt = attempt;
            callAudio = new RootCallAudio(this, bluetooth ? this::queueVoice : null, preferOpus, (session, status, running, ended) -> handler.post(() -> {
                if (callAudio != session) return;
                if (ended) {
                    callAudio = null;
                    audioAttempt = null;
                }
                audioState(status, running, ended, attempt);
            }));
            callAudio.useWirelessDebugging(wirelessAudio, rootAudioEnabled());
            if (bluetooth && payloadSize < callAudio.bluetoothPacketSize()) {
                stopAudio("This Bluetooth link cannot carry the fallback codec. Reconnect or choose Wi-Fi.");
                return;
            }
            send("audio_offer", callAudio.offer().put("activeCall", callId).put("audioID", attempt));
            if (callAudio != null) callAudio.start();
        } catch (Exception error) {
            if (callAudio != null) callAudio.finish("Couldn’t start call audio.");
            callAudio = null;
            audioAttempt = null;
            audioState(bluetooth ? "Couldn’t start Bluetooth audio."
                    : "Connect both phones to the same Wi-Fi or Android hotspot.", false, true, attempt);
        }
    }

    private void audioState(String status, boolean running, boolean ended, String attempt) {
        if (sendingAudio != running) {
            sendingAudio = running;
            getSystemService(NotificationManager.class).notify(1, notification());
        }
        if (!authenticated) return;
        try {
            send("audio_state", new JSONObject().put("body", status).put("audioRunning", running)
                    .put("audioEnded", ended).put("audioID", attempt));
        } catch (JSONException ignored) {
            // Audio state fields are generated locally.
        }
    }

    private void stopAudio(String status) {
        if (callAudio == null) return;
        var session = callAudio;
        String attempt = audioAttempt;
        callAudio = null;
        audioAttempt = null;
        session.finish(status);
        audioState(status, false, true, attempt);
    }

    @SuppressWarnings("deprecation")
    private void answer(String request, String callId) {
        if (!canAnswer()) {
            RelayState.result(this, request, "Allow answering calls in Bridge on Android.");
            return;
        }
        if (callWaiting || ringingCall == null || !ringingCall.equals(callId) || pendingAnswer != null) {
            RelayState.result(this, request, "That call is no longer available to answer.");
            return;
        }
        try {
            var telecom = getSystemService(TelecomManager.class);
            if (telecom == null || telephony == null
                    || telephony.getCallStateForSubscription() != TelephonyManager.CALL_STATE_RINGING) {
                completeAnswer(request, "The Android phone is no longer ringing.");
                return;
            }
            pendingAnswer = request;
            telecom.acceptRingingCall();
            handler.postDelayed(() -> {
                if (request.equals(pendingAnswer)) completeAnswer(request, "Android did not confirm the answer.");
            }, 8000);
        } catch (RuntimeException error) {
            completeAnswer(request, "Android could not answer the call.");
        }
    }

    private void completeAnswer(String request, String status) {
        pendingAnswer = null;
        RelayState.result(this, request, status);
    }

    private void sendHistory() throws JSONException {
        if (!History.canRead(this, "callHistory", Manifest.permission.READ_CALL_LOG)
                && !History.canRead(this, "smsHistory", Manifest.permission.READ_SMS)) {
            send("notice", new JSONObject().put("request", "history").put("body", "Enable history and allow access in Bridge on Android."));
            return;
        }
        JSONArray rows;
        try {
            rows = History.recent(this);
        } catch (RuntimeException error) {
            send("notice", new JSONObject().put("request", "history").put("body", "Android could not read its call or SMS history."));
            return;
        }
        if (outgoing.size() + rows.length() + 2 >= 420) {
            send("notice", new JSONObject().put("request", "history").put("body", "The relay is busy. Try history sync again."));
            return;
        }
        send("history_start", new JSONObject());
        for (int i = 0; i < rows.length(); i++) send("history_row", rows.getJSONObject(i));
        send("history_end", new JSONObject());
    }

    private void sendContactPhoto(String number) throws JSONException {
        if (!History.canRead(this, "contacts", Manifest.permission.READ_CONTACTS)
                || !number.matches("\\+?[0-9]{3,20}")) return;
        var lookup = android.provider.ContactsContract.PhoneLookup.CONTENT_FILTER_URI;
        var uri = Uri.withAppendedPath(lookup, Uri.encode(number));
        var response = new JSONObject().put("number", number);
        try (var rows = getContentResolver().query(uri, new String[] {
                android.provider.ContactsContract.PhoneLookup.PHOTO_THUMBNAIL_URI}, null, null, null)) {
            if (rows != null && rows.moveToFirst() && !rows.isNull(0)) {
                var thumbnail = Uri.parse(rows.getString(0));
                if ("content".equals(thumbnail.getScheme())) {
                    try (var stream = getContentResolver().openInputStream(thumbnail)) {
                        if (stream != null) {
                            var data = stream.readNBytes(4001);
                            if (data.length <= 4000 && data.length > 0) {
                                response.put("photo", android.util.Base64.encodeToString(data, android.util.Base64.NO_WRAP));
                            } else {
                                var bitmap = android.graphics.BitmapFactory.decodeStream(
                                        new java.io.SequenceInputStream(new java.io.ByteArrayInputStream(data), stream));
                                if (bitmap != null) {
                                    var square = android.graphics.Bitmap.createScaledBitmap(bitmap, 64, 64, true);
                                    var bytes = new java.io.ByteArrayOutputStream();
                                    if (square.compress(android.graphics.Bitmap.CompressFormat.JPEG, 60, bytes) && bytes.size() <= 4000) {
                                        response.put("photo", android.util.Base64.encodeToString(bytes.toByteArray(), android.util.Base64.NO_WRAP));
                                    }
                                    if (square != bitmap) square.recycle();
                                    bitmap.recycle();
                                }
                            }
                        }
                    }
                }
            }
        } catch (java.io.IOException | RuntimeException ignored) {
            // A photo can be unavailable even when its contact is accessible.
        }
        send("contact_photo", response);
    }

    private void sendContacts() throws JSONException {
        if (!RelayState.preferences(this).getBoolean("contacts", false)
                || checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            send("notice", new JSONObject().put("request", "contacts").put("body", "Contact sync is disabled on Android."));
            return;
        }
        // Assemble the bounded snapshot before replacing the iPhone’s current contacts.
        JSONArray contacts = new JSONArray();
        try (var rows = getContentResolver().query(Phone.CONTENT_URI,
                new String[] {Phone.DISPLAY_NAME, Phone.NUMBER}, null, null, Phone.DISPLAY_NAME + " ASC")) {
            while (rows != null && rows.moveToNext() && contacts.length() < 300) {
                String name = rows.getString(0);
                String number = rows.getString(1);
                if (number != null && !number.isBlank()) {
                    contacts.put(new JSONObject().put("name", limit(name == null ? "" : name, 150))
                            .put("number", limit(number, 64)));
                }
            }
        } catch (SecurityException error) {
            send("notice", new JSONObject().put("request", "contacts").put("body", "Android no longer allows access to contacts."));
            return;
        }
        if (outgoing.size() + contacts.length() + 2 >= 420) {
            send("notice", new JSONObject().put("request", "contacts").put("body", "Relay is busy. Try contact sync again."));
            return;
        }
        send("contacts_start", new JSONObject());
        for (int i = 0; i < contacts.length(); i++) send("contact", contacts.getJSONObject(i));
        send("contacts_end", new JSONObject());
    }

    private static String limit(String value, int count) {
        return value.substring(0, Math.min(value.length(), count));
    }

    private void send(String kind, JSONObject data) {
        if (!subscribed || outgoing.size() >= 420) return;
        try {
            data.put("kind", kind).put("session", session).put("seq", outSequence + 1);
            outgoing.addLast(wire.seal(data));
            outSequence++;
            transmit();
        } catch (Exception error) {
            disconnect();
        }
    }

    private void flush() {
        if (!authenticated) return;
        var events = RelayState.pending(this);
        for (int i = 0; authenticated && i < events.length() && outgoing.size() < 420; i++) {
            JSONObject event = events.optJSONObject(i);
            if (event != null && sent.add(event.optString("id"))) send(event.optString("kind"), event);
        }
    }

    private void queueVoice(RootCallAudio session, byte[] packet) {
        // Coalesce on the sending thread so a busy GATT link never accumulates stale audio.
        var next = new VoiceFrame(session, packet);
        latestVoice.accumulateAndGet(next, (pending, frame) -> {
            if (pending != null && pending.session() == session && pending.value()[0] == VoiceWire.HELLO
                    && frame.value()[0] == VoiceWire.PCM) return pending;
            return frame;
        });
        if (voiceWake.compareAndSet(false, true)) handler.post(() -> {
            voiceWake.set(false);
            transmit();
        });
    }

    private void transmit() {
        if (server == null || peer == null || chunkSize != 0 || voiceInFlight) return;
        if (voiceSubscribed && (outgoing.isEmpty() || consecutiveVoice < 2)) {
            var voice = latestVoice.getAndSet(null);
            if (voice != null && callAudio == voice.session() && voice.value().length <= payloadSize) {
                int status = server.notifyCharacteristicChanged(peer, voiceCharacteristic, false, voice.value());
                if (status == BluetoothStatusCodes.SUCCESS) {
                    voiceInFlight = true;
                    consecutiveVoice = Math.min(2, consecutiveVoice + 1);
                    return;
                }
            }
        }
        if (outgoing.isEmpty()) return;
        consecutiveVoice = 0;
        byte[] packet = outgoing.peekFirst();
        int end = Math.min(packet.length, cursor + payloadSize);
        byte[] chunk = Arrays.copyOfRange(packet, cursor, end);
        chunkSize = chunk.length;
        int status = server.notifyCharacteristicChanged(peer, eventCharacteristic, true, chunk);
        if (status != BluetoothStatusCodes.SUCCESS) {
            chunkSize = 0;
            if (status == BluetoothStatusCodes.ERROR_GATT_WRITE_REQUEST_BUSY && ++transientSendFailures <= 5) {
                handler.postDelayed(this::transmit, 35);
            } else {
                disconnect();
            }
        }
    }

    private void disconnect() {
        BluetoothDevice device = peer;
        reset();
        if (server != null && device != null) server.cancelConnection(device);
    }

    private void reset() {
        authenticated = false;
        var phone = BridgeInCallService.current();
        if (phone != null) phone.refreshLocalPresentation();
        files.cancel("iPhone disconnected. File transfer stopped.", false);
        handler.removeCallbacks(deviceUpdates);
        deviceTools.stopRinging();
        stopAudio("Bluetooth disconnected. Use Android for audio.");
        handler.removeCallbacks(authTimeout);
        peer = null;
        session = null;
        subscribed = false;
        voiceSubscribed = false;
        voiceInFlight = false;
        consecutiveVoice = 0;
        latestVoice.set(null);
        outSequence = 0;
        inSequence = 0;
        payloadSize = 20;
        cursor = 0;
        chunkSize = 0;
        transientSendFailures = 0;
        inbound = new Wire.Inbound();
        sent.clear();
        outgoing.clear();
    }

    @Override public void onDestroy() {
        if (instance == this) instance = null;
        if (listeningForCalls) telephony.unregisterTelephonyCallback(calls);
        unregisterCallerID();
        stopAudio("Android relay stopped.");
        if (wirelessAudio != null) wirelessAudio.close();
        deviceTools.setHotspot(false, () -> {});
        deviceTools.stopRinging();
        if (canUseBluetooth()) {
            if (advertiser != null) advertiser.stopAdvertising(advertising);
            disconnect();
            if (server != null) server.close();
        }
        server = null;
        handler.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) { return null; }

    private final class CallWatcher extends TelephonyCallback implements TelephonyCallback.CallStateListener {
        @Override public void onCallStateChanged(int state) { handleCallState(state, ""); }
    }

    private String contactName(String number) {
        if (number.isEmpty() || !History.canRead(this, "contacts", Manifest.permission.READ_CONTACTS)) return null;
        var lookup = android.provider.ContactsContract.PhoneLookup.CONTENT_FILTER_URI;
        var uri = Uri.withAppendedPath(lookup, Uri.encode(number));
        try (var rows = getContentResolver().query(uri, new String[] {Phone.DISPLAY_NAME}, null, null, null)) {
            if (rows == null || !rows.moveToFirst() || rows.isNull(0)) return null;
            return limit(rows.getString(0), 150);
        } catch (RuntimeException ignored) {
            return null;
        }
    }

    private void refreshManagedCalls(List<BridgeInCallService.Entry> entries) {
        managedCalls = entries;
        if (!entries.isEmpty()) files.stopForCall();
        var ringing = entries.stream().filter(call -> "ringing".equals(call.state())).findFirst().orElse(null);
        var active = entries.stream().filter(call -> "active".equals(call.state())).findFirst().orElse(null);
        ringingCall = ringing == null ? null : ringing.id();
        callWaiting = ringing != null && (active != null || entries.stream().anyMatch(call -> "held".equals(call.state())));
        String next = active == null ? null : active.id();
        boolean changed = !Objects.equals(next, activeCall);
        activeCall = next;
        if (changed) stopAudio("The active Android call changed.");
        boolean shareCaller = History.canRead(this, "callerID", Manifest.permission.READ_CALL_LOG);
        incomingNumber = ringing == null || !shareCaller ? null : ringing.number();
        incomingName = ringing == null || !shareCaller ? null : ringing.name();
        if (shareCaller && ringing != null && incomingName.isEmpty()) incomingName = contactName(incomingNumber);
        publishCallState();
        confirmPhoneAction();
        var live = new HashSet<String>();
        for (var entry : entries) live.add(entry.id());
        alertedCalls.retainAll(live);
        if (ringing != null && alertedCalls.add(ringing.id()) && RelayState.preferences(this).getBoolean("calls", true)) {
            try {
                RelayState.record(this, RelayState.event("call", incomingNumber == null ? "" : incomingNumber,
                        callWaiting ? "Waiting call on Android" : "Incoming call on Android").put("id", ringing.id()));
                flush();
            } catch (JSONException ignored) {
                // The call remains available in the current state.
            }
        }
    }

    private void controlPhoneCall(String request, String callId, String command) {
        var phone = BridgeInCallService.current();
        if (pendingPhoneAction != null || !usesPhoneRole() || !canAnswer() || phone == null) {
            RelayState.result(this, request, "Enable call controls and make Bridge the default Phone app on Android.");
            return;
        }
        var action = new PendingPhoneAction(request, callId, command);
        pendingPhoneAction = action;
        if (!phone.control(callId, command, null, true)) {
            pendingPhoneAction = null;
            RelayState.result(this, request, "Android cannot perform this action on the selected call.");
            return;
        }
        handler.postDelayed(() -> {
            if (pendingPhoneAction != action) return;
            pendingPhoneAction = null;
            RelayState.result(this, request, "Android did not confirm the call action.");
        }, 6500);
    }

    private void confirmPhoneAction() {
        var action = pendingPhoneAction;
        if (action == null) return;
        String current = managedCalls.stream().filter(call -> action.callId().equals(call.id()))
                .map(BridgeInCallService.Entry::state).findFirst().orElse("");
        String expected = switch (action.command()) {
            case "answer", "resume" -> "active";
            case "hold" -> "held";
            case "hangup" -> "";
            default -> null;
        };
        if (!current.equals(expected) && !current.isEmpty()) return;
        pendingPhoneAction = null;
        boolean confirmed = current.equals(expected);
        RelayState.result(this, action.request(), confirmed,
                confirmed ? "Android confirmed the call action." : "The Android call ended before the action completed.");
    }

    private int previousCallState = TelephonyManager.CALL_STATE_IDLE;

    private void handleCallState(int state, String number) {
        if (usesPhoneRole()) {
            if (state != TelephonyManager.CALL_STATE_IDLE) files.stopForCall();
            return;
        }
        if (!managedCalls.isEmpty()) refreshManagedCalls(List.of());
        if (previousCallState == state) return;
        previousCallState = state;
        if (state != TelephonyManager.CALL_STATE_IDLE) files.stopForCall();
        if (state == TelephonyManager.CALL_STATE_RINGING) {
            callWaiting = activeCall != null;
            incomingNumber = limit(number == null ? "" : number, 80);
            incomingName = contactName(incomingNumber);
            try {
                var event = RelayState.event("call", incomingNumber, "Incoming call on Android");
                ringingCall = event.getString("id");
                publishCallState();
                if (RelayState.preferences(RelayService.this).getBoolean("calls", true)) {
                    RelayState.record(RelayService.this, event);
                    flush();
                }
            } catch (JSONException ignored) {
                // The alert is skipped if it cannot be represented.
            }
        } else {
            if (state == TelephonyManager.CALL_STATE_OFFHOOK) {
                if (!callWaiting) activeCall = ringingCall == null ? UUID.randomUUID().toString() : ringingCall;
            } else {
                activeCall = null;
                stopAudio("The Android call ended.");
            }
            ringingCall = null;
            callWaiting = false;
            if (state == TelephonyManager.CALL_STATE_IDLE) {
                incomingNumber = null;
                incomingName = null;
            }
            publishCallState();
            if (pendingAnswer != null) {
                completeAnswer(pendingAnswer, state == TelephonyManager.CALL_STATE_OFFHOOK
                        ? "Call active on Android."
                        : "The call stopped ringing before Android confirmed the answer.");
            }
        }
    }
}
