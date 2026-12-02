import CryptoKit
import Foundation

@main
struct FileCipherCheck {
    static func main() throws {
        let key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let chunk = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 * 11) })
        var nonce = (40..<52).map { UInt8($0) }
        var hash = SHA256()
        try check(Data(chunk.prefix(16)), key: key, nonce: nonce, role: "server-auth", sequence: 0, hash: &hash)
        nonce[11] += 1
        try check(chunk, key: key, nonce: nonce, role: "client", sequence: 1, hash: &hash)
        nonce[11] += 1
        try check(Data(), key: key, nonce: nonce, role: "client", sequence: 2, hash: &hash)
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        precondition(digest == "ef86a9e2743f0eaf658a96e5372a147ad25ca7a13af43bb6ac8f5d3bc6ce4710", "File record mismatch")
    }

    private static func check(_ data: Data, key: SymmetricKey, nonce: [UInt8], role: String, sequence: Int, hash: inout SHA256) throws {
        let record = try FileCipher.seal(data, key: key, role: role, sequence: sequence, nonce: AES.GCM.Nonce(data: nonce))
        hash.update(data: record)
        let opened = try FileCipher.open(record, key: key, role: role, sequence: sequence)
        precondition(opened == data && record.count == data.count + FileCipher.overhead, "File record round trip failed")
        let misplaced = try? FileCipher.open(record, key: key, role: role, sequence: sequence + 1)
        precondition(misplaced == nil, "Reordered file record was accepted")
    }
}
