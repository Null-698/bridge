import CryptoKit
import Foundation

@main
struct BluetoothCodecCheck {
    static func main() {
        var pcm = Data()
        for i in 0..<320 {
            let sample = Int16(((i * 733 + (i % 7) * 2371) % 30000) - 15000)
            pcm.append(UInt8(truncatingIfNeeded: sample))
            pcm.append(UInt8(truncatingIfNeeded: sample >> 8))
        }
        let encoded = BluetoothVoiceCodec.encode(pcm)
        precondition(encoded.count + 25 == 108)
        precondition(hash(encoded) == "3ff526dfe0df0726eb9daf5741298b4464586596543c1a68cbecb049707d6491")
        let decoded = BluetoothVoiceCodec.decode(encoded)!
        precondition(hash(decoded) == "35a9d8f7733fdec7c9a2e93e5aa8b796d218a0c275932a7a9bd069bdb67897e9")
        let silence = Data(repeating: 0, count: 640)
        precondition(BluetoothVoiceCodec.decode(BluetoothVoiceCodec.encode(silence)) == silence)
        print("iPhone Bluetooth codec matched the Android vector, silence, and packet size")
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
