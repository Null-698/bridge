import Foundation

struct RelayEvent: Codable, Identifiable {
    let id: String
    let kind: String
    let sender: String
    let body: String
    let date: Date
}

struct Contact: Codable, Identifiable {
    let id: UUID
    let name: String
    let number: String

    init(name: String, number: String) {
        self.id = UUID()
        self.name = name
        self.number = number
    }
}

struct HistoryItem: Codable, Identifiable {
    let id: String
    let type: String
    let number: String
    let name: String
    let body: String
    let date: Date
    let duration: Int?
}

struct OutgoingSMS: Codable, Identifiable {
    let id: String
    let number: String
    let body: String
    let date: Date
    var status: String
}

struct RelayStore: Codable {
    var events: [RelayEvent] = []
    var contacts: [Contact] = []
    var history: [HistoryItem]?
    var smsRead: [String: Date]?
    var drafts: [String: String]?
    var outgoingSMS: [OutgoingSMS]?
    var favorites: Set<String>?
    var contactPhotos: [String: Data]?
    var conversationSIM: [String: Int]?

    private static func file() throws -> URL {
        let directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true)
        return directory.appendingPathComponent("bridge.json")
    }

    static func load() -> Self {
        guard let file = try? file(), let data = try? Data(contentsOf: file),
              let store = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return store
    }

    func save() throws {
        let file = try Self.file()
        let data = try JSONEncoder().encode(self)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var url = file
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try? url.setResourceValues(flags)
    }

    static func erase() throws {
        let url = try file()
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
