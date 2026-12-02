import AVFAudio
import LocalAuthentication
import SwiftUI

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
        .navigationTitle("Settings")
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
            } else {
                BridgeView(relay: relay)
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
