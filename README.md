# Bridge

Bridge relays Android calls, SMS, and contacts to an iPhone. The phones pair over Bluetooth LE. Two-way call audio uses encrypted Bluetooth by default, with local Wi-Fi available as an alternate. There is no account, license check, or relay server.

## Features

- Android 13 or later on a phone that supports Bluetooth LE advertising.
- iPhone on iOS 17 or later, with Accessory Setup on iOS 18+ and the iOS 26 accessory relaunch path.
- Incoming call alerts, dialing, answering and ending calls on Android, incoming and outgoing SMS, and contact sync on request. The Android SIM handles the call or SMS.
- Native iPhone incoming call controls, optional caller ID, decline with SMS, and an in-call keypad when using iPhone audio.
- SMS conversations, drafts, unread indicators, carrier delivery receipts when available, optional verification-code previews, and selection of the Android SIM for outgoing calls and replies.
- Contact favorites, on-demand photos, and shortcuts from recent call and SMS history. The contact snapshot includes up to 300 phone-number entries.
- Battery, carrier and signal status, low-battery and disconnect alerts, remote ring, and USSD requests. Enable each feature on Android or iPhone as applicable.
- QR pairing, device authentication on iPhone, and two-way local Wi-Fi file transfers.
- Core interface labels in English, Arabic, Persian, Indonesian, Turkish, Urdu, and Simplified Chinese.

## Pair the phones

1. Open Bridge on Android, select the updates to share, and start the relay. Grant Nearby devices access and the permissions for the enabled features.
2. Open Bridge on your iPhone and scan the QR code shown on Android or enter the pairing key. On iOS 18 or later, choose **Bridge Android** in Apple’s accessory picker. On iOS 17, tap **Pair Android** while Bridge is in the foreground. Keep the key private.
3. Enable iPhone alerts and try an incoming SMS or call. SMS notifications omit message previews unless you enable verification-code alerts. Open Bridge to view the saved event.
4. Select **Sync Android contacts** on the iPhone after approving contact sharing on Android.
5. Enable the Android permissions for the actions you want, then select **Start or update relay**. On iPhone, select **Answer on Android**, **Dial on Android**, or **New SMS**. Check the SMS send result in Bridge. Bridge shows when Android reports a successful send and when the carrier reports delivery.

## Two-way call audio

1. Install Bridge on an Android 13+ phone that already has a root manager. Enable **Route active call audio to iPhone using root** and start or update the relay.
2. Keep **Bluetooth** selected for call audio. For the optional **Wi-Fi** mode, connect both phones to the same local network or the Android phone’s hotspot.
3. Place or answer a regular call. Once the remote party is connected, tap **Use iPhone audio**. Allow microphone access on iPhone and grant the root request on Android. iPhone asks for Local Network access only when you choose Wi-Fi.
4. Verify both directions of audio with the other caller. Use **Use Android audio** or disconnect Bridge to end the local audio session without ending the call.

To answer from the lock screen, enable **Native incoming call screen** in iPhone settings inside Bridge. Also enable answering on Android. Grant iPhone microphone access in advance if you want iPhone audio when answering from CallKit. The keypad sends tones through the active audio link and depends on the carrier accepting in-band tones. The bundled root helper handles PCM through private process pipes, and the normal app sends authenticated audio over dedicated Bluetooth GATT characteristics or encrypted UDP when Wi-Fi is selected. Bluetooth uses 20 ms IMA ADPCM voice frames with adaptive iPhone startup buffering and requires a negotiated GATT payload of at least 108 bytes. If that link is unavailable, Wi-Fi remains selectable. Use the iPhone mute and speaker controls, or use an iOS-supported Bluetooth headset. Android’s telephony stack must expose both call-audio endpoints to the helper. Root alone cannot supply missing device audio support. If Android refuses access, Bridge shows an error and you can continue the call on Android. Live calls, CallKit audio, and keypad tones need on-device testing. Use Android to manage a waiting call.

## Android history

Enable call history, SMS history, or both on Android. In Bridge on iPhone, tap **Sync recent calls and SMS** to copy up to 80 entries of each enabled type. Use **Browse history** to search by name, number, or message. Android must grant access to the corresponding systems. A new snapshot replaces the previous one, and removing the pairing clears the saved iPhone history.

Incoming-call notifications can offer **Answer on Android** when you enable call control. iPhone routes the selected action to the matching ringing call after reconnecting and unlocking as needed.

Android keeps up to 80 undelivered events. It removes an event from that queue after the iPhone saves and acknowledges it. The iPhone keeps up to 200 events in an app-private, device-protected file and uses the Keychain for the pairing key.

## Files

Enable **Transfer files over Wi-Fi** on Android and start or update the relay. Connect both phones to the same Wi-Fi network or start a local hotspot in Bridge on Android and join it on iPhone. Open Bridge on both devices. Choose a file on either phone and accept it on the other. Bridge authenticates the file transfer using the Bluetooth session and encrypts file data over Wi-Fi. Transfers support one file up to 50 MiB at a time and stop if a call starts when Android grants phone-state access. Android saves received files to Downloads. On iPhone, use the share button to save the received file to Files.

## iPhone background delivery

Pairing uses AccessorySetupKit. The iPhone app registers for Core Bluetooth state restoration and keeps a subscription or connection request for the approved Android phone. iOS 26 can relaunch it in the background for a qualifying Bluetooth event, including the AccessorySetupKit path for eligible events after the user swipes the app away. iOS decides when to relaunch and does not bring the display to the foreground. A first unlock after reboot, Bluetooth settings, and notification permission affect delivery. Force-quit delivery needs validation on a physical pair of phones.

To verify this on your devices, pair first and confirm a normal incoming SMS. Swipe Bridge away on the iPhone, leave Bluetooth on, and send a second SMS to Android. Confirm the iPhone receives the new local notification before opening Bridge. Repeat with a call and again after locking the iPhone. If the phones miss a live alert, the iPhone can receive the queued event after reconnecting.

[Apple’s Bluetooth state restoration rules](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules)

## GitHub builds

Open **Actions → Build Bridge** and download the artifacts from a completed run.

- **Bridge-Android** contains the debug-signed APK. GitHub’s ephemeral debug key can change between runs, so a later debug APK may require reinstalling.
- **Bridge-iOS-unsigned** contains an arm64 device IPA built on an Intel macOS runner. Installation on a stock iPhone requires a signing identity and provisioning for that device, or distribution through an appropriately signed TestFlight/App Store build.

Local build commands:

```sh
gradle --project-dir android :app:assembleDebug
xcodebuild -project ios/Bridge.xcodeproj -scheme Bridge -destination 'generic/platform=iOS' build
```
