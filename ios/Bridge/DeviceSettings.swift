import AVFAudio
import LocalAuthentication
import SwiftUI
import UIKit

struct DeviceSettings: View {
    let relay: Relay
    @AppStorage("nativeCalls") private var nativeCalls = false
    @AppStorage("otpAlerts") private var otpAlerts = false
    @AppStorage("batteryAlerts") private var batteryAlerts = false
    @AppStorage("separationAlerts") private var separationAlerts = false
    @AppStorage("appLock") private var appLock = false
    @State private var carrierCode = ""
    @State private var subscription: Int?
    @State private var confirmCarrierRequest = false
    @State private var lockMessage: String?

    var body: some View {
        Form {
            Section("Android") {
                if let battery = relay.battery {
                    LabeledContent("Battery", value: "\(battery)%" + (relay.charging ? " · Charging" : ""))
                }
                ForEach(relay.sims) { sim in
                    LabeledContent(sim.title, value: [sim.carrier, sim.signal.map { "\($0)/4 bars" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                }
                Button("Refresh device status", systemImage: "arrow.clockwise", action: relay.refreshDevice)
                    .disabled(!relay.connected)
                Button("Ring Android", systemImage: "speaker.wave.2", action: relay.findAndroid)
                    .disabled(!relay.canRing)
            }
            Section("Local Wi-Fi hotspot") {
                if let hotspot = relay.hotspotName {
                    LabeledContent("Network", value: hotspot).textSelection(.enabled)
                    if let password = relay.hotspotPassword {
                        LabeledContent("Password", value: password).textSelection(.enabled)
                    }
                    Button("Stop hotspot", role: .destructive, action: relay.stopHotspot)
                } else {
                    Text("Start the local hotspot in Bridge on Android. Use iPhone Wi-Fi settings to join.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if relay.canUssd {
                Section("Carrier requests") {
                    TextField("USSD code", text: $carrierCode)
                        .keyboardType(.phonePad)
                    if !relay.sims.isEmpty { SIMPicker(sims: relay.sims, selection: $subscription) }
                    Button("Send carrier request") { confirmCarrierRequest = true }
                        .disabled(carrierCode.isEmpty)
                }
            }
            if let result = relay.deviceResult { Section { Text(result).textSelection(.enabled) } }
            Section("iPhone alerts") {
                Toggle("Native incoming call screen", isOn: $nativeCalls)
                Button("Enable iPhone microphone", systemImage: "mic") {
                    Task { _ = await AVAudioApplication.requestRecordPermission() }
                }
                Toggle("Show verification codes in alerts", isOn: $otpAlerts)
                Toggle("Android low battery", isOn: $batteryAlerts)
                Toggle("Android left behind", isOn: $separationAlerts)
            }
            Section("Privacy") {
                if appLock {
                    Button("Turn off device authentication", role: .destructive) { appLock = false }
                } else {
                    Button("Protect Bridge with device authentication", systemImage: "lock") {
                        Task {
                            let context = LAContext()
                            do {
                                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Protect access to your calls and messages.") else { return }
                                appLock = true
                            } catch {
                                lockMessage = "Set up a device passcode or Face ID in iPhone Settings."
                            }
                        }
                    }
                    if let lockMessage { Text(lockMessage).font(.footnote) }
                }
            }
        }
        .navigationTitle("Device and Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("Send this code to your Android carrier?", isPresented: $confirmCarrierRequest) {
            Button("Send \(carrierCode)") { relay.runUSSD(carrierCode, subscription: subscription) }
        } message: {
            Text("Carrier codes can change your service or incur charges.")
        }
    }
}

struct BridgePrivacyGate: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("appLock") private var enabled = false
    @AppStorage("bridgeSetupFinished") private var setupFinished = false
    @AppStorage("bridgeSetupStarted") private var setupStarted = false
    @State private var firstLaunchChecked = false
    @State private var setupOpen = false
    @State private var unlocked = false
    @State private var authenticating = false
    @State private var failed = false
    let relay: Relay

    var body: some View {
        Group {
            if enabled && !unlocked {
                VStack(spacing: 18) {
                    Label("Bridge locked", systemImage: "lock")
                    Button("Unlock") { Task { await unlock() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(authenticating || phase != .active)
                    if failed { Text("Device authentication was unavailable.").font(.footnote) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { BridgeCanvas() }
            } else if setupOpen || (!firstLaunchChecked && !setupFinished && (setupStarted || !relay.paired)) {
                BridgeSetupView(relay: relay) {
                    setupFinished = true
                    setupStarted = false
                    setupOpen = false
                }
                .onAppear {
                    setupOpen = true
                    setupStarted = true
                    firstLaunchChecked = true
                }
            } else {
                BridgeView(relay: relay)
                    .onAppear {
                        firstLaunchChecked = true
                        if relay.paired { setupFinished = true }
                    }
            }
        }
            .onChange(of: phase) { _, phase in
                if phase != .active && !authenticating {
                    unlocked = false
                }
            }
            .onChange(of: enabled) { _, enabled in
                // Enabling the lock in settings already requires device authentication.
                unlocked = enabled
            }
    }

    private func unlock() async {
        authenticating = true
        defer { authenticating = false }
        let context = LAContext()
        do {
            unlocked = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your calls and messages.")
            failed = false
        } catch {
            failed = true
        }
    }
}

struct BridgeSettingsView: View {
    let relay: Relay
    let onPair: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("callAudioTransport") private var transport: VoiceTransport = .bluetooth

    var body: some View {
        List {
            Section {
                deviceSummary
                    .padding(.vertical, 8)
                Button(action: onPair) {
                    Label(relay.paired ? "Manage Pairing" : "Pair Android", systemImage: "iphone.radiowaves.left.and.right")
                }
                .frame(minHeight: 32)
            }

            Section {
                Picker(selection: $transport) {
                    ForEach(VoiceTransport.allCases) { option in Text(option.title).tag(option) }
                } label: {
                    Label("Call Audio", systemImage: "phone")
                }
                .pickerStyle(.menu)
            } header: {
                Text("Connection")
            } footer: {
                if relay.connected && !relay.canRootAudio {
                    Text("Enable call audio in Bridge on Android.")
                }
            }

            if !relay.sims.isEmpty {
                Section("SIM Cards") {
                    ForEach(relay.sims) { sim in
                        LabeledContent {
                            Text(sim.carrier ?? "")
                        } label: {
                            Label(sim.title, systemImage: "simcard")
                        }
                    }
                }
            }

            Section("Tools") {
                NavigationLink {
                    DeviceSettings(relay: relay)
                } label: {
                    Label("Device and Alerts", systemImage: "bell")
                }
                NavigationLink {
                    FileDeskView(desk: relay.files, enabled: relay.canFiles)
                        .toolbar(.visible, for: .navigationBar)
                } label: {
                    Label("Files", systemImage: "folder")
                }
                NavigationLink {
                    BridgeHistoryView(relay: relay)
                } label: {
                    Label("Android History", systemImage: "clock.arrow.circlepath")
                }
                NavigationLink {
                    BridgeActivityView(relay: relay)
                } label: {
                    Label("Relay Activity", systemImage: "list.bullet.rectangle")
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var deviceSummary: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))

        return layout {
            VStack(alignment: .leading, spacing: 7) {
                Text("Android phone")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Label {
                    if relay.connected {
                        Text("Connected")
                    } else if relay.paired {
                        Text(relay.status)
                    } else {
                        Text("Ready to pair")
                    }
                } icon: {
                    Image(systemName: relay.connected ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(relay.connected ? Color(uiColor: .systemGreen) : .secondary)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)

                if relay.connected {
                    Label("Encrypted link", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let battery = relay.battery {
                        Label {
                            if relay.charging {
                                Text("\(battery)% · Charging")
                            } else {
                                Text("\(battery)%")
                            }
                        } icon: {
                            Image(systemName: relay.charging ? "battery.100percent.bolt" : "battery.75percent")
                        }
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 0) {
                AndroidDevicePreview()
                    .frame(width: 116, height: 122)
                Text("Drag to rotate")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}
