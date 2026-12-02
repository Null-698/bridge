import CryptoKit
import Network
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct FileOffer: Equatable {
    let id: String
    let name: String
    let size: Int

    init(id: String, name: String, size: Int) {
        self.id = id.lowercased()
        self.size = size
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:"))
        let cleaned = name.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        let trimmed = String(cleaned.prefix(96)).trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = ["", ".", ".."].contains(trimmed) ? "Bridge file" : trimmed
    }

    init?(_ packet: Packet) {
        guard let id = packet.fileId, UUID(uuidString: id) != nil, let name = packet.fileName,
              let length = packet.fileSize, (0...FileDesk.limit).contains(length) else { return nil }
        self.init(id: id, name: name, size: length)
    }
}

@MainActor
@Observable
final class FileDesk {
    nonisolated static let limit = 50 * 1024 * 1024
    private weak var relay: Relay?
    private(set) var current: FileOffer?
    private(set) var awaitingConsent = false
    private(set) var status = "No file transfer"
    private(set) var received: URL?
    private(set) var progress: Double?
    @ObservationIgnored private var source: URL?
    @ObservationIgnored private var socket: NWConnection?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(relay: Relay) { self.relay = relay }

    func offer(_ url: URL) {
        guard current == nil, relay?.canFiles == true else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let count = values.fileSize, (0...Self.limit).contains(count) else {
            status = "Choose a readable file up to 50 MB."
            return
        }
        let offer = FileOffer(id: UUID().uuidString, name: url.lastPathComponent, size: count)
        guard relay?.sendFile("file_offer", offer: offer) == true else {
            status = "Connect to Android first."
            return
        }
        current = offer
        source = url
        status = "Waiting for Android to accept \(offer.name)"
        timeOut(offer)
    }

    func accept() {
        guard awaitingConsent, let current else { return }
        if relay?.sendFile("file_accept", offer: current) == true {
            awaitingConsent = false
            status = "Connecting to Android over Wi-Fi…"
        }
    }

    func cancel() {
        if let current { _ = relay?.sendFile("file_cancel", offer: current) }
        reset("File transfer cancelled.")
    }

    func forget() {
        reset("No file transfer")
        deleteReceived()
    }

    func disconnect() {
        if current != nil { reset("Android disconnected. File transfer stopped.") }
    }

