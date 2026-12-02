import AVFAudio
import CryptoKit
import Foundation
import Network

private enum VoiceError: Error {
    case malformed, audioUnavailable
}

private final class VoiceDatagrams {
    static let frameBytes = 640
    static let hello: UInt8 = 0
    static let pcm: UInt8 = 1
    static let bye: UInt8 = 2
    private let key: SymmetricKey
    private let frameBytes: Int
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(key: Data, frameBytes: Int) {
        self.key = SymmetricKey(data: key)
        self.frameBytes = frameBytes
    }

    func seal(_ kind: UInt8, _ payload: Data = Data()) throws -> Data {
        sent += 1
        var sequence = sent.bigEndian
        let header = Data([kind]) + withUnsafeBytes(of: &sequence) { Data($0) }
        let nonce = try AES.GCM.Nonce(data: Data([0x42, 0x52, 0x44, 0x49]) + header.dropFirst())
        let box = try AES.GCM.seal(payload, using: key, nonce: nonce, authenticating: header)
        return header + box.ciphertext + box.tag
    }

    func open(_ data: Data) throws -> (kind: UInt8, payload: Data)? {
        guard data.count == 25 || data.count == 25 + frameBytes else { return nil }
        let header = Data(data.prefix(9))
        let kind = header[0]
        guard kind <= Self.bye, (kind == Self.pcm) == (data.count > 25) else { return nil }
        let sequence = header.dropFirst().reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard sequence > received else { return nil }
        let nonce = try AES.GCM.Nonce(data: Data([0x42, 0x52, 0x44, 0x41]) + header.dropFirst())
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: data.dropFirst(9).dropLast(16), tag: data.suffix(16))
        let payload = try AES.GCM.open(box, using: key, authenticating: header)
        received = sequence
        return (kind, payload)
    }
}

private final class MicrophoneEncoder {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private var pending = Data()

    init(input: AVAudioFormat, output: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: input, to: output) else { throw VoiceError.audioUnavailable }
        self.converter = converter
        self.format = output
    }

    func frames(from input: AVAudioPCMBuffer) -> [Data] {
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * ratio)) + 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return [] }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: buffer, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, let channel = buffer.floatChannelData?.pointee else { return [] }
        for index in 0..<Int(buffer.frameLength) {
            let sample = channel[index]
            let number = sample.isFinite ? Int16(min(32767, max(-32768, sample * 32768))) : 0
            let bits = UInt16(bitPattern: number)
            pending.append(UInt8(truncatingIfNeeded: bits))
            pending.append(UInt8(truncatingIfNeeded: bits >> 8))
        }
        var frames: [Data] = []
        while pending.count >= VoiceDatagrams.frameBytes {
            frames.append(Data(pending.prefix(VoiceDatagrams.frameBytes)))
            pending.removeFirst(VoiceDatagrams.frameBytes)
        }
        return frames
    }
}

enum VoiceTransport: String, CaseIterable, Identifiable {
    case bluetooth, wifi

    var id: Self { self }
    var title: String { self == .bluetooth ? "Bluetooth" : "Wi-Fi" }
}

@MainActor
final class VoiceLink {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format: AVAudioFormat
    private let wire: VoiceDatagrams
    private let opus: OpusVoiceCodec?
    private let transport: VoiceTransport
    private let managedSession: Bool
    private let onError: (String) -> Void
    private var candidates: [NWConnection] = []
    private var peer: NWConnection?
    private var bluetoothSender: ((Data) -> Void)?
    private var heartbeat: Task<Void, Never>?
    private var playing = false
    private var closed = false
    private var sessionActive = false
    private var tapInstalled = false
    var microphoneMuted = false
    private var queuedPlayback = 0
    private var prebuffer: [Data] = []
    private var playoutDeadline: Task<Void, Never>?
    private var lastPCM = 0.0
    private var jitter = 0.0
    private var keypadFrames: [Data] = []
    private var created = Date()
    private var lastReceived = Date()

