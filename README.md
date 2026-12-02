# Bridge

Bridge relays updates from your Android phone to your iPhone over Bluetooth LE. The apps communicate directly using a private pairing key. There is no account, license check, or relay server.

## First build

- Android 13 or later on a phone that supports Bluetooth LE advertising.
- iPhone on iOS 26 or later.
- Incoming call **alerts**, incoming SMS, and contact sync on request. Call alerts show that the Android phone is ringing. Calling, answering, live cellular audio, outgoing SMS, and access to messages received before setup are outside this build.
- SMS delivery depends on Android granting the app SMS access. The contact snapshot includes up to 300 phone-number entries.

## Pair the phones

1. Open Bridge on Android, select the updates to share, and start the relay. Grant Nearby devices access and the permissions for the enabled features.
2. Open Bridge on your iPhone and enter the key displayed on Android. Choose **Bridge Android** in Apple’s accessory picker. Keep the key private.
3. Enable iPhone alerts and try an incoming SMS or call. The notification omits the sender and message body. Open Bridge to view the saved event.
4. Select **Sync Android contacts** on the iPhone after approving contact sharing on Android.

Android keeps up to 80 undelivered events. It removes an event from that queue after the iPhone saves and acknowledges it. The iPhone keeps up to 200 events in an app-private, device-protected file and uses the Keychain for the pairing key.

## iPhone background delivery

Pairing uses AccessorySetupKit. The iPhone app registers for Core Bluetooth state restoration and keeps a subscription or connection request for the approved Android phone. iOS 26 can relaunch it in the background for a qualifying Bluetooth event, including the AccessorySetupKit path for eligible events after the user swipes the app away. iOS decides when to relaunch and does not bring the display to the foreground. A first unlock after reboot, Bluetooth settings, and notification permission affect delivery. Force-quit delivery needs validation on a physical pair of phones.

To verify this on your devices, pair first and confirm a normal incoming SMS. Swipe Bridge away on the iPhone, leave Bluetooth on, and send a second SMS to Android. Confirm the iPhone receives the new local notification before opening Bridge. Repeat with a call and again after locking the iPhone. If the phones miss a live alert, the iPhone can receive the queued event after reconnecting.

[Apple’s Bluetooth state restoration rules](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules)

## GitHub builds

Open **Actions → Build Bridge** and download the artifacts from a completed run.

- **Bridge-Android** contains the debug-signed APK. GitHub’s ephemeral debug key can change between runs, so a later debug APK may require reinstalling.
- **Bridge-iOS-unsigned** contains a device IPA for signing. Installation on a stock iPhone requires a signing identity and provisioning for that device, or distribution through an appropriately signed TestFlight/App Store build.

Local build commands:

```sh
gradle --project-dir android :app:assembleDebug
xcodebuild -project ios/Bridge.xcodeproj -scheme Bridge -destination 'generic/platform=iOS' build
```
