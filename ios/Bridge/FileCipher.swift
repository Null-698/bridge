import CryptoKit
import Foundation

enum FileCipher {
    static let overhead = 28

    static func seal(_ data: Data, key: SymmetricKey, role: String, sequence: Int,
                     nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> Data {
        let aad = Data("bridge-file/1/\(role)/\(sequence)".utf8)
        let encrypted = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: aad)
        guard let bytes = encrypted.combined else { throw CocoaError(.fileWriteUnknown) }
        return bytes
    }

    static func open(_ record: Data, key: SymmetricKey, role: String, sequence: Int) throws -> Data {
        let aad = Data("bridge-file/1/\(role)/\(sequence)".utf8)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: record), using: key, authenticating: aad)
    }
}
