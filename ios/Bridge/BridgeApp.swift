import SwiftUI
import UIKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let notifications = UNUserNotificationCenter.current()
        notifications.delegate = self
        let answer = UNNotificationAction(identifier: "bridge-answer", title: "Answer on Android",
                                          options: [.foreground, .authenticationRequired])
        notifications.setNotificationCategories([
            UNNotificationCategory(identifier: "bridge-call", actions: [answer], intentIdentifiers: [])
        ])
        Relay.shared.start()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == "bridge-answer" {
            await Relay.shared.answerNotification(callID: response.notification.request.identifier)
        }
    }
}

@main
struct BridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            BridgePrivacyGate(relay: Relay.shared)
                .tint(Color(red: 0.03, green: 0.40, blue: 0.33))
        }
    }
}

struct BridgeView: View {
    let relay: Relay
    @State private var key = ""
    @State private var confirmingForget = false
    @State private var composing = false
    @State private var dialing = false
    @AppStorage("callAudioTransport") private var callAudioTransport: VoiceTransport = .bluetooth

    var body: some View {
        NavigationStack {
            List {
                pairingSection
                actionsSection
                NavigationLink("SMS conversations", systemImage: "message") { MessagesView(relay: relay) }
                NavigationLink("Settings and device tools", systemImage: "gear") { DeviceSettings(relay: relay) }
                Section("Contacts") {
                    Button("Sync Android contacts", systemImage: "arrow.trianglehead.clockwise.rotate.90") { relay.syncContacts() }
                        .disabled(!relay.connected || relay.syncing || relay.syncingHistory)
                    if relay.syncing { ProgressView("Syncing…") }
                    ForEach(sortedContacts) { contact in
                        NavigationLink {
                            ConversationView(relay: relay, key: MessageThread.key(contact.number), number: contact.number)
                        } label: {
                            VStack(alignment: .leading) {
                                Label(contact.name.isEmpty ? contact.number : contact.name,
                                      systemImage: isFavorite(contact) ? "star.fill" : "person")
                                if !contact.name.isEmpty { Text(contact.number).font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                        .swipeActions {
                            Button(isFavorite(contact) ? "Unfavorite" : "Favorite", systemImage: "star") {
                                relay.toggleFavorite(contact.number)
                            }.tint(.orange)
                        }
                    }
                }
                Section("Android history") {
                    Button("Sync recent calls and SMS", systemImage: "arrow.clockwise", action: relay.syncHistory)
                        .disabled(!relay.connected || relay.syncing || relay.syncingHistory)
                    if relay.syncingHistory { ProgressView("Syncing history…") }
                    if let history = relay.store.history {
                        NavigationLink("Browse history") { HistoryView(relay: relay, history: history) }
                    }
                }
                Section("Calls and messages") {
                    if relay.store.events.isEmpty {
                        Text("Incoming Android updates will appear here.").foregroundStyle(.secondary)
                    }
                    ForEach(relay.store.events) { event in
                        EventRow(event: event)
                    }
                }
            }
            .navigationTitle("Bridge")
            .sheet(isPresented: $composing) {
                SMSComposer(relay: relay)
            }
            .sheet(isPresented: $dialing) {
                DialSheet(relay: relay)
            }
            .confirmationDialog("Forget Android and clear this feed?", isPresented: $confirmingForget, titleVisibility: .visible) {
                Button("Forget and clear", role: .destructive) { Task { await relay.forget() } }
            }
        }
    }

    private func isFavorite(_ contact: Contact) -> Bool {
        relay.store.favorites?.contains(MessageThread.key(contact.number)) == true
    }

    private var sortedContacts: [Contact] {
        relay.store.contacts.sorted {
            if isFavorite($0) != isFavorite($1) { return isFavorite($0) }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private var actionsSection: some View {
        Section("Phone actions") {
            if relay.ringingCall != nil {
                Label("Android phone is ringing", systemImage: "phone.arrow.down.left")
                if relay.canAnswer {
                    Button("Answer on Android", systemImage: "phone.fill", action: relay.answerCall)
                        .disabled(relay.pendingAnswer != nil)
                    Button("Decline", systemImage: "phone.down", role: .destructive, action: relay.endCall)
                        .disabled(relay.pendingAnswer != nil)
                }
            }
            if relay.activeCall != nil {
                Label("Call active on Android", systemImage: "phone.connection")
                if relay.canRootAudio {
                    if relay.audioRequested {
                        Button("Use Android audio", systemImage: "iphone", action: relay.leaveCallAudio)
                    } else {
                        Picker("Call audio connection", selection: $callAudioTransport) {
                            ForEach(VoiceTransport.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        Button("Use iPhone audio", systemImage: "headphones") {
                            Task { await relay.startCallAudio(transport: callAudioTransport) }
                        }
                    }
                }
                if relay.audioRunning {
                    Button(relay.microphoneMuted ? "Unmute iPhone" : "Mute iPhone",
                           systemImage: relay.microphoneMuted ? "mic.slash.fill" : "mic",
                           action: relay.toggleMicrophone)
                    Button(relay.speakerEnabled ? "Turn speaker off" : "Use speaker",
                           systemImage: relay.speakerEnabled ? "speaker.wave.3.fill" : "speaker.wave.2",
                           action: relay.toggleSpeaker)
                }
                if relay.canAnswer {
                    Button("End call on Android", systemImage: "phone.down.fill", role: .destructive, action: relay.endCall)
                        .disabled(relay.pendingAnswer != nil)
                }
            }
            if let result = relay.callResult { Text(result).font(.footnote).foregroundStyle(.secondary) }
            if let result = relay.audioStatus { Text(result).font(.footnote).foregroundStyle(.secondary) }
            if relay.canDial {
                Button("Dial on Android", systemImage: "circle.grid.3x3") { dialing = true }
                    .disabled(relay.activeCall != nil || relay.ringingCall != nil || relay.pendingAnswer != nil)
            }
            Button("New SMS", systemImage: "square.and.pencil") { composing = true }
                .disabled(!relay.connected || !relay.canSendSMS || relay.pendingSMS != nil)
            if relay.connected && !relay.canSendSMS {
                Text("Allow SMS sending in Bridge on Android.").font(.footnote).foregroundStyle(.secondary)
            }
            if let result = relay.smsResult { Text(result).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var pairingSection: some View {
        Section("Connection") {
            Label(relay.status, systemImage: relay.connected ? "checkmark.circle.fill" : "circle.dashed")
                .accessibilityIdentifier("connection-status")
            if !relay.connected {
                SecureField("Android pairing key", text: $key)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(.body, design: .monospaced))
            }
            if relay.paired {
                if !relay.connected {
                    Button("Reconnect") {
                        relay.reconnect(code: key)
                        key = ""
                    }
                }
                Button("Forget Android", role: .destructive) { confirmingForget = true }
            } else {
                Button("Choose Android accessory", systemImage: "iphone.radiowaves.left.and.right") {
                    Task {
                        await relay.pair(code: key)
                        key = ""
                    }
                }
                .disabled(!relay.pickerReady || key.trimmingCharacters(in: .whitespacesAndNewlines).count != 32)
            }
            Button("Enable iPhone alerts", systemImage: "bell") { Task { await relay.enableAlerts() } }
        }
    }
}

private struct DialSheet: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var rejected = false
    @State private var account: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Phone number", text: $number)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                if !relay.callAccounts.isEmpty {
                    Picker("Voice SIM", selection: $account) {
                        Text("Android default").tag(nil as String?)
                        ForEach(relay.callAccounts) { item in Text(item.label).tag(Optional(item.id)) }
                    }
                }
                Button("Call from Android", systemImage: "phone") {
                    if relay.dial(number, account: account) { dismiss() }
                    else { rejected = true }
                }
                .disabled(number.isEmpty || !relay.connected)
                if rejected { Text("Check the number and the Android connection.").foregroundStyle(.secondary) }
            }
            .navigationTitle("Dial")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

private struct SMSComposer: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss
    @State private var recipient = ""
    @State private var message = ""
    @State private var showError = false
    @State private var subscription: Int?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Phone number", text: $recipient)
                    .keyboardType(.phonePad)
                    .textContentType(.telephoneNumber)
                Section("Message") {
                    TextEditor(text: $message)
                        .frame(minHeight: 130)
                        .accessibilityLabel("Message")
                }
                if !relay.sims.isEmpty { SIMPicker(sims: relay.sims, selection: $subscription) }
                Text("Sends through your Android phone. Carrier charges may apply.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("New SMS")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        if relay.sendSMS(to: recipient, body: message, subscription: subscription) { dismiss() }
                        else { showError = true }
                    }
                    .disabled(recipient.isEmpty || message.isEmpty || !relay.connected || !relay.canSendSMS)
                }
            }
            .alert("Couldn’t start SMS", isPresented: $showError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Enter a phone number and a message up to 900 characters, and check the Android connection.")
            }
        }
    }
}

private struct HistoryView: View {
    let relay: Relay
    let history: [HistoryItem]
    @State private var query = ""

    var body: some View {
        List {
            ForEach(filtered) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.name.isEmpty ? (item.number.isEmpty ? "Unknown number" : item.number) : item.name)
                        .font(.headline)
                    Text(item.type + (item.duration.map { $0 > 0 ? " · \($0) s" : "" } ?? ""))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if !item.body.isEmpty { Text(item.body) }
                    Text(item.date, format: .dateTime.month().day().hour().minute())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !item.number.isEmpty {
                        HStack {
                            Button("Call", systemImage: "phone") { _ = relay.dial(item.number) }
                                .buttonStyle(.borderless)
                                .disabled(!relay.canDial || relay.activeCall != nil || relay.ringingCall != nil)
                            NavigationLink("Message", systemImage: "message") {
                                ConversationView(relay: relay, key: MessageThread.key(item.number), number: item.number)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Android history")
        .searchable(text: $query, prompt: "Name, number, or message")
    }

    private var filtered: [HistoryItem] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return history }
        return history.filter { [$0.name, $0.number, $0.body, $0.type].contains { $0.localizedCaseInsensitiveContains(text) } }
    }
}

private struct EventRow: View {
    let event: RelayEvent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                if event.kind == "command_result" {
                    Text(event.body)
                } else {
                    Text(event.kind == "call" ? "Incoming Android call" : (event.sender.isEmpty ? "SMS" : event.sender))
                        .font(.headline)
                    if event.kind == "sms" { Text(event.body) }
                }
                Text(event.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: event.kind == "call" ? "phone" : (event.kind == "command_result" ? "info.circle" : "message"))
                .foregroundStyle(.tint)
        }
    }
}
