# Bridge

Bridge relays Android calls, SMS, and contacts to an iPhone. The phones pair over Bluetooth LE. Two-way call audio uses encrypted Bluetooth by default, with local Wi-Fi available as an alternate. There is no account, license check, or relay server.

## Features

- Android 13 or later on a phone that supports Bluetooth LE advertising.
- iPhone on iOS 17 or later, with Accessory Setup on iOS 18+ and the iOS 26 accessory relaunch path.
- Incoming call alerts, dialing, answering and ending calls on Android, incoming and outgoing SMS, and contact sync on request. The Android SIM handles the call or SMS.
- Native iPhone incoming call controls, optional caller ID, and decline with SMS.
- Hold, resume, answer waiting calls and carrier keypad tones when Bridge is Android’s default Phone app. Android still shows its local Phone screen and offers local controls.
- SMS conversations, drafts, unread indicators, carrier delivery receipts when available, optional verification-code previews, and selection of the Android SIM for outgoing calls and replies.
- Contact favorites, on-demand photos, and shortcuts from recent call and SMS history. The contact snapshot includes up to 300 phone-number entries.
- Battery, carrier and signal status, low-battery and disconnect alerts, remote ring, and USSD requests. Enable each feature on Android or iPhone as applicable.
- QR pairing, device authentication on iPhone, and two-way local Wi-Fi file transfers.
- Core interface labels in English, Arabic, Persian, Indonesian, Turkish, Urdu, and Simplified Chinese.

## Pair the phones

1. On Android, open Bridge’s **Settings**, choose what to share, and tap **Start or update relay**. Grant Nearby devices access and the permissions for the features you enabled.
2. On Android, tap the QR button. On iPhone, open **Calls → Pair Android**, then scan the code or enter the pairing key. On iOS 18 or later, choose **Bridge Android** in Apple’s accessory picker. On iOS 17, tap **Pair Android** while Bridge is in the foreground.
3. In the iPhone’s Connection screen, enable alerts and try an incoming SMS or call. SMS notifications show a message preview for verification codes when you enable that option.
4. Use **Calls** and **Contacts** to sync Android history and contacts. The floating keypad places calls, and **Messages** opens conversations and the SMS composer. Bridge shows the send result and any carrier delivery receipt.
5. Use **Settings → Manage Pairing** on iPhone to reconnect, change the pairing key, or forget Android.

## Hold and call waiting

In Bridge’s Android **Settings**, tap **Enable hold and call waiting** and choose Bridge as the Phone app. Enable **Answer and end calls on Android**, then tap **Start or update relay**. Bridge uses Android Telecom to track individual calls. On iPhone, hold the active call, answer a waiting call, or resume a held call when the carrier and Android expose that action. Android’s default app can be changed back in **Settings → Apps → Default apps**.

## Two-way call audio

1. On Android, enable **Route active call audio to iPhone using root** if you have a root manager. You can also use **Wireless debugging** as described below.
2. Keep **Bluetooth** selected for call audio. For the optional **Wi-Fi** mode, connect both phones to the same local network or the Android phone’s hotspot.
3. Place or answer a cellular call, then tap **Use iPhone audio**. Allow microphone access on iPhone and grant Bridge’s root request on Android if using that method.
4. Verify each direction with the other caller. Use **Use Android audio** to return to Android without ending the call.

Bridge automatically tries the framework’s cellular audio endpoints and, where Android exposes one, a telephony audio port. It probes capture and playback at supported rates. Bridge uses the same probe for every phone and does not pick by model. Opening the endpoints checks that Android accepts both streams. A conversation confirms whether voice travels in both directions on that phone and whether its local mic and speaker remain out of the path.

Bridge 0.6 uses 20 ms Opus frames on both transports when both apps support them. Bluetooth needs at least 65 bytes of usable GATT payload with Opus. With an older peer, Bridge can use ADPCM on Bluetooth or PCM on Wi-Fi. [iTell’s device list](https://itellapp.com/en/phones) records results from iTell calls. Its vendor-specific audio routes can give different results on the same Android model.

To answer from the lock screen, enable **Native incoming call screen** in Bridge on iPhone and enable answering calls on Android. Grant iPhone microphone access in advance if you want iPhone audio after answering with CallKit.

### Wireless debugging audio

On Android, enable **Route active call audio using Wireless debugging**, start the relay, then open **Show Wireless debugging setup**. Use Android’s standard Wireless debugging pairing and a trusted ADB client. This can be an Android terminal with current platform tools. Run the command Bridge displays and leave it running. Restarting the Android relay generates a new command.

The helper uses Android’s shell audio permissions when the device grants them. Bridge tries enabled root as a fallback. Wireless debugging authorizes the Android-side helper and Bluetooth remains available for the call audio between phones.

## Default calling and messaging on iPhone

On iOS 18.2 or later, a signed build with the calling and messaging entitlements can be selected in **Settings → Apps → Default Apps**. A number selected in another app opens Bridge’s prefilled dial or SMS confirmation sheet. Bridge sends it using the paired Android SIM. Install using a provisioning profile that includes both entitlements and build with `-xcconfig ios/BridgeDefaultApps.xcconfig`. The unsigned GitHub artifact needs signing before installation.

## Android history

Enable call history, SMS history, or both on Android. In Bridge on iPhone, tap **Sync recent calls and SMS** to copy up to 80 entries of each enabled type. Use **Browse history** to search by name, number, or message. Android must grant access to the corresponding systems. A new snapshot replaces the previous one, and removing the pairing clears the saved iPhone history.

Incoming-call notifications can offer **Answer on Android** when you enable call control. iPhone routes the selected action to the matching ringing call after reconnecting and unlocking as needed.

Android keeps up to 80 undelivered events. It removes an event from that queue after the iPhone saves and acknowledges it. The iPhone keeps up to 200 events in an app-private, device-protected file and uses the Keychain for the pairing key.

## Files

Enable **Transfer files over Wi-Fi** on Android and start or update the relay. Connect both phones to the same Wi-Fi network or start a local hotspot in Bridge on Android and join it on iPhone. Open the **Files** tab on Android and **Settings → Files** on iPhone. Choose a file on either phone and accept it on the other. Bridge authenticates the file transfer using the Bluetooth session and encrypts file data over Wi-Fi. Transfers support one file up to 50 MiB at a time and stop if a call starts when Android grants phone-state access. Android saves received files to Downloads. On iPhone, use the share button to save the received file to Files.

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
