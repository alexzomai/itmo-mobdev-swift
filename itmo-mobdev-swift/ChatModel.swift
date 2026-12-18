import Foundation
import Observation
import SwiftData

@MainActor @Observable class Room {
    let saved: ChannelState
    let name: String
    var messages: [Message] = []
    var queue: [Outgoing] = []
    var position: Int?
    var atBottom = true
    var loading = false
    var sending = false
    var editing: UUID?
    var error: APIError?
    var failedPage = false
    var loaded: Bool { saved.history != nil }
    var more: Bool

    init(_ saved: ChannelState) {
        self.saved = saved
        name = saved.name
        more = saved.history == nil || saved.more
    }

    func merged(_ page: [Message]) -> [Message] {
        var byID = Dictionary(uniqueKeysWithValues: messages.map { ($0.id, $0) })
        for message in page { byID[message.id] = message }
        return byID.values.sorted { $0.id < $1.id }
    }
}

@MainActor @Observable class Photo: Identifiable {
    let id: String
    var data: Data?
    var error: APIError?
    var loading = false

    init(_ link: String) { id = link }
}

@MainActor @Observable class ChatModel {
    var api: API
    var account: Account?
    var storage: Storage?
    var images: ImageCache?
    var signingIn = false
    var loginError: APIError?
    var channels: [String] { storage?.mailbox.channels ?? [] }
    var loading = false
    var error: APIError?
    var selected: String?
    var rooms: [String: Room] = [:]
    var thumbnails: [String: Photo] = [:]
    var photo: Photo?
    var active = false
    var online = false
    var permissionDenied = false
    var polling: Task<Void, Never>?
    var destination: (user: String, channel: String)?
    var notify: (@MainActor (String, String, Int) -> Void)?
    var removeAlerts: (@MainActor (String) -> Void)?
    private let databaseURL: URL?

    init(api: API = API(), account: Account? = nil, databaseURL: URL? = nil) {
        self.api = api
        self.databaseURL = databaseURL
        if let account { restore(account) }
    }

    func restore(_ account: Account) {
        do {
            let storage = try Storage(user: account.name, url: databaseURL)
            rooms = try storage.restore()
            self.storage = storage
            images = ImageCache(user: account.name, root: databaseURL?.deletingLastPathComponent() ?? .cachesDirectory)
            self.account = account
            loginError = nil
            followNotification()
            restartPolling()
        } catch {
            loginError = .storage
        }
    }

    func login(_ name: String, password: String) async {
        guard !signingIn else { return }
        signingIn = true
        loginError = nil
        defer { signingIn = false }
        do {
            let account = try await api.login(name, password)
            try Keychain.save(account)
            restore(account)
        } catch {
            loginError = failure(error)
        }
    }

    func logout(expired: Bool = false) {
        guard let account else { return }
        polling?.cancel()
        polling = nil
        api.resetSession()
        self.account = nil
        if Keychain.read() == account { Keychain.clear() }
        loginError = expired ? .expired : nil
        if !expired {
            do { try storage?.clear() } catch { loginError = .storage }
            if let images { Task { await images.clear() } }
            removeAlerts?(cacheKey(account.name))
            if destination?.user == cacheKey(account.name) { destination = nil }
        }
        selected = nil
        rooms = [:]
        storage = nil
        images = nil
        photo = nil
        thumbnails = [:]
        permissionDenied = false
        loading = false
        error = nil
    }

    func failure(_ error: Error) -> APIError {
        let reason = error as? APIError ?? (error is URLError ? .network : .server)
        if reason == .expired { logout(expired: true) }
        return reason
    }

    @discardableResult
    func save(_ room: Room? = nil, messages: [Message]? = nil, queue: [Outgoing]? = nil) -> Bool {
        guard let storage else { return false }
        do {
            if let room {
                guard rooms[room.name] === room else { return false }
                if let queue { room.saved.outbox = try JSONEncoder().encode(queue) }
                if let messages {
                    if !room.loaded { evictHistory(except: room) }
                    room.saved.history = try JSONEncoder().encode(messages.suffix(Storage.historyLimit))
                    room.saved.more = room.more || messages.count > Storage.historyLimit
                }
            }
            try storage.context.save()
            if let messages { room?.messages = messages }
            if let queue { room?.queue = queue }
            return true
        } catch {
            storage.context.rollback()
            if let room { room.error = .storage } else { self.error = .storage }
            return false
        }
    }

    private func evictHistory(except room: Room) {
        let cached = rooms.values.filter { $0.loaded && $0 !== room }
        guard cached.count >= Storage.roomLimit,
              let oldest = cached.filter({ $0.name != selected }).min(by: { $0.saved.accessed < $1.saved.accessed }) else { return }
        oldest.saved.history = nil
        oldest.messages = []
        oldest.position = nil
        oldest.atBottom = true
        oldest.more = true
        let links = Set(rooms.values.flatMap { $0.messages.compactMap { $0.data.Image?.link } })
        thumbnails = thumbnails.filter { links.contains($0.key) }
    }

    func room(named name: String) -> Room? {
        if let room = rooms[name] { return room }
        guard let room = storage?.create(name) else { return nil }
        rooms[name] = room
        return room
    }

    func open(_ name: String) {
        guard let room = room(named: name) else { return }
        selected = name
        room.saved.accessed = Date()
        if room.position == nil { room.position = -1 }
        save(room)
        prepareImages(room.messages)
        Task { await load(room) }
    }

    func followNotification() {
        guard let destination, let account, cacheKey(account.name) == destination.user else { return }
        self.destination = nil
        photo = nil
        open(destination.channel)
    }

    func markRead(_ room: Room) {
        guard active, selected == room.name, room.atBottom, photo == nil,
              rooms[room.name] === room, room.loaded, let cursor = room.saved.cursor,
              room.saved.unread > 0 || room.saved.readID < cursor else { return }
        room.saved.readID = cursor
        room.saved.unread = 0
        save(room)
    }

    func toggleMute(_ room: Room) {
        room.saved.muted.toggle()
        save(room)
    }

    func prepareImages(_ messages: [Message]) {
        for message in messages {
            guard let link = message.data.Image?.link else { continue }
            let image = thumbnails[link] ?? Photo(link)
            thumbnails[link] = image
            if image.data == nil && !image.loading {
                Task { await loadImage(image, full: false) }
            }
        }
    }

    func showImage(_ link: String) {
        let image = Photo(link)
        photo = image
        Task { await loadImage(image, full: true) }
    }

    func loadImage(_ image: Photo, full: Bool) async {
        guard let images, !image.loading, full ? photo === image : thumbnails[image.id] === image else { return }
        image.loading = true
        image.error = nil
        defer { image.loading = false }
        do {
            if !full, let data = await images.read(image.id) {
                image.data = data
                return
            }
            guard self.images === images, online else { throw APIError.network }
            let data = try await api.image(image.id, full: full)
            guard self.images === images else { return }
            image.data = data
            if !full { try? await images.write(data, for: image.id) }
        } catch {
            guard self.images === images else { return }
            image.error = failure(error)
        }
    }
}
