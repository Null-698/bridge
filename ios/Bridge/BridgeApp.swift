import SwiftUI
import UIKit

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Relay.shared.start()
        return true
    }
}

@main
struct BridgeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            BridgeView(relay: Relay.shared)
                .tint(Color(red: 0.03, green: 0.40, blue: 0.33))
        }
    }
}

struct BridgeView: View {
    let relay: Relay
    @State private var key = ""
    @State private var confirmingForget = false

    var body: some View {
        NavigationStack {
            List {
                pairingSection
                Section("Contacts") {
                    Button("Sync Android contacts", systemImage: "arrow.trianglehead.clockwise.rotate.90") { relay.syncContacts() }
                        .disabled(!relay.connected || relay.syncing)
                    if relay.syncing { ProgressView("Syncing…") }
                    ForEach(relay.store.contacts) { contact in
                        VStack(alignment: .leading) {
                            Text(contact.name.isEmpty ? contact.number : contact.name)
                            if !contact.name.isEmpty { Text(contact.number).font(.subheadline).foregroundStyle(.secondary) }
                        }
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
            .confirmationDialog("Forget Android and clear this feed?", isPresented: $confirmingForget, titleVisibility: .visible) {
                Button("Forget and clear", role: .destructive) { Task { await relay.forget() } }
            }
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

private struct EventRow: View {
    let event: RelayEvent

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(event.kind == "call" ? "Incoming Android call" : (event.sender.isEmpty ? "SMS" : event.sender))
                    .font(.headline)
                if event.kind == "sms" { Text(event.body) }
                Text(event.date, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: event.kind == "call" ? "phone" : "message")
                .foregroundStyle(.tint)
        }
    }
}
