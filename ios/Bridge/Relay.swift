import AccessorySetupKit
import AVFAudio
import CoreBluetooth
import Foundation
import Observation
import UIKit
import UserNotifications

@MainActor
@Observable
final class Relay: NSObject {
    static let shared = Relay()
    private static let service = CBUUID(string: "FC8CBE53-DAE4-4DAE-A19A-5FE64D91C37E")
    private static let inboxUUID = CBUUID(string: "FC8CBE54-DAE4-4DAE-A19A-5FE64D91C37E")
    private static let events = CBUUID(string: "FC8CBE55-DAE4-4DAE-A19A-5FE64D91C37E")
    private static let voiceWrite = CBUUID(string: "FC8CBE56-DAE4-4DAE-A19A-5FE64D91C37E")
    private static let voiceEvents = CBUUID(string: "FC8CBE57-DAE4-4DAE-A19A-5FE64D91C37E")
    private static let voicePacketSize = BluetoothVoiceCodec.frameBytes + 25
    private static let peerPreference = "approvedAndroid"

    private(set) var status = "Waiting for setup"
    private(set) var store = RelayStore.load()
    private(set) var pickerReady = false
    private(set) var connected = false
    private(set) var syncing = false
    private(set) var syncingHistory = false
    private(set) var paired = false
    private(set) var canAnswer = false
    private(set) var canSendSMS = false
    private(set) var canDial = false
    private(set) var canRootAudio = false
    private(set) var activeCall: String?
    private(set) var audioStatus: String?
    private(set) var audioRunning = false
    private(set) var audioRequested = false
    private(set) var microphoneMuted = false
    private(set) var speakerEnabled = false
    private(set) var ringingCall: String?
    private(set) var incomingNumber: String?
    private(set) var incomingName: String?
    private(set) var callWaiting = false
    private(set) var canManageCalls = false
    private(set) var phoneCalls: [PhoneCall] = []
    private(set) var pendingAnswer: String?
    private(set) var pendingSMS: String?
    private(set) var callResult: String?
    private(set) var smsResult: String?
    private(set) var sims: [SIM] = []
    private(set) var callAccounts: [CallAccount] = []
    private(set) var battery: Int?
    private(set) var charging = false
    private(set) var canRing = false
    private(set) var canFiles = false
    @ObservationIgnored lazy var files = FileDesk(relay: self)
    private(set) var canUssd = false
    private(set) var hotspotName: String?
    private(set) var hotspotPassword: String?
    private(set) var photoResult: String?
    @ObservationIgnored private var requestedPhoto: String?
    private(set) var deviceResult: String?

    @ObservationIgnored private var deviceRequest: String?
    @ObservationIgnored private var lastBattery: Int?
    @ObservationIgnored private var hasConnected = false

    @ObservationIgnored private lazy var systemCalls = SystemCalls(relay: self)
    @ObservationIgnored private var systemAudio = false
    @ObservationIgnored private var nativeCallFailures: Set<String> = []

    @ObservationIgnored private var accessorySession: AnyObject?
    @ObservationIgnored private var legacyKey: String?
    @ObservationIgnored private var skippedDevices: Set<UUID> = []
    @ObservationIgnored private var pairingDeadline: Task<Void, Never>?

    @available(iOS 18.0, *)
    private var accessories: ASAccessorySession {
        if let session = accessorySession as? ASAccessorySession { return session }
        let session = ASAccessorySession()
        accessorySession = session
        return session
    }

    var usesSystemPicker: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var device: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var voiceWriteCharacteristic: CBCharacteristic?
    @ObservationIgnored private var voiceSubscribed = false
    @ObservationIgnored private var androidBluetoothAudio = false
    @ObservationIgnored private var negotiatedOpus = false
    @ObservationIgnored private var wire: Wire?
    @ObservationIgnored private var frame = InboundFrame()
    @ObservationIgnored private var session = ""
    @ObservationIgnored private var challenge = ""
    @ObservationIgnored private var sendSequence = 0
    @ObservationIgnored private var receiveSequence = 0
    @ObservationIgnored private var writes: [Data] = []
    @ObservationIgnored private var writing = false
    @ObservationIgnored private var pendingContacts: [Contact]?
    @ObservationIgnored private var pendingHistory: [HistoryItem]?
    @ObservationIgnored private var syncDeadline: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var suspendedForError = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var audio: VoiceLink?
    @ObservationIgnored private var audioCall: String?
    @ObservationIgnored private var audioTransport: VoiceTransport?
    @ObservationIgnored private var preferredCallTransport: VoiceTransport?
    @ObservationIgnored private var audioAttempt: String?

    private var approvedID: UUID? {
        UserDefaults.standard.string(forKey: Self.peerPreference).flatMap(UUID.init(uuidString:))
    }

