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
    private(set) var pendingAnswer: String?
    private(set) var pendingSMS: String?
    private(set) var callResult: String?
    private(set) var smsResult: String?

    @ObservationIgnored private let accessories = ASAccessorySession()
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var device: CBPeripheral?
    @ObservationIgnored private var writeCharacteristic: CBCharacteristic?
    @ObservationIgnored private var voiceWriteCharacteristic: CBCharacteristic?
    @ObservationIgnored private var voiceSubscribed = false
    @ObservationIgnored private var androidBluetoothAudio = false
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
        accessories.activate(on: .main) { [weak self] event in
            MainActor.assumeIsolated { self?.accessoryEvent(event) }
        }
    }

    func pair(code: String) async {
        guard pickerReady, !paired else { return }
        let key = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        do {
            wire = try Wire(code: key)
            try PairingKey.write(key)
        } catch {
            status = "Enter the 32-character pairing key shown in Bridge on Android."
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
        if let accessory = accessories.accessories.first(where: { $0.bluetoothIdentifier == previous }) {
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
        if let device { central?.cancelPeripheralConnection(device) }
        device = nil
        resetLink()
        PairingKey.erase()
        wire = nil
        paired = false
        pendingAnswer = nil
        pendingSMS = nil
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

    func enableAlerts() async {
        do {
            let approved = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            if !approved { status = "Enable Bridge alerts in Settings → Notifications." }
        } catch {
            status = "Couldn’t request notification permission."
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

    func answerCall() {
        guard connected, canAnswer, let ringingCall else { return }
        _ = callCommand("answer", callId: ringingCall, label: "Asking Android to answer…")
    }

    func endCall() {
        guard connected, canAnswer, let activeCall else { return }
        _ = callCommand("hangup", callId: activeCall, label: "Asking Android to end the call…")
    }

    func dial(_ rawNumber: String) -> Bool {
        guard connected, canDial, activeCall == nil, ringingCall == nil,
              let number = Self.phoneNumber(rawNumber) else { return false }
        return callCommand("dial", number: number, label: "Asking Android to dial…")
    }

    private func callCommand(_ command: String, callId: String? = nil, number: String? = nil, label: String) -> Bool {
        guard pendingAnswer == nil else { return false }
        let request = UUID().uuidString
        guard send(command, number: number, callId: callId, request: request) else { return false }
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
                  device.maximumWriteValueLength(for: .withoutResponse) >= Self.voicePacketSize else {
                audioStatus = "Bluetooth audio needs both apps updated and a compatible link. Reconnect or choose Wi-Fi."
                return
            }
        }
        let attempt = UUID().uuidString
        audioAttempt = attempt
        audioTransport = transport
        audioRequested = true
        audioCall = activeCall
        audioStatus = "Getting the iPhone microphone ready…"
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard connected, audioAttempt == attempt, self.activeCall == activeCall else { return }
        guard microphone else {
            stopAudio("Allow microphone access in iPhone Settings to use call audio.", tellAndroid: false)
            return
        }
        guard send("audio_start", callId: activeCall, transport: transport, audioID: attempt) else {
            stopAudio("Android disconnected before audio could start.", tellAndroid: false)
            return
        }
        audioStatus = "Connecting call audio over \(transport.title)…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !self.audioRunning, self.audioAttempt == attempt else { return }
            self.stopAudio("Android didn’t start call audio. Check the root prompt.", tellAndroid: true)
        }
    }

    func toggleMicrophone() {
        guard audioRunning, let audio else { return }
        microphoneMuted.toggle()
        audio.microphoneMuted = microphoneMuted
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
        stopAudio("Use the Android phone for call audio.", tellAndroid: true)
    }

    private func stopAudio(_ status: String?, tellAndroid: Bool) {
        let call = audioCall
        let attempt = audioAttempt
        audio?.stop()
        audio = nil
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
            let link = try VoiceLink(key: key, transport: transport) { [weak self] reason in
                self?.stopAudio(reason, tellAndroid: true)
            }
            audio = link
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

    func sendSMS(to rawNumber: String, body: String) -> Bool {
        guard connected, canSendSMS, pendingSMS == nil else { return false }
        guard let number = Self.phoneNumber(rawNumber),
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, body.utf16.count <= 900 else {
            return false
        }
        let request = UUID().uuidString
        guard send("send_sms", body: body, number: number, request: request) else { return false }
        pendingSMS = request
        smsResult = "Sending from Android…"
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard let self, self.pendingSMS == request else { return }
            self.pendingSMS = nil
            self.smsResult = "No send result yet. Check Android before retrying."
        }
        return true
    }

    func syncContacts() {
        guard connected, !syncing, !syncingHistory else { return }
        syncing = true
        send("contacts")
        syncDeadline?.cancel()
        syncDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self, self.syncing else { return }
            self.pendingContacts = nil
            self.syncing = false
            self.status = "Contact sync timed out. Try again with the phones nearby."
        }
    }

    func syncHistory() {
        guard connected, !syncing, !syncingHistory, send("history") else { return }
        syncingHistory = true
        syncDeadline?.cancel()
        syncDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(90))
            guard !Task.isCancelled, let self, self.syncingHistory else { return }
            self.pendingHistory = nil
            self.syncingHistory = false
            self.status = "History sync timed out. Try again with the phones nearby."
        }
    }

    private func prepareCentral() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "app.localbridge.companion.central",
            CBCentralManagerOptionShowPowerAlertKey: false
        ])
    }

    private func findApprovedDevice() {
        guard !suspendedForError, let central, central.state == .poweredOn, let id = approvedID else { return }
        if let device, device.identifier == id {
            connect(device)
        } else if let known = central.retrievePeripherals(withIdentifiers: [id]).first {
            connect(known)
        } else {
            status = "Waiting for the Android relay"
            central.scanForPeripherals(withServices: [Self.service])
        }
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard peripheral.identifier == approvedID else { return }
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
        connected = false
        canAnswer = false
        canSendSMS = false
        canDial = false
        canRootAudio = false
        activeCall = nil
        stopAudio(audioRequested ? "Bluetooth disconnected. Use Android for calls." : nil, tellAndroid: false)
        ringingCall = nil
        syncing = false
        syncingHistory = false
        writeCharacteristic = nil
        voiceWriteCharacteristic = nil
        voiceSubscribed = false
        androidBluetoothAudio = false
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
            canAnswer = packet.canAnswer == true
            canSendSMS = packet.canSendSMS == true
            canDial = packet.canDial == true
            canRootAudio = packet.canRootAudio == true
            androidBluetoothAudio = packet.bluetoothAudio == true
            connected = true
            status = "Connected to Android"
            return
        }
        switch packet.kind {
        case "sms", "call":
            try storeEvent(packet)
        case "call_state":
            ringingCall = packet.callId
            activeCall = packet.activeCall
            if audioRequested && audioCall != activeCall { stopAudio(nil, tellAndroid: false) }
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
            if packet.request == pendingSMS, pendingSMS != nil {
                pendingSMS = nil
                smsResult = packet.body
            }
            try storeEvent(packet)
        case "contacts_start":
            if syncing { pendingContacts = [] }
        case "contact":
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
            status = "Synced \(contacts.count) contact entries"
        case "history_start":
            if syncingHistory { pendingHistory = [] }
        case "history_row":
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
            status = "Synced \(history.count) history entries"
        case "notice":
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
            if event.kind == "sms" || (event.kind == "call" && currentCall) { notify(event) }
        }
        send("ack", id: id)
    }

    private func notify(_ event: RelayEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.kind == "call" ? "Android phone is ringing" : "New SMS on Android"
        content.body = "Open Bridge to view the update."
        content.sound = .default
        if event.kind == "call", canAnswer {
            content.categoryIdentifier = "bridge-call"
        }
        let request = UNNotificationRequest(identifier: event.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    @discardableResult
    private func send(_ kind: String, id: String? = nil, body: String? = nil, number: String? = nil,
                      challenge: String? = nil, callId: String? = nil, request: String? = nil,
                      transport: VoiceTransport? = nil, audioID: String? = nil) -> Bool {
        guard let wire, let device, let writeCharacteristic else { return false }
        do {
            let packet = Packet(kind: kind, session: session, seq: sendSequence + 1, id: id,
                                body: body, number: number, challenge: challenge, callId: callId, request: request,
                                audioTransport: transport?.rawValue, audioID: audioID)
            let data = try wire.seal(packet)
            let limit = max(1, min(20, device.maximumWriteValueLength(for: .withResponse)))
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

    private func stopLink(_ message: String) {
        status = message
        suspendedForError = true
        retry?.cancel()
        resetLink()
        if let device { central?.cancelPeripheralConnection(device) }
    }
}

extension Relay: CBCentralManagerDelegate {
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
        guard peripheral.identifier == approvedID else { return }
        central.stopScan()
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == approvedID else { return }
        retryConnection()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == approvedID else { return }
        resetLink()
        if !suspendedForError {
            status = "Waiting for the Android relay"
            retryConnection()
        }
    }
}

extension Relay: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral.identifier == approvedID else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            stopLink("The approved accessory doesn’t offer the Bridge service.")
            return
        }
        peripheral.discoverCharacteristics([Self.inboxUUID, Self.events, Self.voiceWrite, Self.voiceEvents], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral.identifier == approvedID else { return }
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
        guard peripheral.identifier == approvedID else { return }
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
