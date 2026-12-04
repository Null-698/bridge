import AVFoundation
import SwiftUI
import UIKit
import VisionKit

struct BridgeSetupView: View {
    let relay: Relay
    let onFinish: () -> Void
    @Environment(\.openURL) private var openURL
    @AppStorage("bridgeSetupStage") private var stage: Stage = .welcome
    @State private var alertsResult: String?
    @State private var microphoneResult: LocalizedStringKey?

    private enum Stage: Int {
        case welcome, connect, permissions, ready

        var title: LocalizedStringKey {
            switch self {
            case .welcome: "Welcome to Bridge"
            case .connect: "Connect your Android"
            case .permissions: "Set up your iPhone"
            case .ready: "Your phones are ready"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ProgressView(value: Double(stage.rawValue + 1), total: 4)
                        .accessibilityLabel("Setup progress")
                    stageContent
                }
                if stage == .connect {
                    BridgePairingControls(relay: relay)
                }
            }
            .navigationTitle(stage.title)
            .navigationBarTitleDisplayMode(.large)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                footer
            }
            .toolbar {
                if stage != .welcome {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back", systemImage: "chevron.backward") { back() }
                    }
                }
                if stage != .ready {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Set Up Later", action: finish)
                    }
                }
            }
        }
        .tint(BridgePalette.accent)
    }

    @ViewBuilder
    private var stageContent: some View {
        switch stage {
        case .welcome:
            VStack(spacing: 8) {
                AndroidDevicePreview()
                    .frame(height: 164)
                Text("Drag to rotate")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
            Text("Use your Android SIM for calls and texts on this iPhone. The phones connect directly over an encrypted link.")
            Button("App Language", systemImage: "globe", action: openSettings)
        case .connect:
            Label("Open Bridge on your Android phone and start the relay.", systemImage: "1.circle")
            Label("Show its pairing code, then scan it here or enter the key.", systemImage: "2.circle")
        case .permissions:
            Button("Enable Alerts", systemImage: "bell") {
                Task { alertsResult = await relay.enableAlerts() ? String(localized: "Alerts enabled.") : relay.status }
            }
            if let alertsResult {
                Text(alertsResult).font(.footnote).foregroundStyle(.secondary)
            }
            Text("Alerts let you see incoming calls and texts on your iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Enable Microphone", systemImage: "mic") {
                Task {
                    let allowed = await AVAudioApplication.requestRecordPermission()
                    microphoneResult = allowed ? "Microphone enabled." : "Allow microphone access in iPhone Settings to talk on calls."
                }
            }
            if let microphoneResult {
                Text(microphoneResult).font(.footnote).foregroundStyle(.secondary)
            }
            Text("Microphone access lets you speak through your iPhone during a relayed call.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .ready:
            if relay.paired {
                Label("Android paired", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Keep Bridge running on Android. Call a number from Keypad or open Messages to use your Android SIM.")
                NavigationLink {
                    BridgeAudioSetupTest(relay: relay)
                } label: {
                    Label("Test Call Audio", systemImage: "waveform")
                }
            } else {
                Text("Pair again from Settings when both phones are nearby.")
            }
        }
    }

    private var footer: some View {
        Button(action: advance) {
            Text(stage == .ready ? "Open Bridge" : "Continue")
                .frame(maxWidth: .infinity)
        }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .frame(maxWidth: .infinity)
            .disabled(stage == .connect && !relay.connected)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
    }

    private func advance() {
        if stage == .ready {
            finish()
        } else if let next = Stage(rawValue: stage.rawValue + 1) {
            stage = next
        }
    }

    private func back() {
        if let previous = Stage(rawValue: stage.rawValue - 1) { stage = previous }
    }

    private func finish() {
        stage = .welcome
        onFinish()
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

struct BridgePairingView: View {
    let relay: Relay
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                BridgePairingControls(relay: relay)
                Section {
                    Button("Enable iPhone alerts", systemImage: "bell") { Task { await relay.enableAlerts() } }
                }
            }
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct BridgePairingControls: View {
    let relay: Relay
    @State private var key = ""
    @State private var confirmingForget = false
    @State private var scanning = false
    @State private var scannerUnavailable = false
    @State private var scannedCode: String?
    @State private var openingPicker = false

    private var normalizedKey: String {
        (scannedCode ?? key).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Section {
            Label(relay.status, systemImage: relay.connected ? "checkmark.circle.fill" : "circle.dashed")
                .accessibilityIdentifier("connection-status")
            if !relay.connected {
                if scannedCode != nil {
                    Label("Pairing code scanned", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                    Button("Enter a key instead") { scannedCode = nil }
                } else {
                    SecureField("Android pairing key", text: $key)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(.body, design: .monospaced))
                }
            }
            if relay.paired {
                if !relay.connected {
                    Button("Reconnect", systemImage: "arrow.clockwise") { relay.reconnect(code: normalizedKey) }
                }
                Button("Forget Android", role: .destructive) { confirmingForget = true }
            } else {
                Button("Scan pairing QR code", systemImage: "qrcode.viewfinder", action: scan)
                Button(relay.usesSystemPicker ? LocalizedStringKey("Choose Android accessory") : LocalizedStringKey("Pair Android"),
                       systemImage: "iphone.radiowaves.left.and.right", action: pair)
                    .disabled(!relay.pickerReady || openingPicker || (try? Wire(code: normalizedKey)) == nil)
            }
        } footer: {
            if !relay.paired {
                Text("Keep both phones nearby with Bluetooth on.")
            }
        }
        .sheet(isPresented: $scanning) {
            BridgePairingCamera { code in
                scannedCode = code
                key = ""
                scanning = false
            }
        }
        .onChange(of: relay.connected) { _, connected in
            if connected {
                key = ""
                scannedCode = nil
            }
        }
        .alert("QR scanner unavailable", isPresented: $scannerUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow camera access in iPhone Settings or enter the pairing key manually.")
        }
        .confirmationDialog("Forget Android and clear this feed?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget and clear", role: .destructive) { Task { await relay.forget() } }
        }
    }

    private func scan() {
        Task {
            if DataScannerViewController.isSupported,
               await AVCaptureDevice.requestAccess(for: .video),
               DataScannerViewController.isAvailable {
                scanning = true
            } else {
                scannerUnavailable = true
            }
        }
    }

    private func pair() {
        let code = normalizedKey
        guard relay.pickerReady, !relay.paired, !openingPicker, (try? Wire(code: code)) != nil else { return }
        openingPicker = true
        Task {
            defer { openingPicker = false }
            await relay.pair(code: code)
        }
    }
}


private struct BridgeAudioSetupTest: View {
    let relay: Relay
    @AppStorage("callAudioTransport") private var transport: VoiceTransport = .bluetooth
    @State private var microphoneTask: Task<Void, Never>?
    @State private var microphoneAttempt: UUID?
    @State private var heardMicrophone = false
    @State private var microphoneStatus: LocalizedStringKey?
    @State private var startedCallAudio = false
    @State private var heardCaller = false
    @State private var callerHeardMe = false

    var body: some View {
        Form {
            Section("iPhone microphone") {
                Text("Speak normally for a few seconds. Bridge checks the input level on this iPhone.")
                Button("Check Microphone", systemImage: "mic") {
                    microphoneTask = Task { await checkMicrophone() }
                }
                .disabled(microphoneTask != nil || relay.activeCall != nil || relay.audioRequested)
                if let microphoneStatus {
                    Text(microphoneStatus).foregroundStyle(.secondary)
                }
            }
            Section("Live call") {
                if !relay.connected {
                    Label("Connect to Android first.", systemImage: "exclamationmark.circle")
                } else if !relay.canRootAudio {
                    Label("Enable root audio or connect the audio helper in Bridge on Android.",
                          systemImage: "exclamationmark.circle")
                } else if relay.activeCall == nil {
                    Text("Place a short call to someone you know on Android. Come back here when they answer.")
                } else {
                    Picker("Connection", selection: $transport) {
                        ForEach(VoiceTransport.allCases) { option in Text(option.title).tag(option) }
                    }
                    .disabled(relay.audioRequested)
                    Button("Use iPhone Audio", systemImage: "waveform") {
                        startedCallAudio = true
                        Task { await relay.startCallAudio(transport: transport) }
                    }
                    .disabled(relay.audioRequested || microphoneTask != nil)
                    if let status = relay.audioStatus {
                        Text(status).foregroundStyle(.secondary)
                    }
                    if relay.audioRunning {
                        let route = AVAudioSession.sharedInstance().currentRoute
                        LabeledContent("iPhone input", value: route.inputs.map(\.portName).joined(separator: ", "))
                        LabeledContent("iPhone output", value: route.outputs.map(\.portName).joined(separator: ", "))
                        Toggle("I can hear the other person", isOn: $heardCaller)
                        Toggle("The other person can hear me", isOn: $callerHeardMe)
                        if heardCaller && callerHeardMe {
                            Label("Both directions confirmed", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
        }
        .navigationTitle("Test Call Audio")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: relay.audioRunning) { _, running in
            if !running {
                heardCaller = false
                callerHeardMe = false
            }
        }
        .onDisappear {
            microphoneTask?.cancel()
            if startedCallAudio && relay.audioRequested { relay.leaveCallAudio() }
        }
    }

    @MainActor
    private func checkMicrophone() async {
        defer { microphoneTask = nil }
        guard await AVAudioApplication.requestRecordPermission() else {
            microphoneStatus = "Allow microphone access in iPhone Settings."
            return
        }
        guard !Task.isCancelled, relay.activeCall == nil, !relay.audioRequested else { return }
        let session = AVAudioSession.sharedInstance()
        let engine = AVAudioEngine()
        let attempt = UUID()
        var activated = false
        var installed = false
        microphoneAttempt = attempt
        heardMicrophone = false
        defer {
            microphoneAttempt = nil
            if installed { engine.inputNode.removeTap(onBus: 0) }
            engine.stop()
            if activated && !relay.audioRequested && relay.activeCall == nil {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            activated = true
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                microphoneStatus = "No iPhone microphone input is available."
                return
            }
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                guard let samples = buffer.floatChannelData?.pointee else { return }
                for index in 0..<Int(buffer.frameLength) where abs(samples[index]) >= 0.015 {
                    Task { @MainActor in
                        if microphoneAttempt == attempt { heardMicrophone = true }
                    }
                    return
                }
            }
            installed = true
            try engine.start()
            microphoneStatus = "Listening for microphone input…"
            try await Task.sleep(for: .seconds(4))
            microphoneStatus = heardMicrophone ? "Microphone input detected." : "No input detected. Speak closer and try again."
        } catch is CancellationError {
            return
        } catch {
            microphoneStatus = "Couldn’t start the iPhone microphone."
        }
    }
}