    func handle(_ packet: Packet) {
        switch packet.kind {
        case "file_offer":
            guard let offer = FileOffer(packet) else { return }
            guard current == nil, relay?.canFiles == true else {
                _ = relay?.sendFile("file_cancel", offer: offer)
                return
            }
            current = offer
            awaitingConsent = true
            status = "Incoming: \(offer.name)"
            let content = UNMutableNotificationContent()
            content.title = "Incoming file from Android"
            content.body = "Open Bridge to review the transfer."
            content.sound = .default
            let request = UNNotificationRequest(identifier: offer.id, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
            timeOut(offer)
        case "file_open":
            guard let offer = current, let opened = FileOffer(packet), opened.id == offer.id, opened.size == offer.size,
                  !awaitingConsent, worker == nil,
                  let addresses = packet.hosts, let port = packet.port, port > 0,
                  let encoded = packet.fileKey, let key = Data(base64Encoded: encoded), key.count == 32 else { return }
            expiry?.cancel()
            status = "Transferring \(offer.name)"
            let source = source
            worker = Task { [weak self] in await self?.transfer(offer, source: source, addresses: addresses, port: port, key: key) }
        case "file_status":
            if let current, packet.fileId?.lowercased() == current.id, packet.success != true {
                reset(packet.body ?? "File transfer ended.")
            }
        default:
            break
        }
    }

    private func timeOut(_ offer: FileOffer) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(125))
            guard !Task.isCancelled, let self, current == offer else { return }
            reset("File offer expired.")
        }
    }

    private func reset(_ description: String) {
        expiry?.cancel()
        if let current { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [current.id]) }
        worker?.cancel()
        socket?.cancel()
        worker = nil
        socket = nil
        current = nil
        source = nil
        awaitingConsent = false
        progress = nil
        status = description
    }

    func deleteReceived() {
        if let received { try? FileManager.default.removeItem(at: received.deletingLastPathComponent()) }
        received = nil
    }

    private func transfer(_ offer: FileOffer, source: URL?, addresses: [String], port: UInt16, key: Data) async {
        var temporary: URL?
        let deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            guard !Task.isCancelled, let self, current == offer else { return }
            cancel()
            status = "File transfer timed out."
        }
        defer {
            deadline.cancel()
            if let temporary { try? FileManager.default.removeItem(at: temporary.deletingLastPathComponent()) }
        }
        do {
            let pipe = try await connect(addresses: addresses, port: port, key: key)
            try Task.checkCancellation()
            if let source {
                let scoped = source.startAccessingSecurityScopedResource()
                defer { if scoped { source.stopAccessingSecurityScopedResource() } }
                let file = try FileHandle(forReadingFrom: source)
                defer { try? file.close() }
                var remaining = offer.size
                var sequence = 1
                while remaining > 0 {
                    let count = min(remaining, FilePipe.chunk)
                    let data = try file.read(upToCount: count) ?? Data()
                    guard data.count == count else { throw FileFailure.incomplete }
                    try await pipe.write(data, sequence: sequence)
                    remaining -= count
                    sequence += 1
                    reportProgress(offer, remaining: remaining)
                }
                guard (try file.read(upToCount: 1) ?? Data()).isEmpty else { throw FileFailure.incomplete }
                try await pipe.write(Data(), sequence: sequence)
                guard try await pipe.read(count: 1, sequence: 1) == Data([1]) else { throw FileFailure.incomplete }
            } else {
                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(offer.id, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let destination = directory.appendingPathComponent(offer.name)
                temporary = destination
                guard FileManager.default.createFile(atPath: destination.path, contents: nil,
                                                     attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else {
                    throw FileFailure.incomplete
                }
                let file = try FileHandle(forWritingTo: destination)
                defer { try? file.close() }
                var remaining = offer.size
                var sequence = 1
                while remaining > 0 {
                    let count = min(remaining, FilePipe.chunk)
                    try file.write(contentsOf: try await pipe.read(count: count, sequence: sequence))
                    remaining -= count
                    sequence += 1
                    reportProgress(offer, remaining: remaining)
                }
                _ = try await pipe.read(count: 0, sequence: sequence)
                try file.synchronize()
                try Task.checkCancellation()
                try await pipe.write(Data([1]), sequence: 1)
                deleteReceived()
                received = destination
                temporary = nil
            }
            if current == offer { reset(source == nil ? "Received \(offer.name)" : "Sent \(offer.name)") }
        } catch {
            if current == offer {
                _ = relay?.sendFile("file_cancel", offer: offer)
                reset("File transfer failed. Check that both phones are on the same Wi-Fi or hotspot.")
            }
        }
    }

    private func reportProgress(_ offer: FileOffer, remaining: Int) {
        if current == offer { progress = Double(offer.size - remaining) / Double(max(1, offer.size)) }
    }

    private func connect(addresses: [String], port: UInt16, key: Data) async throws -> FilePipe {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw FileFailure.incomplete }
        for address in addresses.prefix(8) {
            try Task.checkCancellation()
            guard let ip = IPv4Address(address), FilePipe.isPrivate(ip) else { continue }
            let connection = NWConnection(host: .ipv4(ip), port: port, using: .tcp)
            socket = connection
            connection.start(queue: .main)
            let timeout = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { connection.cancel() }
            }
            let pipe = FilePipe(connection: connection, key: SymmetricKey(data: key))
            do {
                let challenge = try await pipe.read(count: 16, sequence: 0, role: "server-auth")
                try await pipe.write(challenge, sequence: 0, role: "client-auth")
                guard try await pipe.read(count: 1, sequence: 1, role: "server-auth") == Data([1]) else {
                    throw FileFailure.incomplete
                }
                timeout.cancel()
                return pipe
            } catch {
                timeout.cancel()
                connection.cancel()
            }
        }
        throw FileFailure.incomplete
    }
}

