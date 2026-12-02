import Foundation

@main
struct OpusCodecCheck {
    static func main() {
        let reference = "4883f8f32e1138c6c2f5225b89201e83d63cb286acaaebcaea1a47fb3a60ca6abd072eef6cc07ac8"
        let bytes = Array(reference.utf8)
        let packet = Data(stride(from: 0, to: bytes.count, by: 2).map { offset in
            UInt8(String(decoding: bytes[offset..<offset + 2], as: UTF8.self), radix: 16)!
        })

        guard let codec = OpusVoiceCodec(), let decoded = codec.decode(packet),
              decoded.count == 640, decoded.contains(where: { $0 != 0 }),
              codec.decode(Data(repeating: 0, count: 39)) == nil,
              codec.encode(Data(repeating: 0, count: 639)) == nil else {
            fatalError("Opus PCM framing failed.")
        }
        precondition(codec.encode(decoded)?.count == 40 && OpusVoiceCodec.frameBytes + 25 == 65)
        print("iPhone Opus codec decoded the reference frame and produced a 40-byte payload.")
    }
}
