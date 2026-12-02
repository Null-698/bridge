import Foundation

final class OpusVoiceCodec {
    static let frameBytes = Int(BRIDGE_OPUS_PACKET_BYTES)
    private static let pcmBytes = Int(BRIDGE_OPUS_PCM_BYTES)
    private let codec: OpaquePointer

    init?() {
        guard let codec = bridge_opus_create() else { return nil }
        self.codec = codec
    }

    deinit {
        bridge_opus_destroy(codec)
    }

    func encode(_ pcm: Data) -> Data? {
        guard pcm.count == Self.pcmBytes else { return nil }
        var packet = [UInt8](repeating: 0, count: Self.frameBytes)
        let encoded = pcm.withUnsafeBytes { source in
            bridge_opus_encode(codec, source.bindMemory(to: UInt8.self).baseAddress, &packet)
        }
        return encoded ? Data(packet) : nil
    }

    func decode(_ packet: Data) -> Data? {
        guard packet.count == Self.frameBytes else { return nil }
        var pcm = [UInt8](repeating: 0, count: Self.pcmBytes)
        let decoded = packet.withUnsafeBytes { source in
            bridge_opus_decode(codec, source.bindMemory(to: UInt8.self).baseAddress, &pcm)
        }
        return decoded ? Data(pcm) : nil
    }
}
