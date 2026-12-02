import CryptoKit
import Foundation
import Security

struct Packet: Codable {
    var kind: String
    var session: String = ""
    var seq: Int = 0
    var id: String?
    var from: String?
    var body: String?
    var time: Double?
    var name: String?
    var number: String?
    var challenge: String?
    var canAnswer: Bool?
    var canSendSMS: Bool?
    var callId: String?
    var request: String?
    var canDial: Bool?
    var canRootAudio: Bool?
    var activeCall: String?
    var hosts: [String]?
    var port: UInt16?
    var audioKey: String?
    var audioRunning: Bool?
    var audioEnded: Bool?
    var audioTransport: String?
    var audioID: String?
    var bluetoothAudio: Bool?
    var historyType: String?
    var duration: Int?
    var callAlerts: Bool?
    var callWaiting: Bool?
    var canManageCalls: Bool?
    var phoneCalls: [PhoneCall]?
    var opusAudio: Bool?
    var audioCodec: String?
    var account: String?
    var subscription: Int?
    var canRing: Bool?
    var canUssd: Bool?
    var battery: Int?
    var charging: Bool?
    var sims: [SIM]?
    var callAccounts: [CallAccount]?
    var success: Bool?
    var delivery: Bool?
    var canFiles: Bool?
    var fileId: String?
    var fileName: String?
    var fileSize: Int?
    var fileKey: String?
    var photo: String?
    var hotspotName: String?
    var hotspotPassword: String?
}

struct PhoneCall: Codable, Identifiable {
    enum State: String, Codable { case ringing, active, held, dialing }
    let id: String
    let state: State
    let number: String
    let name: String
    let canHold: Bool
}

struct SIM: Codable, Identifiable {
    let id: Int
    let slot: Int
    let label: String
    let carrier: String?
    let signal: Int?

    var title: String { label.isEmpty ? "SIM \(slot + 1)" : label }
}

struct CallAccount: Codable, Identifiable {
    let id: String
    let label: String
}

enum WireError: Error {
    case invalidKey, invalidFrame, storage(OSStatus)
}

struct Wire {
    static let limit = 8192
    let key: SymmetricKey

    init(code: String) throws {
        let digits = Array(code.utf8)
        guard digits.count == 32 else { throw WireError.invalidKey }
        let bytes = try stride(from: 0, to: 32, by: 2).map { index -> UInt8 in
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else {
                throw WireError.invalidKey
            }
            return byte
        }
        key = SymmetricKey(data: Data(bytes))
    }

    func seal(_ packet: Packet) throws -> Data {
        let encoded = try JSONEncoder().encode(packet)
        let sealed = try AES.GCM.seal(encoded, using: key, authenticating: Data("bridge/1/ios".utf8))
        guard let combined = sealed.combined, combined.count <= Self.limit else { throw WireError.invalidFrame }
        return Data([UInt8(combined.count >> 8), UInt8(combined.count & 255)]) + combined
    }

    func open(_ packet: Data) throws -> Packet {
        let box = try AES.GCM.SealedBox(combined: packet)
        let clear = try AES.GCM.open(box, using: key, authenticating: Data("bridge/1/android".utf8))
        return try JSONDecoder().decode(Packet.self, from: clear)
    }
}

struct InboundFrame {
    private var buffer = Data()

    mutating func add(_ chunk: Data) throws -> Data? {
        guard buffer.count + chunk.count <= Wire.limit + 2 else { throw WireError.invalidFrame }
        buffer.append(chunk)
        guard buffer.count >= 2 else { return nil }
        let length = Int(buffer[0]) * 256 + Int(buffer[1])
        guard (28...Wire.limit).contains(length), buffer.count <= length + 2 else { throw WireError.invalidFrame }
        guard buffer.count == length + 2 else { return nil }
        let result = Data(buffer.dropFirst(2))
        buffer.removeAll(keepingCapacity: true)
        return result
    }
}

enum PairingKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.localbridge.companion",
        kSecAttrAccount as String: "android"
    ]

    static func read() -> String? {
        var object: CFTypeRef?
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(request as CFDictionary, &object) == errSecSuccess,
              let data = object as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ code: String) throws {
        let query = Self.query as CFDictionary
        let update = [kSecValueData as String: Data(code.utf8)]
        var status = SecItemUpdate(query, update as CFDictionary)
        if status == errSecItemNotFound {
            var entry = Self.query
            entry[kSecValueData as String] = Data(code.utf8)
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw WireError.storage(status) }
    }

    static func erase() {
        SecItemDelete(query as CFDictionary)
    }
}