    func start() {
        guard !started else { return }
        started = true
        if let code = PairingKey.read(), let savedWire = try? Wire(code: code), approvedID != nil {
            wire = savedWire
            paired = true
            prepareCentral()
        }
        if #available(iOS 18.0, *) {
            accessories.activate(on: .main) { [weak self] event in
                MainActor.assumeIsolated { self?.accessoryEvent(event) }
            }
        } else {
            pickerReady = true
        }
    }

    func pair(code: String) async {
        guard pickerReady, !paired else { return }
        let key = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        do {
            wire = try Wire(code: key)
        } catch {
            status = "Enter the 32-character pairing key shown in Bridge on Android."
            return
        }
        guard #available(iOS 18.0, *) else {
            startLegacyPairing(key)
            return
        }
        do {
            try PairingKey.write(key)
        } catch {
            status = "iPhone couldn’t save the pairing key."
            return
        }
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothServiceUUID = Self.service
        descriptor.bluetoothServiceDataBlob = Data([0x42, 0x01])
        descriptor.bluetoothServiceDataMask = Data([0xff, 0xff])
        let image = UIImage(systemName: "iphone.radiowaves.left.and.right") ?? UIImage()
        let item = ASPickerDisplayItem(name: "Bridge Android", productImage: image, descriptor: descriptor)
        do {
            try await accessories.showPicker(for: [item])
        } catch {
            status = "Couldn’t open the accessory picker. Start the Android relay and try again."
        }
    }

    private func startLegacyPairing(_ key: String) {
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        resetLink()
        skippedDevices.removeAll()
        legacyKey = key
        suspendedForError = false
        status = "Looking for a Bridge relay"
        prepareCentral()
        findApprovedDevice()
        pairingDeadline?.cancel()
        pairingDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, legacyKey != nil else { return }
            legacyKey = nil
            wire = nil
            central?.stopScan()
            if let device { central?.cancelPeripheralConnection(device) }
            device = nil
            resetLink()
            status = "Couldn’t verify an Android relay. Check the pairing key and try again."
        }
    }

    @available(iOS 18.0, *)
    private func accessoryEvent(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated:
            pickerReady = true
            if paired { findApprovedDevice() }
        case .accessoryAdded:
            guard let id = event.accessory?.bluetoothIdentifier, wire != nil else { return }
            if let device, device.identifier != id {
                central?.cancelPeripheralConnection(device)
                self.device = nil
                resetLink()
            }
            UserDefaults.standard.set(id.uuidString, forKey: Self.peerPreference)
            paired = true
            suspendedForError = false
            prepareCentral()
            findApprovedDevice()
        case .accessoryRemoved:
            if event.accessory?.bluetoothIdentifier == approvedID { clearPairing() }
        default:
            break
        }
    }

    func reconnect(code: String) {
        if !code.isEmpty {
            let key = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            do {
                let replacement = try Wire(code: key)
                try PairingKey.write(key)
                wire = replacement
            } catch {
                status = "Enter the pairing key shown on Android."
                return
            }
        }
        suspendedForError = false
        if let device, device.state == .connected, !connected {
            central?.cancelPeripheralConnection(device)
        } else {
            findApprovedDevice()
        }
    }

    func forget() async {
        let previous = approvedID
        if #available(iOS 18.0, *), let accessory = accessories.accessories.first(where: { $0.bluetoothIdentifier == previous }) {
            do {
                try await accessories.removeAccessory(accessory)
            } catch {
                status = "Couldn’t remove the accessory. Try again in Bluetooth Settings."
                return
            }
        }
        clearPairing()
    }

    private func clearPairing() {
        retry?.cancel()
        pairingDeadline?.cancel()
        legacyKey = nil
        skippedDevices.removeAll()
        central?.stopScan()
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        resetLink()
        files.forget()
        PairingKey.erase()
        wire = nil
        paired = false
        pendingAnswer = nil
        pendingSMS = nil
        hasConnected = false
        lastBattery = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["bridge-separation"])
        callResult = nil
        smsResult = nil
        suspendedForError = false
        UserDefaults.standard.removeObject(forKey: Self.peerPreference)
        do {
            try RelayStore.erase()
            store = RelayStore()
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            status = "Waiting for setup"
        } catch {
            status = "Pairing removed. Bridge couldn’t clear the saved feed."
        }
    }

    @discardableResult
    func enableAlerts() async -> Bool {
        do {
            let approved = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            if !approved { status = "Enable Bridge alerts in Settings → Notifications." }
            return approved
        } catch {
            status = "Couldn’t request notification permission."
            return false
        }
    }

    func answerNotification(callID: String) async {
        for _ in 0..<15 {
            if connected, ringingCall == callID {
                answerCall()
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        callResult = "That Android call is no longer available to answer."
    }

    func nativeCallUnavailable(_ id: String) {
        guard ringingCall == id, nativeCallFailures.insert(id).inserted else { return }
        if let event = store.events.first(where: { $0.id == id }) { notify(event) }
    }

    func answerSystemCall(_ id: String) async -> Bool {
        await waitForPreviousCallAction()
        guard ringingCall == id, connected, canAnswer,
              callCommand("answer", callId: id, label: "Asking Android to answer…") else { return false }
        for _ in 0..<40 {
            if activeCall == id { return true }
            if ringingCall != id || !connected || pendingAnswer == nil { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return activeCall == id
    }

    private func stateOfCall(_ id: String) -> PhoneCall.State? {
        if let call = phoneCalls.first(where: { $0.id == id }) { return call.state }
        if activeCall == id { return .active }
        if ringingCall == id { return .ringing }
        return nil
    }

    private func identifier(for uuid: UUID) -> String? {
        (phoneCalls.map(\.id) + [ringingCall, activeCall].compactMap { $0 }).first { UUID(uuidString: $0) == uuid }
    }

    func endSystemCall(_ id: UUID) async -> Bool {
        await waitForPreviousCallAction()
        guard connected, canAnswer, let call = identifier(for: id) else { return false }
        guard callCommand("hangup", callId: call, label: "Asking Android to end the call…") else { return false }
        return await waitForCall(call, state: nil)
    }

    func setSystemCallHeld(_ id: UUID, held: Bool) async -> Bool {
        await waitForPreviousCallAction()
        guard connected, canManageCalls, let call = identifier(for: id) else { return false }
        let expected: PhoneCall.State = held ? .held : .active
        if stateOfCall(call) == expected { return true }
        guard requestHold(call, held: held) else { return false }
        return await waitForCall(call, state: expected)
    }

    private func waitForPreviousCallAction() async {
        for _ in 0..<10 {
            if pendingAnswer == nil || !connected { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func waitForCall(_ id: String, state: PhoneCall.State?) async -> Bool {
        for _ in 0..<38 {
            guard connected else { return false }
            if stateOfCall(id) == state { return true }
            if pendingAnswer == nil { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return connected && stateOfCall(id) == state
    }

    func systemCallFailed() {
        callResult = "iPhone couldn’t perform that call action."
    }

    func startSystemAudio() {
        guard systemCalls.audioActive, systemCalls.contains(activeCall),
              canRootAudio, AVAudioApplication.shared.recordPermission == .granted else { return }
        let choice = UserDefaults.standard.string(forKey: "callAudioTransport").flatMap(VoiceTransport.init(rawValue:)) ?? .bluetooth
        Task { await startCallAudio(transport: choice) }
    }

    func leaveSystemAudio() {
        if systemAudio { stopAudio("Use the Android phone for call audio.", tellAndroid: true) }
    }

    func answerCall() {
        guard connected, canAnswer, (!callWaiting || canManageCalls), let ringingCall else { return }
        if systemCalls.contains(ringingCall), let id = UUID(uuidString: ringingCall) {
            systemCalls.requestAnswer(id)
            return
        }
        _ = callCommand("answer", callId: ringingCall, label: "Asking Android to answer…")
    }

    func endCall() {
        if let id = ringingCall ?? activeCall { endCall(id) }
    }

    func endCall(_ call: String) {
        guard connected, canAnswer, (!callWaiting || canManageCalls), stateOfCall(call) != nil else { return }
        if systemCalls.contains(call), let id = UUID(uuidString: call) {
            systemCalls.requestEnd(id)
            return
        }
        _ = callCommand("hangup", callId: call, label: "Asking Android to end the call…")
    }

    func setCallHeld(_ call: PhoneCall, held: Bool) {
        guard connected, canManageCalls, call.canHold else { return }
        if systemCalls.contains(call.id), let id = UUID(uuidString: call.id) {
            systemCalls.requestHold(id, held: held)
            return
        }
        _ = requestHold(call.id, held: held)
    }

    private func requestHold(_ id: String, held: Bool) -> Bool {
        callCommand(held ? "hold" : "resume", callId: id,
                    label: held ? "Asking Android to hold the call…" : "Asking Android to resume the call…")
    }

    func dial(_ rawNumber: String, account: String? = nil) -> Bool {
        guard connected, canDial, activeCall == nil, ringingCall == nil,
              !phoneCalls.contains(where: { $0.state == .dialing }),
              let number = Self.phoneNumber(rawNumber) else { return false }
        return callCommand("dial", number: number, account: account, label: "Asking Android to dial…")
    }

    private func callCommand(_ command: String, callId: String? = nil, number: String? = nil, account: String? = nil, label: String) -> Bool {
        guard pendingAnswer == nil else { return false }
        let request = UUID().uuidString
        guard send(command, number: number, callId: callId, request: request, account: account) else { return false }
        pendingAnswer = request
        callResult = label
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard let self, self.pendingAnswer == request else { return }
            self.pendingAnswer = nil
            self.callResult = "No confirmation yet. Check the Android phone."
        }
        return true
    }

    private static func phoneNumber(_ raw: String) -> String? {
        let number = raw.filter { !" ()-".contains($0) }
        return number.range(of: #"^\+?[0-9]{3,20}$"#, options: .regularExpression) == nil ? nil : number
    }

    func startCallAudio(transport: VoiceTransport) async {
        guard connected, canRootAudio, !audioRequested, let activeCall else { return }
        if transport == .bluetooth {
            guard androidBluetoothAudio, voiceSubscribed, voiceWriteCharacteristic != nil, let device,
                  device.maximumWriteValueLength(for: .withoutResponse) >= (negotiatedOpus ? OpusVoiceCodec.frameBytes + 25 : Self.voicePacketSize) else {
                audioStatus = "Bluetooth audio needs both apps updated and a compatible link. Reconnect or choose Wi-Fi."
                return
            }
        }
        let managed = systemCalls.contains(activeCall)
        if managed && !systemCalls.audioActive {
            audioStatus = "Answer the call using the iPhone call controls first."
            return
        }
        let attempt = UUID().uuidString
        systemAudio = managed
        audioAttempt = attempt
        audioTransport = transport
        preferredCallTransport = transport
        audioRequested = true
        audioCall = activeCall
        audioStatus = "Getting the iPhone microphone ready…"
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard connected, audioAttempt == attempt, self.activeCall == activeCall else { return }
        guard microphone else {
            stopAudio("Allow microphone access in iPhone Settings to use call audio.", tellAndroid: false)
            return
        }
        guard send("audio_start", callId: activeCall, transport: transport, audioID: attempt, audioCodec: negotiatedOpus ? "opus" : nil) else {
            stopAudio("Android disconnected before audio could start.", tellAndroid: false)
            return
        }
        audioStatus = "Connecting call audio over \(transport.title)…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(40))
            guard let self, !self.audioRunning, self.audioAttempt == attempt else { return }
            self.stopAudio("Android didn’t start call audio. Check its selected audio method.", tellAndroid: true)
        }
    }

    func sendKeypadDigit(_ digit: Character) {
        if canManageCalls, let activeCall {
            _ = send("dtmf", body: String(digit), callId: activeCall)
        } else {
            audio?.sendKeypadDigit(digit)
        }
    }

    func sendSystemKeypadDigits(_ digits: String, call: UUID) -> Bool {
        guard canManageCalls, connected, let activeCall, UUID(uuidString: activeCall) == call,
              !digits.isEmpty, digits.count <= 16, digits.allSatisfy({ "0123456789*#".contains($0) }) else { return false }
        Task { [weak self] in
            for digit in digits {
                guard let self, self.activeCall == activeCall, self.connected else { return }
                self.sendKeypadDigit(digit)
                try? await Task.sleep(for: .milliseconds(220))
            }
        }
        return true
    }

    func toggleMicrophone() {
        guard audioRunning, let audio else { return }
        setMicrophoneMuted(!audio.microphoneMuted)
    }

    func setMicrophoneMuted(_ muted: Bool) {
        microphoneMuted = muted
        audio?.microphoneMuted = muted
    }

    func toggleSpeaker() {
        guard audioRunning, let audio else { return }
        do {
            try audio.setSpeaker(!speakerEnabled)
            speakerEnabled.toggle()
        } catch {
            audioStatus = "Couldn’t change the iPhone audio route."
        }
    }

    func leaveCallAudio() {
        preferredCallTransport = nil
        stopAudio("Use the Android phone for call audio.", tellAndroid: true)
    }

    private func stopAudio(_ status: String?, tellAndroid: Bool) {
        let call = audioCall
        let attempt = audioAttempt
        audio?.stop()
        audio = nil
        systemAudio = false
        audioCall = nil
        audioTransport = nil
        audioAttempt = nil
        audioRequested = false
        audioRunning = false
        microphoneMuted = false
        speakerEnabled = false
        audioStatus = status
        if tellAndroid, connected, let call { send("audio_stop", callId: call, audioID: attempt) }
    }

    private func openAudio(_ packet: Packet) {
        guard audioRequested, audio == nil, packet.activeCall == audioCall,
              matchesAudio(packet.audioID), let transport = audioTransport,
              (packet.audioTransport ?? "wifi") == transport.rawValue,
              let encoded = packet.audioKey, let key = Data(base64Encoded: encoded) else { return }
        do {
            let useOpus = packet.audioCodec == "opus"
            let requiredBytes = useOpus ? OpusVoiceCodec.frameBytes + 25 : Self.voicePacketSize
            if transport == .bluetooth, let device, device.maximumWriteValueLength(for: .withoutResponse) < requiredBytes {
                stopAudio("This link can’t carry the negotiated codec. Reconnect or choose Wi-Fi.", tellAndroid: true)
                return
            }
            let link = try VoiceLink(key: key, transport: transport, useOpus: useOpus, managedSession: systemAudio) { [weak self] reason in
                self?.stopAudio(reason, tellAndroid: true)
            }
            audio = link
            link.microphoneMuted = microphoneMuted
            if transport == .bluetooth {
                link.startBluetooth { [weak self] packet in
                    self?.sendBluetoothVoice(packet)
                }
            } else if let hosts = packet.hosts, let port = packet.port {
                try link.startWiFi(hosts: hosts, port: port)
            } else {
                stopAudio("The Android phone didn’t provide a Wi-Fi audio address.", tellAndroid: true)
            }
        } catch {
            stopAudio("The call audio link could not start.", tellAndroid: true)
        }
    }

    private func matchesAudio(_ id: String?) -> Bool {
        guard audioRequested else { return false }
        if let id { return id == audioAttempt }
        return !androidBluetoothAudio && audioTransport == .wifi
    }

    private func sendBluetoothVoice(_ packet: Data) {
        guard connected, audioTransport == .bluetooth, voiceSubscribed, let device,
              let voiceWriteCharacteristic, device.canSendWriteWithoutResponse,
              packet.count <= device.maximumWriteValueLength(for: .withoutResponse) else { return }
        device.writeValue(packet, for: voiceWriteCharacteristic, type: .withoutResponse)
    }

    func quickReply(_ body: String) -> Bool {
        guard (!callWaiting || canManageCalls), canAnswer, let ringingCall, let number = incomingNumber else { return false }
        return sendSMS(to: number, body: body, declining: ringingCall)
    }

    func sendSMS(to rawNumber: String, body: String, subscription: Int? = nil) -> Bool {
        sendSMS(to: rawNumber, body: body, subscription: subscription, declining: nil)
    }

    private func sendSMS(to rawNumber: String, body: String, subscription: Int? = nil, declining call: String?) -> Bool {
        guard connected, canSendSMS, pendingSMS == nil else { return false }
        guard let number = Self.phoneNumber(rawNumber),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, body.utf16.count <= 900 else {
            return false
        }
        let request = UUID().uuidString
        let message = OutgoingSMS(id: request, number: number, body: body, date: Date(), status: "Sending")
        var next = store
        next.outgoingSMS = Array(([message] + (store.outgoingSMS ?? [])).prefix(300))
        guard saveStore(next) else { return false }
        guard send(call == nil ? "send_sms" : "quick_reply", body: body, number: number, callId: call,
                   request: request, subscription: subscription) else {
            updateSentSMS(request, status: "Couldn’t send")
            return false
        }
        pendingSMS = request
        smsResult = "Sending from Android…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.pendingSMS == request else { return }
            self.pendingSMS = nil
            self.smsResult = "No send result yet. Check Android before retrying."
            self.updateSentSMS(request, status: "Unconfirmed")
        }
        return true
    }

    func markRead(_ key: String, through date: Date) {
        guard (store.smsRead?[key] ?? .distantPast) < date else { return }
        var next = store
        var read = next.smsRead ?? [:]
        read[key] = date
        next.smsRead = read
        _ = saveStore(next)
    }

    func saveDraft(_ key: String, body: String, subscription: Int?) {
        var next = store
        var drafts = next.drafts ?? [:]
        drafts[key] = body.isEmpty ? nil : String(body.prefix(900))
        next.drafts = drafts
        var sim = next.conversationSIM ?? [:]
        sim[key] = subscription
        next.conversationSIM = sim
        _ = saveStore(next)
    }

    func requestContactPhoto(_ number: String) {
        guard connected, let number = Self.phoneNumber(number), send("contact_photo", number: number) else { return }
        requestedPhoto = number
        photoResult = "Requesting contact photo…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, requestedPhoto == number else { return }
            requestedPhoto = nil
            photoResult = "Check that Android allows contact sharing."
        }
    }

    func toggleFavorite(_ number: String) {
        let key = MessageThread.key(number)
        var next = store
        var favorites = next.favorites ?? []
        if !favorites.insert(key).inserted { favorites.remove(key) }
        next.favorites = favorites
        _ = saveStore(next)
    }

    @discardableResult
    private func saveStore(_ next: RelayStore) -> Bool {
        do {
            try next.save()
            store = next
            return true
        } catch {
            status = "Bridge couldn’t save the update on this iPhone."
            return false
        }
    }

    private func updateSentSMS(_ id: String, status: String) {
        var next = store
        guard let index = next.outgoingSMS?.firstIndex(where: { $0.id == id }),
              next.outgoingSMS?[index].status != "Delivered" else { return }
        next.outgoingSMS?[index].status = status
        _ = saveStore(next)
    }

    func refreshDevice() {
        if connected { send("device_status") }
    }

    func stopHotspot() {
        if hotspotName != nil { send("hotspot_stop") }
    }

    func findAndroid() {
        guard canRing else { return }
        deviceCommand("find_phone", label: "Asking Android to ring…")
    }

    func runUSSD(_ code: String, subscription: Int?) {
        guard canUssd, code.range(of: #"^[*#][0-9*#]{1,29}#$"#, options: .regularExpression) != nil else {
            deviceResult = "Enter a valid carrier code, such as *123#."
            return
        }
        deviceCommand("ussd", body: code, subscription: subscription, label: "Waiting for carrier…")
    }

    private func deviceCommand(_ command: String, body: String? = nil, subscription: Int? = nil, label: String) {
        guard connected, deviceRequest == nil else { return }
        let request = UUID().uuidString
        guard send(command, body: body, request: request, subscription: subscription) else { return }
        deviceRequest = request
        deviceResult = label
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            guard let self, deviceRequest == request else { return }
            deviceRequest = nil
            deviceResult = "Android didn’t confirm the request."
        }
    }

    private func deviceAlert(_ id: String, title: String, body: String, delay: TimeInterval? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = delay.map { UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger), withCompletionHandler: nil)
    }

    func syncContacts() {
        guard connected, !syncing, !syncingHistory, send("contacts") else { return }
        syncing = true
        watchSyncProgress()
    }

    func syncHistory() {
        guard connected, !syncing, !syncingHistory, send("history") else { return }
        syncingHistory = true
        watchSyncProgress()
    }

    private func watchSyncProgress() {
        syncDeadline?.cancel()
        syncDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.syncing || self.syncingHistory else { return }
            self.status = self.syncing
                ? "Contact sync timed out. Try again with the phones nearby."
                : "History sync timed out. Try again with the phones nearby."
            self.pendingContacts = nil
            self.pendingHistory = nil
            self.syncing = false
            self.syncingHistory = false
        }
    }

    private func updateCapabilities(_ packet: Packet) {
        canFiles = packet.canFiles == true
        canAnswer = packet.canAnswer == true
        canSendSMS = packet.canSendSMS == true
        canDial = packet.canDial == true
        canRootAudio = packet.canRootAudio == true
        canManageCalls = packet.canManageCalls == true
        negotiatedOpus = packet.opusAudio == true
        androidBluetoothAudio = packet.bluetoothAudio == true
    }

    private func prepareCentral() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "app.localbridge.companion.central",
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    private func findApprovedDevice() {
        guard !suspendedForError, let central, central.state == .poweredOn else { return }
        guard let id = approvedID else {
            if legacyKey != nil && device == nil { central.scanForPeripherals(withServices: [Self.service]) }
            return
        }
        if let device, device.identifier == id {
            connect(device)
        } else if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)
        } else {
            status = "Waiting for the Android relay"
            central.scanForPeripherals(withServices: [Self.service])
        }
    }

    private func accepts(_ peripheral: CBPeripheral) -> Bool {
        peripheral.identifier == approvedID || (legacyKey != nil && device?.identifier == peripheral.identifier)
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard accepts(peripheral) else { return }
        device = peripheral
        peripheral.delegate = self
        if peripheral.state == .disconnected {
            status = "Waiting for the Android relay"
            central?.connect(peripheral)
        } else if peripheral.state == .connected && writeCharacteristic == nil {
            peripheral.discoverServices([Self.service])
        }
    }

    private func retryConnection() {
        guard paired, !suspendedForError else { return }
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.findApprovedDevice()
        }
    }

    private func resetLink() {
        systemCalls.finish(.failed)
        nativeCallFailures.removeAll()
        if connected, hasConnected, UserDefaults.standard.bool(forKey: "separationAlerts") {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["bridge-separation"])
            deviceAlert("bridge-separation", title: "Android disconnected",
                        body: "Check whether you’ve left your paired phone behind.", delay: 20)
        }
        connected = false
        sims = []
        callAccounts = []
        battery = nil
        charging = false
        hotspotName = nil
        hotspotPassword = nil
        files.disconnect()
        canFiles = false
        canRing = false
        canUssd = false
        canAnswer = false
        canSendSMS = false
        canDial = false
        canRootAudio = false
        activeCall = nil
        preferredCallTransport = nil
        stopAudio(audioRequested ? "Bluetooth disconnected. Use Android for calls." : nil, tellAndroid: false)
        ringingCall = nil
        incomingNumber = nil
        incomingName = nil
        callWaiting = false
        canManageCalls = false
        phoneCalls = []
        syncing = false
        syncingHistory = false
        writeCharacteristic = nil
        voiceWriteCharacteristic = nil
        voiceSubscribed = false
        androidBluetoothAudio = false
        negotiatedOpus = false
        frame = InboundFrame()
        session = ""
        challenge = ""
        sendSequence = 0
        receiveSequence = 0
        pendingContacts = nil
        pendingHistory = nil
        writes.removeAll()
        writing = false
        syncDeadline?.cancel()
    }

    private func receive(_ packet: Packet) throws {
        if session.isEmpty {
            guard packet.kind == "hello", !packet.session.isEmpty, packet.seq == 1 else { throw WireError.invalidFrame }
            session = packet.session
            receiveSequence = packet.seq
            challenge = UUID().uuidString
            send("auth", challenge: challenge)
            return
        }
        guard packet.session == session, packet.seq == receiveSequence + 1 else { throw WireError.invalidFrame }
        receiveSequence = packet.seq
        if !connected {
            guard packet.kind == "ready", packet.challenge == challenge else { throw WireError.invalidFrame }
            if let legacyKey, let device {
                try PairingKey.write(legacyKey)
                UserDefaults.standard.set(device.identifier.uuidString, forKey: Self.peerPreference)
                self.legacyKey = nil
                skippedDevices.removeAll()
                pairingDeadline?.cancel()
                paired = true
            }
            updateCapabilities(packet)
            connected = true
            hasConnected = true
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["bridge-separation"])
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["bridge-separation"])
            status = "Connected to Android"
            return
        }
        switch packet.kind {
        case "capabilities":
            updateCapabilities(packet)
        case "file_offer", "file_open", "file_status":
            files.handle(packet)
        case "sms", "call":
            try storeEvent(packet)
        case "device":
            sims = packet.sims ?? []
            callAccounts = packet.callAccounts ?? []
            battery = packet.battery
            charging = packet.charging == true
            canRing = packet.canRing == true
            canUssd = packet.canUssd == true
            hotspotName = packet.hotspotName
            hotspotPassword = packet.hotspotPassword
            if let level = battery, !charging {
                if level <= 15, (lastBattery ?? 100) > 15, UserDefaults.standard.bool(forKey: "batteryAlerts") {
                    deviceAlert("bridge-low-battery", title: "Android battery is low", body: "The paired phone is at \(level)%.")
                }
                lastBattery = level
            } else {
                lastBattery = nil
            }
        case "call_state":
            let previousActive = activeCall
            ringingCall = packet.callId
            incomingNumber = packet.number
            incomingName = packet.name
            callWaiting = packet.callWaiting == true
            activeCall = packet.activeCall
            if let calls = packet.phoneCalls {
                canManageCalls = canAnswer
                phoneCalls = calls
            } else {
                canManageCalls = false
                phoneCalls = []
            }
            if audioRequested && audioCall != activeCall { stopAudio(nil, tellAndroid: false) }
            let native = (!callWaiting || canManageCalls) && canAnswer && packet.callAlerts == true
                && UserDefaults.standard.bool(forKey: "nativeCalls")
            let incoming = native && !nativeCallFailures.contains(ringingCall ?? "") ? ringingCall : nil
            systemCalls.update(ringing: incoming, active: activeCall, calls: phoneCalls,
                               number: packet.number, name: packet.name, canManage: canManageCalls)
            if previousActive != activeCall, activeCall != nil {
                if systemCalls.contains(activeCall) {
                    startSystemAudio()
                } else if let transport = preferredCallTransport {
                    Task { await startCallAudio(transport: transport) }
                }
            }
            if phoneCalls.isEmpty && ringingCall == nil && activeCall == nil { preferredCallTransport = nil }
            if ringingCall == nil { nativeCallFailures.removeAll() }
        case "audio_offer":
            openAudio(packet)
        case "audio_state":
            guard matchesAudio(packet.audioID) else { break }
            if packet.audioEnded == true {
                if audioRequested { stopAudio(packet.body, tellAndroid: false) }
            } else if audioRequested {
                audioRunning = packet.audioRunning == true
                audioStatus = packet.body
            }
        case "command_result":
            if packet.request == pendingAnswer, pendingAnswer != nil {
                pendingAnswer = nil
                callResult = packet.body
            }
            if let request = packet.request, store.outgoingSMS?.contains(where: { $0.id == request }) == true {
                let sent = packet.success ?? (packet.body == "SMS sent from Android.")
                if packet.delivery == true {
                    if sent { updateSentSMS(request, status: "Delivered") }
                } else {
                    updateSentSMS(request, status: sent ? "Sent" : "Send failed")
                }
            }
            if packet.request == deviceRequest, deviceRequest != nil {
                deviceRequest = nil
                deviceResult = packet.body
            }
            if packet.request == pendingSMS, pendingSMS != nil, packet.delivery != true {
                pendingSMS = nil
                smsResult = packet.body
            }
            try storeEvent(packet)
        case "contact_photo":
            if let number = packet.number, number == requestedPhoto {
                requestedPhoto = nil
                if let encoded = packet.photo, let data = Data(base64Encoded: encoded), data.count <= 4_000, UIImage(data: data) != nil {
                    var next = store
                    var photos = next.contactPhotos ?? [:]
                    if photos.count >= 100, let oldest = photos.keys.sorted().first { photos.removeValue(forKey: oldest) }
                    photos[number] = data
                    next.contactPhotos = photos
                    photoResult = saveStore(next) ? nil : "iPhone couldn’t save the photo."
                } else {
                    photoResult = "Android has no photo available for this contact."
                }
            }
        case "contacts_start":
            if syncing { watchSyncProgress() }
            if syncing { pendingContacts = [] }
        case "contact":
            if syncing { watchSyncProgress() }
            if let number = packet.number, let name = packet.name, pendingContacts != nil {
                pendingContacts?.append(Contact(name: name, number: number))
            }
        case "contacts_end":
            guard let contacts = pendingContacts else { return }
            var next = store
            next.contacts = contacts
            try next.save()
            store = next
            pendingContacts = nil
            syncing = false
            syncDeadline?.cancel()
            status = "Synced \(contacts.count) contact entries"
        case "history_start":
            if syncingHistory { watchSyncProgress() }
            if syncingHistory { pendingHistory = [] }
        case "history_row":
            if syncingHistory { watchSyncProgress() }
            if let id = packet.id, let kind = packet.historyType, let time = packet.time, pendingHistory != nil {
                pendingHistory?.append(HistoryItem(id: id, type: kind, number: packet.number ?? "",
                                                   name: packet.name ?? "", body: packet.body ?? "",
                                                   date: Date(timeIntervalSince1970: time / 1000), duration: packet.duration))
            }
        case "history_end":
            guard let history = pendingHistory else { return }
            var next = store
            next.history = history.sorted(by: { $0.date > $1.date })
            try next.save()
            store = next
            pendingHistory = nil
            syncingHistory = false
            syncDeadline?.cancel()
            status = "Synced \(history.count) history entries"
        case "notice":
            if packet.request == "contacts" {
                pendingContacts = nil
                syncing = false
                syncDeadline?.cancel()
            } else if packet.request == "history" {
                pendingHistory = nil
                syncingHistory = false
                syncDeadline?.cancel()
            }
            if let text = packet.body { status = text }
            pendingContacts = nil
            pendingHistory = nil
            syncing = false
            syncingHistory = false
        default:
            break
        }
    }

    private func storeEvent(_ packet: Packet) throws {
        guard let id = packet.id, let time = packet.time else { throw WireError.invalidFrame }
        if !store.events.contains(where: { $0.id == id }) {
            let event = RelayEvent(id: id, kind: packet.kind, sender: packet.from ?? "",
                                   body: packet.body ?? "", date: Date(timeIntervalSince1970: time / 1000))
            var next = store
            next.events.insert(event, at: 0)
            next.events = Array(next.events.prefix(200))
            try next.save()
            store = next
            let currentCall = Date().timeIntervalSince(event.date) < 30
            if event.kind == "sms" || (event.kind == "call" && currentCall && !systemCalls.contains(id)) {
                notify(event)
            }
        }
        send("ack", id: id)
    }

    private func notify(_ event: RelayEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.kind == "call" ? "Android phone is ringing" : "New SMS on Android"
        content.body = "Open Bridge to view the update."
        if event.kind == "sms", UserDefaults.standard.bool(forKey: "otpAlerts"),
           event.body.range(of: #"(?i)\b(?:code|pin|otp|verification|passcode)\b"#, options: .regularExpression) != nil,
           let range = event.body.range(of: #"(?<![0-9])[0-9]{4,8}(?![0-9])"#, options: .regularExpression) {
            content.title = "Android verification code"
            content.body = String(event.body[range])
        }
        content.sound = .default
        if event.kind == "call", canAnswer && (!callWaiting || canManageCalls) {
            content.categoryIdentifier = "bridge-call"
        }
        let request = UNNotificationRequest(identifier: event.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func sendFile(_ kind: String, offer: FileOffer) -> Bool {
        connected && canFiles && send(kind, file: offer)
    }

    @discardableResult
    private func send(_ kind: String, id: String? = nil, body: String? = nil, number: String? = nil,
                      challenge: String? = nil, callId: String? = nil, request: String? = nil,
                      transport: VoiceTransport? = nil, audioID: String? = nil, account: String? = nil,
                      subscription: Int? = nil, file: FileOffer? = nil, audioCodec: String? = nil) -> Bool {
        guard let wire, let device, let writeCharacteristic else { return false }
        do {
            let packet = Packet(kind: kind, session: session, seq: sendSequence + 1, id: id,
                                body: body, number: number, challenge: challenge, callId: callId, request: request,
                                audioTransport: transport?.rawValue, audioID: audioID, audioCodec: audioCodec,
                                account: account, subscription: subscription, fileId: file?.id, fileName: file?.name, fileSize: file?.size)
            let data = try wire.seal(packet)
            let limit = max(1, min(244, device.maximumWriteValueLength(for: .withResponse)))
            writes += stride(from: 0, to: data.count, by: limit).map { offset in
                data.subdata(in: offset..<min(data.count, offset + limit))
            }
            sendSequence += 1
            writeNext(device, writeCharacteristic)
            return true
        } catch {
            stopLink("The relay couldn’t send an update.")
            return false
        }
    }

    private func writeNext(_ device: CBPeripheral, _ characteristic: CBCharacteristic) {
        guard !writing, !writes.isEmpty else { return }
        writing = true
        device.writeValue(writes.removeFirst(), for: characteristic, type: .withResponse)
    }

    private func advanceLegacyPairing() {
        if let device {
            skippedDevices.insert(device.identifier)
            central?.cancelPeripheralConnection(device)
        }
        device = nil
        resetLink()
        findApprovedDevice()
    }

    private func stopLink(_ message: String) {
        if legacyKey != nil {
            advanceLegacyPairing()
            return
        }
        status = message
        suspendedForError = true
        retry?.cancel()
        resetLink()
        if let device { central?.cancelPeripheralConnection(device) }
    }
}

extension Relay: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            findApprovedDevice()
        } else if central.state == .poweredOff {
            resetLink()
            status = "Bluetooth is off"
        } else if central.state == .unauthorized {
            status = "Bluetooth access is disabled in Settings."
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dictionary: [String: Any]) {
        guard let devices = dictionary[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let restored = devices.first(where: { $0.identifier == approvedID }) else { return }
        device = restored
        restored.delegate = self
        if restored.state == .connected {
            // A fresh session also covers a process killed midway through a framed event.
            central.cancelPeripheralConnection(restored)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        if peripheral.identifier != approvedID {
            guard legacyKey != nil, device == nil, !skippedDevices.contains(peripheral.identifier),
                  let data = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
                  data[Self.service]?.prefix(2) == Data([0x42, 0x01]) else { return }
            device = peripheral
        }
        central.stopScan()
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard accepts(peripheral) else { return }
        if legacyKey != nil { advanceLegacyPairing() } else { retryConnection() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard accepts(peripheral) else { return }
        if legacyKey != nil {
            advanceLegacyPairing()
            return
        }
        resetLink()
        if !suspendedForError {
            status = "Waiting for the Android relay"
            retryConnection()
        }
    }
}

extension Relay: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard accepts(peripheral) else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            stopLink("The approved accessory doesn’t offer the Bridge service.")
            return
        }
        peripheral.discoverCharacteristics([Self.inboxUUID, Self.events, Self.voiceWrite, Self.voiceEvents], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard accepts(peripheral) else { return }
        guard error == nil, let input = service.characteristics?.first(where: { $0.uuid == Self.inboxUUID }),
              let output = service.characteristics?.first(where: { $0.uuid == Self.events }) else {
            stopLink("The Android relay did not expose its sync channel.")
            return
        }
        writeCharacteristic = input
        voiceWriteCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.voiceWrite })
        peripheral.setNotifyValue(true, for: output)
        if let voiceOutput = service.characteristics?.first(where: { $0.uuid == Self.voiceEvents }) {
            peripheral.setNotifyValue(true, for: voiceOutput)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard accepts(peripheral) else { return }
        if characteristic.uuid == Self.voiceEvents {
            voiceSubscribed = error == nil && characteristic.isNotifying
            if !voiceSubscribed && audioTransport == .bluetooth {
                stopAudio("Bluetooth audio stopped.", tellAndroid: true)
            }
            return
        }
        guard characteristic.uuid == Self.events else { return }
        if error != nil || !characteristic.isNotifying { stopLink("Couldn’t subscribe to Android updates.") }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == approvedID, let value = characteristic.value, error == nil else { return }
        if characteristic.uuid == Self.voiceEvents {
            audio?.receiveBluetooth(value)
            return
        }
        guard characteristic.uuid == Self.events, let wire else { return }
        do {
            if let packet = try frame.add(value) { try receive(wire.open(packet)) }
        } catch {
            stopLink(connected ? "Couldn’t verify or save an Android update." : "Pairing key didn’t match. Check the key and reconnect.")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral.identifier == approvedID, characteristic.uuid == Self.inboxUUID else { return }
        writing = false
        if error == nil { writeNext(peripheral, characteristic) }
        else { stopLink("The Android relay didn’t accept an update.") }
    }
}