private enum FileFailure: Error { case incomplete }

private struct FilePipe {
    static let chunk = 64 * 1024
    let connection: NWConnection
    let key: SymmetricKey

    static func isPrivate(_ ip: IPv4Address) -> Bool {
        let bytes = Array(ip.rawValue)
        return bytes[0] == 10
            || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    func write(_ data: Data, sequence: Int, role: String = "client") async throws {
        try Task.checkCancellation()
        let bytes = try FileCipher.seal(data, key: key, role: role, sequence: sequence)
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            connection.send(content: bytes, completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) } else { resume.resume() }
            })
        }
    }

    func read(count: Int, sequence: Int, role: String = "server") async throws -> Data {
        try Task.checkCancellation()
        let length = count + FileCipher.overhead
        let bytes: Data = try await withCheckedThrowingContinuation { resume in
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { data, _, _, error in
                if let error { resume.resume(throwing: error) }
                else if let data, data.count == length { resume.resume(returning: data) }
                else { resume.resume(throwing: FileFailure.incomplete) }
            }
        }
        return try FileCipher.open(bytes, key: key, role: role, sequence: sequence)
    }
}

struct FileDeskView: View {
    let desk: FileDesk
    let enabled: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var selecting = false

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 9) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(
                            LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 20)
                        )
                        .accessibilityHidden(true)
                    Text("Move Photos and Files")
                        .font(.title2.bold())
                    Text("Between this iPhone and your Android phone")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Label("Over Wi-Fi · Encrypted", systemImage: "lock.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(BridgePalette.accent(scheme))
                        .padding(.vertical, 6).padding(.horizontal, 11)
                        .background(BridgePalette.accent(scheme).opacity(0.14), in: Capsule())
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(22)
                .background(BridgePalette.panel(scheme), in: RoundedRectangle(cornerRadius: 26))

                transferCard
                if let received = desk.received { receivedCard(received) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .frame(maxWidth: 610)
            .frame(maxWidth: .infinity)
        }
        .background { BridgeCanvas() }
        .navigationTitle("Files")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.item]) { result in
            if case let .success(url) = result { desk.offer(url) }
        }
    }

    private var transferCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(desk.status, systemImage: desk.awaitingConsent ? "arrow.down.circle" : "wifi")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if let progress = desk.progress {
                ProgressView(value: progress)
                    .tint(BridgePalette.accent(scheme))
            }
            if desk.awaitingConsent, let offer = desk.current {
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: Int64(offer.size), countStyle: .file))
                    .font(.subheadline)
                Button("Accept file", systemImage: "arrow.down.circle", action: desk.accept)
                    .buttonStyle(.borderedProminent)
            }
            if desk.current != nil {
                Button("Cancel transfer", role: .destructive, action: desk.cancel)
                    .buttonStyle(.bordered)
            } else {
                Button("Send to Android", systemImage: "square.and.arrow.up") { selecting = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled)
            }
            if !enabled {
                Text("Connect to Android and enable file transfers in Bridge there.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(BridgePalette.panel(scheme), in: RoundedRectangle(cornerRadius: 24))
        .tint(BridgePalette.accent(scheme))
    }

    private func receivedCard(_ file: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Received file").font(.headline)
            ShareLink(item: file) {
                Label(file.lastPathComponent, systemImage: "square.and.arrow.up")
                    .lineLimit(2)
            }
            Text("Tap the file to save it to Files or share it.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Remove local copy", role: .destructive, action: desk.deleteReceived)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(BridgePalette.panel(scheme), in: RoundedRectangle(cornerRadius: 24))
    }
}
