import Foundation

extension ChatModel {
    func enqueue(_ room: Room) {
        guard rooms[room.name] === room else { return }
        let text = room.saved.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        room.saved.draft = ""
        guard save(room, queue: room.queue + [Outgoing(text: text)]) else { return }
        room.atBottom = true
        room.position = -1
        Task { await drain(room) }
    }

    func edit(_ room: Room, id: UUID, text: String) {
        var queue = room.queue
        guard let index = queue.firstIndex(where: { $0.id == id && $0.status == .queued }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        queue[index].text = text
        save(room, queue: queue)
    }

    func remove(_ room: Room, id: UUID, toEditor: Bool = false) {
        guard rooms[room.name] === room, let item = room.queue.first(where: { $0.id == id }),
              item.status != .sending else { return }
        if toEditor {
            let draft = room.saved.draft
            room.saved.draft = draft.isEmpty ? item.text : item.text + "\n" + draft
        }
        if save(room, queue: room.queue.filter { $0.id != id }) {
            Task { await drain(room) }
        }
    }

    func retry(_ room: Room, id: UUID) {
        var queue = room.queue
        guard let item = queue.first, item.id == id,
              item.status == .unconfirmed || item.status == .rejected else { return }
        queue[0].status = .queued
        if save(room, queue: queue) { Task { await drain(room) } }
    }

    func drain(_ room: Room) async {
        guard let account, rooms[room.name] === room, !room.sending else { return }
        room.sending = true
        defer { room.sending = false }
        while active, online, let first = room.queue.first, first.status == .queued, room.editing != first.id {
            var queue = room.queue
            queue[0].status = .sending
            guard save(room, queue: queue) else { return }
            do {
                let id = try await api.send(first.text, to: room.name, as: account)
                guard rooms[room.name] === room else { return }
                let sent = Message(id: id, from: account.name, text: first.text)
                let remaining = Array(room.queue.dropFirst())
                guard save(room, messages: room.merged([sent]), queue: remaining) else {
                    room.queue[0].status = .unconfirmed
                    return
                }
            } catch {
                guard rooms[room.name] === room else { return }
                var failed = room.queue
                if error as? APIError == .expired {
                    failed[0].status = .queued
                    save(room, queue: failed)
                    logout(expired: true)
                    return
                }
                if let urlError = error as? URLError,
                   [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains(urlError.code) {
                    failed[0].status = .queued
                    room.error = .network
                } else {
                    failed[0].status = error as? APIError == .rejected ? .rejected : .unconfirmed
                }
                if !save(room, queue: failed) { room.queue[0].status = .unconfirmed }
                return
            }
        }
    }
}