    init(key: Data, transport: VoiceTransport, useOpus: Bool = false, managedSession: Bool, onError: @escaping (String) -> Void) throws {
        guard key.count == 16, let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else {
            throw VoiceError.malformed
        }
        self.transport = transport
        self.managedSession = managedSession
        let frameBytes: Int
        if useOpus {
            guard let opus = OpusVoiceCodec() else { throw VoiceError.audioUnavailable }
            self.opus = opus
            frameBytes = OpusVoiceCodec.frameBytes
        } else {
            self.opus = nil
            frameBytes = transport == .bluetooth ? BluetoothVoiceCodec.frameBytes : VoiceDatagrams.frameBytes
        }
        self.wire = VoiceDatagrams(key: key, frameBytes: frameBytes)
        self.format = format
        self.onError = onError
    }

    func startWiFi(hosts: [String], port: UInt16) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port != .any else { throw VoiceError.malformed }
        let addresses = hosts.prefix(8).compactMap { IPv4Address($0) }
        guard !addresses.isEmpty else { throw VoiceError.malformed }
        created = Date()
        lastReceived = created
        for address in addresses {
            let connection = NWConnection(host: .ipv4(address), port: port, using: .udp)
            candidates.append(connection)
            connection.start(queue: .main)
            receive(connection)
        }
        startHeartbeat()
    }

    func startBluetooth(sender: @escaping (Data) -> Void) {
        bluetoothSender = sender
        created = Date()
        lastReceived = created
        startHeartbeat()
    }

    private func startHeartbeat() {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.ping() else { return }
                try? await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func ping() -> Bool {
        guard !closed else { return false }
        if !playing && Date().timeIntervalSince(created) > 12 {
            fail(transport == .bluetooth
                 ? "Bluetooth audio could not connect. Reconnect or choose Wi-Fi."
                 : "Connect both phones to the same Wi-Fi or hotspot, and allow Local Network access on iPhone.")
            return false
        }
        if playing && Date().timeIntervalSince(lastReceived) > 6 {
            fail("The Android audio link timed out.")
            return false
        }
        if transport == .bluetooth {
            send(VoiceDatagrams.hello)
        } else {
            for connection in peer.map({ [$0] }) ?? candidates {
                if case .ready = connection.state { send(VoiceDatagrams.hello, over: connection) }
            }
        }
        return true
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            Task { @MainActor in
                guard let self, let connection, !self.closed else { return }
                if let error {
                    if self.peer === connection { self.fail("Local call audio stopped: \(error.localizedDescription)") }
                    return
                }
                if let data { self.incoming(data, from: connection) }
                if !self.closed && (self.peer == nil || self.peer === connection) {
                    self.receive(connection)
                }
            }
        }
    }

    func receiveBluetooth(_ data: Data) {
        guard transport == .bluetooth, bluetoothSender != nil, !closed else { return }
        incoming(data, from: nil)
    }

    private func incoming(_ data: Data, from connection: NWConnection?) {
        guard peer == nil || peer === connection else { return }
        if !playing && data.first != VoiceDatagrams.hello { return }
        guard let packet = try? wire.open(data) else { return }
        if !playing {
            guard packet.kind == VoiceDatagrams.hello else { return }
            if let connection {
                peer = connection
                for candidate in candidates where candidate !== connection { candidate.cancel() }
            }
            do {
                try startAudio()
            } catch {
                fail("The iPhone couldn’t start the microphone or speaker.")
                return
            }
        }
        lastReceived = Date()
        if packet.kind == VoiceDatagrams.pcm {
            let pcm: Data?
            if let opus { pcm = opus.decode(packet.payload) }
            else { pcm = transport == .bluetooth ? BluetoothVoiceCodec.decode(packet.payload) : packet.payload }
            if let pcm { queuePlayback(pcm) }
        }
        if packet.kind == VoiceDatagrams.bye { fail("Android ended the audio link.") }
    }

    private func startAudio() throws {
        let session = AVAudioSession.sharedInstance()
        if !managedSession {
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try session.setActive(true)
            sessionActive = true
        }
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let microphone = input.outputFormat(forBus: 0)
        guard microphone.sampleRate > 0, microphone.channelCount > 0 else { throw VoiceError.audioUnavailable }
        let encoder = try MicrophoneEncoder(input: microphone, output: format)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        input.installTap(onBus: 0, bufferSize: 960, format: microphone) { [weak self] buffer, _ in
            let frames = encoder.frames(from: buffer)
            if frames.isEmpty { return }
            Task { @MainActor in
                guard let self, !self.closed else { return }
                let silence = Data(repeating: 0, count: VoiceDatagrams.frameBytes)
                for frame in frames {
                    let samples = self.keypadFrames.isEmpty
                        ? (self.microphoneMuted ? silence : frame)
                        : self.keypadFrames.removeFirst()
                    self.send(VoiceDatagrams.pcm, samples)
                }
            }
        }
        tapInstalled = true
        try engine.start()
        player.play()
        playing = true
    }

    private func queuePlayback(_ data: Data) {
        let now = ProcessInfo.processInfo.systemUptime
        let interval = now - lastPCM
        if lastPCM > 0 && interval < 0.25 {
            jitter += (min(abs(interval - 0.02), 0.04) - jitter) / 16
        }
        lastPCM = now
        if queuedPlayback > 0 {
            play(data)
            return
        }
        prebuffer.append(data)
        let target = min(3, 1 + Int((jitter + 0.003) / 0.008))
        if prebuffer.count >= target {
            flushPrebuffer()
        } else if playoutDeadline == nil {
            playoutDeadline = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(45))
                if !Task.isCancelled { self?.flushPrebuffer() }
            }
        }
    }

    private func flushPrebuffer() {
        playoutDeadline?.cancel()
        playoutDeadline = nil
        let pending = prebuffer
        prebuffer.removeAll(keepingCapacity: true)
        for frame in pending { play(frame) }
    }

    private func play(_ data: Data) {
        guard playing, queuedPlayback < 5,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(data.count / 2)),
              let samples = buffer.floatChannelData?.pointee else { return }
        let bytes = Array(data)
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let word = UInt16(bytes[index * 2]) | (UInt16(bytes[index * 2 + 1]) << 8)
            samples[index] = Float(Int16(bitPattern: word)) / 32768
        }
        queuedPlayback += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.queuedPlayback = max(0, self.queuedPlayback - 1)
            }
        }
    }

    private func send(_ kind: UInt8, _ payload: Data = Data(), over connection: NWConnection? = nil) {
        let body: Data
        if kind == VoiceDatagrams.pcm, let opus {
            guard let encoded = opus.encode(payload) else { return }
            body = encoded
        } else {
            body = kind == VoiceDatagrams.pcm && transport == .bluetooth ? BluetoothVoiceCodec.encode(payload) : payload
        }
        guard let packet = try? wire.seal(kind, body) else { return }
        if let bluetoothSender { bluetoothSender(packet) }
        else { (connection ?? peer)?.send(content: packet, completion: .idempotent) }
    }

    func sendKeypadDigit(_ digit: Character) {
        let digits = Array("123456789*0#")
        guard playing, keypadFrames.count <= 14, let position = digits.firstIndex(of: digit) else { return }
        let low: [Double] = [697, 770, 852, 941]
        let high: [Double] = [1209, 1336, 1477]
        for frame in 0..<5 {
            var data = Data(capacity: VoiceDatagrams.frameBytes)
            for i in 0..<320 {
                let sample = frame * 320 + i
                let time = Double(sample) / 16_000
                let gain = min(1, Double(min(sample, 1599 - sample)) / 48)
                let tone = sin(2 * .pi * low[position / 3] * time) + sin(2 * .pi * high[position % 3] * time)
                var pcm = Int16(6_000 * gain * tone).littleEndian
                withUnsafeBytes(of: &pcm) { data.append(contentsOf: $0) }
            }
            keypadFrames.append(data)
        }
        keypadFrames += Array(repeating: Data(repeating: 0, count: VoiceDatagrams.frameBytes), count: 3)
    }

    func setSpeaker(_ enabled: Bool) throws {
        guard sessionActive || (managedSession && playing) else { throw VoiceError.audioUnavailable }
        try AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
    }

    private func fail(_ reason: String) {
        guard !closed else { return }
        stop()
        onError(reason)
    }

    func stop() {
        guard !closed else { return }
        closed = true
        heartbeat?.cancel()
        playoutDeadline?.cancel()
        send(VoiceDatagrams.bye)
        bluetoothSender = nil
        for connection in candidates { connection.cancel() }
        candidates.removeAll()
        peer = nil
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        if playing { player.stop() }
        if engine.isRunning { engine.stop() }
        if sessionActive { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
