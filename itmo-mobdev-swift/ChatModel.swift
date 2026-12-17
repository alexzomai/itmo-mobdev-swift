import Foundation
import Observation

@MainActor @Observable class Room {
    let name: String
    let drafts: Drafts
    var draft: Draft {
        didSet { drafts[name] = draft }
    }
    var messages: [Message] = []
    var position: Int?
    var loading = false
    var loaded = false
    var latestID = 0
    var more = true
    var error: APIError?
    var failedPage = false
    var sending = false
    var sendError: APIError?

    init(_ name: String, drafts: Drafts) {
        self.name = name
        self.drafts = drafts
        draft = drafts[name]
    }

    func merge(_ page: [Message]) {
        var ids = Set(messages.map(\.id))
        messages += page.filter { ids.insert($0.id).inserted }
        messages.sort { $0.id < $1.id }
    }

    func editPending() {
        guard !sending, let text = draft.pending else { return }
        draft = Draft(text: draft.text.isEmpty ? text : text + "\n" + draft.text)
        sendError = nil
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
    private var api: API
    var account: Account?
    var signingIn = false
    var loginError: APIError?
    var channels: [String] = []
    var loading = false
    var error: APIError?
    var selected: String?
    var rooms: [String: Room] = [:]
    var thumbnails: [String: Photo] = [:]
    var photo: Photo?

    init(api: API = API(), account: Account? = nil) {
        self.api = api
        self.account = account
    }

    func login(_ name: String, password: String) async {
        guard !signingIn else { return }
        signingIn = true
        loginError = nil
        defer { signingIn = false }
        do {
            let account = try await api.login(name, password)
            try Keychain.save(account)
            self.account = account
        } catch {
            loginError = failure(error)
        }
    }

    func logout(expired: Bool = false) {
        guard let account else { return }
        api.resetSession()
        self.account = nil
        Keychain.clear()
        Drafts(user: account.name).clear()
        selected = nil
        rooms = [:]
        channels = []
        photo = nil
        thumbnails = [:]
        loading = false
        error = nil
        loginError = expired ? .expired : nil
    }

    private func failure(_ error: Error) -> APIError {
        let reason = error as? APIError ?? (error is URLError ? .network : .server)
        if reason == .expired { logout(expired: true) }
        return reason
    }

    func loadChannels() async {
        guard account != nil, !loading else { return }
        let current = api.session
        loading = true
        error = nil
        defer { if current === api.session { loading = false } }
        do {
            let result = try await api.channels()
            guard current === api.session else { return }
            channels = result
        } catch {
            guard current === api.session else { return }
            let reason = failure(error)
            if current === api.session { self.error = reason }
        }
    }

    func open(_ name: String) {
        guard let account else { return }
        let room = rooms[name] ?? Room(name, drafts: Drafts(user: account.name))
        rooms[name] = room
        selected = name
        if !room.loaded && room.error == nil {
            Task { await load(room) }
        }
    }

    func load(_ room: Room, older: Bool = false) async {
        guard rooms[room.name] === room, !room.loading else { return }
        room.loading = true
        room.error = nil
        defer { room.loading = false }
        let reverse = older || !room.loaded
        var cursor = reverse ? room.messages.first?.id ?? Int(Int32.max) : room.latestID
        do {
            while true {
                let page = try await api.messages(room.name, from: cursor, reverse: reverse)
                guard rooms[room.name] === room else { return }
                room.merge(page)
                if !room.loaded {
                    room.position = room.draft.pending == nil ? room.messages.last?.id : -1
                }
                room.loaded = true
                for message in page {
                    if let link = message.data.Image?.link, thumbnails[link] == nil {
                        let thumbnail = Photo(link)
                        thumbnails[link] = thumbnail
                        Task { await loadImage(thumbnail, full: false) }
                    }
                }
                room.latestID = max(room.latestID, page.map(\.id).max() ?? 0)
                if reverse {
                    room.more = page.count == API.limit && room.messages.first?.id != cursor
                    break
                }
                guard page.count == API.limit, room.latestID > cursor else { break }
                cursor = room.latestID
            }
        } catch {
            guard rooms[room.name] === room else { return }
            room.failedPage = older
            room.error = failure(error)
        }
    }

    func send(_ room: Room, retry: Bool = false) async {
        guard let account, rooms[room.name] === room, !room.sending else { return }
        if !retry {
            let text = room.draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, room.draft.pending == nil else { return }
            room.draft = Draft(pending: text)
            room.position = -1
        }
        guard let text = room.draft.pending else { return }
        room.sending = true
        room.sendError = nil
        defer { room.sending = false }
        do {
            let id = try await api.send(text, to: room.name, as: account)
            guard rooms[room.name] === room else { return }
            room.merge([Message(id: id, from: account.name, text: text)])
            room.draft.pending = nil
            room.position = id
        } catch {
            guard rooms[room.name] === room else { return }
            room.sendError = failure(error)
        }
    }

    func showImage(_ link: String) {
        let image = Photo(link)
        photo = image
        Task { await loadImage(image, full: true) }
    }

    func loadImage(_ image: Photo, full: Bool) async {
        guard !image.loading, account != nil else { return }
        let current = api.session
        image.loading = true
        image.data = nil
        image.error = nil
        defer { image.loading = false }
        do {
            let data = try await api.image(image.id, full: full)
            guard current === api.session else { return }
            image.data = data
        } catch {
            guard current === api.session else { return }
            image.error = failure(error)
        }
    }
}
