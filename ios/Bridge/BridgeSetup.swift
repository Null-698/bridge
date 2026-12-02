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
    @State private var pairAfterScan = false

    private var normalizedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Section {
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
                    Button("Reconnect", systemImage: "arrow.clockwise") { relay.reconnect(code: normalizedKey) }
                }
                Button("Forget Android", role: .destructive) { confirmingForget = true }
            } else {
                Button("Scan pairing QR code", systemImage: "qrcode.viewfinder", action: scan)
                Button(relay.usesSystemPicker ? LocalizedStringKey("Choose Android accessory") : LocalizedStringKey("Pair Android"),
                       systemImage: "iphone.radiowaves.left.and.right", action: pair)
                    .disabled(!relay.pickerReady || normalizedKey.count != 32)
            }
        } footer: {
            if !relay.paired {
                Text("Keep both phones nearby with Bluetooth on.")
            }
        }
        .sheet(isPresented: $scanning, onDismiss: {
            if pairAfterScan {
                pairAfterScan = false
                pair()
            }
        }) {
            PairingScanner {
                key = $0
                pairAfterScan = true
                scanning = false
            }
            .ignoresSafeArea()
        }
        .onChange(of: relay.connected) { _, connected in
            if connected { key = "" }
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
        guard relay.pickerReady, !relay.paired, normalizedKey.count == 32 else { return }
        let code = normalizedKey
        Task { await relay.pair(code: code) }
    }
}
