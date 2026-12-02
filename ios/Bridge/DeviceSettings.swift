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
        .scrollContentBackground(.hidden)
        .background { BridgeCanvas() }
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

struct BridgeSettingsView: View {
    let relay: Relay
    let onPair: () -> Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage("callAudioTransport") private var transport: VoiceTransport = .bluetooth

    private static let positive = Color(red: 0.18, green: 0.72, blue: 0.37)
    private static let signal = Color(red: 0.14, green: 0.62, blue: 0.92)
    private static let mint = Color(red: 0.22, green: 0.68, blue: 0.52)

    var body: some View {
        VStack(spacing: 0) {
            BridgeColumnHeading(title: "Settings").frame(height: 44)
            ScrollView {
                VStack(spacing: 26) {
                    deviceCard
                    Button(action: onPair) {
                        settingRow(relay.paired ? "Manage Pairing" : "Pair Android", icon: "iphone.radiowaves.left.and.right",
                                   color: BridgePalette.blue, disclosure: true)
                    }
                    .buttonStyle(.plain)
                    .background { card }

                    settingsGroup("Connection") {
                        settingRow("Status", icon: "antenna.radiowaves.left.and.right", color: BridgePalette.blue,
                                   value: connectionTitle, positive: relay.connected)
                        divider
                        settingRow("Encryption", icon: "lock.fill", color: Self.mint, value: relay.connected ? "On" : "—")
                        divider
                        Menu {
                            Picker("Call audio connection", selection: $transport) {
                                ForEach(VoiceTransport.allCases) { option in Text(option.title).tag(option) }
                            }
                        } label: {
                            settingRow("Call Audio", icon: "phone.fill", color: Self.mint,
                                       value: relay.canRootAudio ? transport.title : String(localized: "Unavailable"), disclosure: true)
                        }
                    }

                    if !relay.sims.isEmpty {
                        settingsGroup("SIM Cards") {
                            ForEach(Array(relay.sims.indices), id: \.self) { index in
                                let sim = relay.sims[index]
                                settingRow(LocalizedStringKey(sim.title), icon: "simcard.fill",
                                           color: Self.mint, value: sim.carrier)
                                if index != relay.sims.indices.last { divider }
                            }
                        }
                    }

                    settingsGroup("Tools") {
                        NavigationLink {
                            DeviceSettings(relay: relay)
                        } label: {
                            settingRow("Device and Alerts", icon: "iphone.gen3.radiowaves.left.and.right",
                                       color: BridgePalette.blue, disclosure: true)
                        }
                        .buttonStyle(.plain)
                        divider
                        NavigationLink {
                            FileDeskView(desk: relay.files, enabled: relay.canFiles)
                                .toolbar(.visible, for: .navigationBar)
                        } label: {
                            settingRow("Files", icon: "folder.fill", color: Self.signal, disclosure: true)
                        }
                        .buttonStyle(.plain)
                        divider
                        NavigationLink {
                            BridgeHistoryView(relay: relay)
                        } label: {
                            settingRow("Android History", icon: "clock.arrow.circlepath", color: Self.mint, disclosure: true)
                        }
                        .buttonStyle(.plain)
                        divider
                        NavigationLink {
                            BridgeActivityView(relay: relay)
                        } label: {
                            settingRow("Relay Activity", icon: "list.bullet.rectangle", color: BridgePalette.violet, disclosure: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 42)
                .padding(.bottom, 13)
            }
        }
    }

    private var connectionTitle: String {
        if relay.connected { return String(localized: "Connected · Encrypted") }
        return relay.paired ? relay.status : String(localized: "Waiting for setup")
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 25).fill(BridgePalette.panel(scheme))
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 20)
                    .fill(LinearGradient(colors: [BridgePalette.blue, BridgePalette.violet],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 61, height: 61)
                    .shadow(color: BridgePalette.blue.opacity(0.32), radius: 13, y: 5)
                    .overlay {
                        Image(systemName: "iphone.gen3")
                            .font(.system(size: 27, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Android phone")
                        .font(.title3.weight(.semibold))
                    Text(relay.paired ? "Paired Android device" : "Pair your SIM phone")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(relay.connected ? Self.positive : .secondary)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(connectionTitle)
                            .font(.subheadline)
                            .foregroundStyle(relay.connected ? Self.positive : .secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 0) {
                endpoint("iphone")
                Rectangle()
                    .fill(relay.connected
                          ? AnyShapeStyle(LinearGradient(colors: [BridgePalette.blue, BridgePalette.violet], startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(BridgePalette.line(scheme)))
                    .frame(height: 2)
                    .shadow(color: relay.connected ? BridgePalette.blue.opacity(0.55) : .clear, radius: 5)
                endpoint("iphone.gen3")
            }
            .accessibilityHidden(true)

            if relay.connected && (relay.battery != nil || !relay.sims.isEmpty) {
                HStack(spacing: 8) {
                    if let battery = relay.battery {
                        badge("\(battery)%", symbol: relay.charging ? "battery.100percent.bolt" : "battery.75percent", color: Self.positive)
                    }
                    if let carrier = relay.sims.compactMap(\.carrier).first(where: { !$0.isEmpty }) {
                        badge(carrier, symbol: "antenna.radiowaves.left.and.right", color: Self.signal)
                    }
                }
            }
        }
        .padding(19)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { card }
        .accessibilityElement(children: .contain)
    }

    private func endpoint(_ icon: String) -> some View {
        Image(systemName: icon)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(width: 30, height: 46)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(scheme == .dark ? .white.opacity(0.055) : .white.opacity(0.42))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(BridgePalette.line(scheme), lineWidth: 0.55) }
            }
    }

    private func badge(_ title: String, symbol: String, color: Color) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background { Capsule().fill(color.opacity(0.14)) }
    }

    private func settingsGroup<Content: View>(_ heading: LocalizedStringKey,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading)
                .foregroundStyle(.secondary)
                .font(.subheadline)
                .padding(.leading, 19)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .background { card }
        }
    }

    private var divider: some View {
        Rectangle().fill(BridgePalette.line(scheme))
            .frame(height: 0.55)
            .padding(.leading, 57)
            .padding(.trailing, 17)
            .accessibilityHidden(true)
    }

    private func settingRow(_ title: LocalizedStringKey, icon: String, color: Color, value: String? = nil,
                            positive: Bool = false, disclosure: Bool = false) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.white)
                .frame(width: 31, height: 31)
                .background { RoundedRectangle(cornerRadius: 7).fill(color) }
                .accessibilityHidden(true)
            Text(title).foregroundStyle(.primary)
            Spacer(minLength: 5)
            if let value {
                Text(value).font(.subheadline)
                    .foregroundStyle(positive ? Self.positive : .secondary)
                    .multilineTextAlignment(.trailing)
            }
            if disclosure {
                Image(systemName: "chevron.forward").font(.caption.weight(.medium))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }
}
