# Bridge

Bridge relays Android calls, SMS, and contacts to an iPhone. The phones pair over Bluetooth LE. Two-way call audio uses encrypted Bluetooth by default, with local Wi-Fi available as an alternate. There is no account, license check, or relay server.

## Features

- Android 13 or later on a phone that supports Bluetooth LE advertising.
- iPhone on iOS 26 or later.
- Incoming call alerts, dialing, answering and ending calls on Android, incoming and outgoing SMS, and contact sync on request. The Android SIM handles the call or SMS.
- Android must grant the relevant permissions. Outgoing SMS uses Android’s default SMS SIM. The contact snapshot includes up to 300 phone-number entries.

## Pair the phones

1. Open Bridge on Android, select the updates to share, and start the relay. Grant Nearby devices access and the permissions for the enabled features.
2. Open Bridge on your iPhone and enter the key displayed on Android. Choose **Bridge Android** in Apple’s accessory picker. Keep the key private.
3. Enable iPhone alerts and try an incoming SMS or call. The notification omits the sender and message body. Open Bridge to view the saved event.
4. Select **Sync Android contacts** on the iPhone after approving contact sharing on Android.
5. Enable the Android permissions for the actions you want, then select **Start or update relay**. On iPhone, select **Answer on Android**, **Dial on Android**, or **New SMS**. Check the SMS send result in Bridge. It describes whether Android sent the message; recipient delivery is separate.

## Two-way call audio

1. Install Bridge on an Android 13+ phone that already has a root manager. Enable **Route active call audio to iPhone using root** and start or update the relay.
2. Keep **Bluetooth** selected for call audio. For the optional **Wi-Fi** mode, connect both phones to the same local network or the Android phone’s hotspot.
3. Place or answer a regular call. Once the remote party is connected, tap **Use iPhone audio**. Allow microphone access on iPhone and grant the root request on Android. iPhone asks for Local Network access only when you choose Wi-Fi.
4. Verify both directions of audio with the other caller. Use **Use Android audio** or disconnect Bridge to end the local audio session without ending the call.

Bridge starts the bundled root helper only for an explicitly selected active call. The root helper handles PCM through private process pipes; the normal app sends authenticated audio over dedicated Bluetooth GATT characteristics or encrypted UDP when Wi-Fi is selected. Bluetooth uses 20 ms IMA ADPCM voice frames and requires a negotiated GATT payload of at least 108 bytes. If that link is unavailable, Wi-Fi remains selectable. Use the iPhone mute and speaker controls, or use an iOS-supported Bluetooth headset. Android’s telephony stack must expose both call-audio endpoints to the helper. Root alone cannot supply missing device audio support. If Android refuses access, Bridge shows an error and you can continue the call on Android. This path needs on-device testing.

## Android history

Enable call history, SMS history, or both on Android. In Bridge on iPhone, tap **Sync recent calls and SMS** to copy up to 80 entries of each enabled type. Use **Browse history** to search by name, number, or message. Android must grant access to the corresponding systems. A new snapshot replaces the previous one, and removing the pairing clears the saved iPhone history.

Incoming-call notifications can offer **Answer on Android** when you enable call control. iPhone routes the selected action to the matching ringing call after reconnecting and unlocking as needed.

Android keeps up to 80 undelivered events. It removes an event from that queue after the iPhone saves and acknowledges it. The iPhone keeps up to 200 events in an app-private, device-protected file and uses the Keychain for the pairing key.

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
