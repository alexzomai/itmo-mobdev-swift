import Foundation
import Security
import SwiftData

enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ru.zomai.itmo.chat",
        kSecAttrAccount as String: "session"
    ]

    static func read() -> Account? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Account.self, from: data)
    }

    static func save(_ account: Account) throws {
        var item = query
        item[kSecValueData as String] = try JSONEncoder().encode(account)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        clear()
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw APIError.storage }
    }

    static func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

nonisolated struct Outgoing: Codable, Identifiable, Equatable {
    enum Status: String, Codable {
        case queued, sending, unconfirmed, rejected
    }

    var id = UUID()
    var text: String
    var status = Status.queued
}

@Model final class Mailbox {
    @Attribute(.unique) var user: String
    var channels: [String] = []
    var alerts = false

    init(user: String) { self.user = user }
}

@Model final class ChannelState {
    var user: String
    var name: String
    var draft = ""
    var outbox: Data?
    var history: Data?
    var accessed = Date.distantPast
    var more = true
    var cursor: Int?
    var processed = 0
    var readID = 0
    var unread = 0
    var muted = false

    init(user: String, name: String) {
        self.user = user
        self.name = name
    }
}

@MainActor final class Storage {
    static let historyLimit = 200
    static let roomLimit = 30
    let context: ModelContext
    let mailbox: Mailbox
    private let defaults: UserDefaults

    init(user: String, url: URL? = nil, defaults: UserDefaults = .standard) throws {
        let config = url.map { ModelConfiguration(url: $0) } ?? ModelConfiguration(cloudKitDatabase: .none)
        let container = try ModelContainer(for: Mailbox.self, ChannelState.self, configurations: config)
        context = ModelContext(container)
        context.autosaveEnabled = false
        self.defaults = defaults
        let query = FetchDescriptor<Mailbox>(predicate: #Predicate { $0.user == user })
        if let saved = try context.fetch(query).first {
            mailbox = saved
        } else {
            mailbox = Mailbox(user: user)
            context.insert(mailbox)
        }
    }

    private var prefix: String { "draft.\(mailbox.user.utf8.count).\(mailbox.user)." }

    func restore() throws -> [String: Room] {
        struct LegacyDraft: Decodable {
            let text: String
            let pending: String?
        }
        let user = mailbox.user
        let query = FetchDescriptor<ChannelState>(predicate: #Predicate { $0.user == user })
        var rooms: [String: Room] = [:]
        for saved in try context.fetch(query) {
            let room = Room(saved)
            if let data = saved.outbox { room.queue = try JSONDecoder().decode([Outgoing].self, from: data) }
            if let data = saved.history { room.messages = try JSONDecoder().decode([Message].self, from: data) }
            if room.queue.first?.status == .sending {
                room.queue[0].status = .unconfirmed
                saved.outbox = try JSONEncoder().encode(room.queue)
            }
            rooms[saved.name] = room
        }
        var migrated: [String] = []
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            let name = String(key.dropFirst(prefix.count))
            guard let data = defaults.data(forKey: key),
                  let old = try? JSONDecoder().decode(LegacyDraft.self, from: data) else { continue }
            if rooms[name] == nil {
                let room = create(name)
                room.saved.draft = old.text
                if let text = old.pending {
                    room.queue = [Outgoing(text: text, status: .unconfirmed)]
                    room.saved.outbox = try JSONEncoder().encode(room.queue)
                }
                rooms[name] = room
            }
            migrated.append(key)
        }
        try context.save()
        for key in migrated { defaults.removeObject(forKey: key) }
        return rooms
    }

    func create(_ name: String) -> Room {
        let record = ChannelState(user: mailbox.user, name: name)
        context.insert(record)
        return Room(record)
    }

    func clear() throws {
        let user = mailbox.user
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        let query = FetchDescriptor<ChannelState>(predicate: #Predicate { $0.user == user })
        for record in try context.fetch(query) { context.delete(record) }
        context.delete(mailbox)
        try context.save()
        for key in keys { defaults.removeObject(forKey: key) }
    }
}
