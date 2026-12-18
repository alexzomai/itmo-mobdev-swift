import Foundation

extension ChatModel {
    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        restartPolling()
    }

    func setOnline(_ value: Bool) {
        guard online != value else { return }
        online = value
        restartPolling()
    }

    func restartPolling() {
        polling?.cancel()
        polling = nil
        guard active, account != nil else { return }
        if !online {
            error = .network
            if let selected { rooms[selected]?.error = .network }
            return
        }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkUpdates()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func checkUpdates() async {
        guard active, online, account != nil else { return }
        let session = api.session
        for room in rooms.values where room.queue.first?.status == .queued {
            Task { await drain(room) }
        }
        if let selected, let current = rooms[selected] {
            Task { await load(current) }
        }
        await loadChannels()
        guard !Task.isCancelled, session === api.session, error == nil else { return }
        let names = channels.filter { $0 != selected }
        await withTaskGroup(of: Void.self) { group in
            for (index, name) in names.enumerated() {
                if index >= 4 { await group.next() }
                guard !Task.isCancelled, session === api.session else { break }
                group.addTask { @MainActor in
                    guard !Task.isCancelled, session === self.api.session,
                          name != self.selected, let room = self.room(named: name) else { return }
                    await self.load(room, checking: true)
                }
            }
        }
    }

    func loadChannels() async {
        guard let storage, !loading else { return }
        guard online else { error = .network; return }
        loading = true
        error = nil
        defer { if self.storage === storage { loading = false } }
        do {
            let result = try await api.channels()
            guard self.storage === storage else { return }
            if storage.mailbox.channels != result {
                storage.mailbox.channels = result
                save()
            }
        } catch {
            guard self.storage === storage, !Task.isCancelled else { return }
            let reason = failure(error)
            if self.storage === storage { self.error = reason }
        }
    }

    func load(_ room: Room, older: Bool = false, checking: Bool = false) async {
        guard let account, rooms[room.name] === room, !room.loading else { return }
        guard online else { room.error = .network; room.failedPage = older; return }
        room.loading = true
        room.failedPage = older
        room.error = nil
        let state = room.saved
        let baseline = checking && state.cursor == nil
        var reverse = older || state.cursor == nil
        var cursor = state.cursor ?? Int(Int32.max)
        if older { cursor = room.messages.first?.id ?? Int(Int32.max) }
        var count = 0
        defer {
            room.loading = false
            if rooms[room.name] === room {
                if count > 0, selected != room.name, !state.muted, storage?.mailbox.alerts == true, active {
                    notify?(cacheKey(account.name), room.name, count)
                }
                if checking && selected == room.name && !room.loaded && room.error == nil {
                    Task { await load(room) }
                }
            }
        }
        do {
            while !Task.isCancelled {
                let page = try await api.messages(room.name, from: cursor, reverse: reverse, limit: baseline ? 1 : API.limit)
                guard rooms[room.name] === room else { return }
                let newest = page.map(\.id).max() ?? 0
                if baseline {
                    state.cursor = newest
                    state.processed = newest
                    state.readID = newest
                    save(room)
                    return
                }
                if !reverse && page.isEmpty {
                    if !checking && room.more && room.messages.count < API.limit {
                        reverse = true
                        cursor = room.messages.first?.id ?? Int(Int32.max)
                        continue
                    }
                    break
                }
                var merged = room.merged(page)
                if checking && selected != room.name && merged.count > Storage.historyLimit {
                    merged = Array(merged.suffix(Storage.historyLimit))
                    room.more = true
                }
                var added = 0
                if !older {
                    if state.cursor == nil {
                        state.readID = newest
                    } else {
                        let incoming = page.filter { $0.id > state.processed && $0.from != account.name }
                        added = Set(incoming.map(\.id)).count
                        state.unread += added
                    }
                    state.cursor = max(state.cursor ?? 0, newest)
                    state.processed = max(state.processed, newest)
                }
                if reverse {
                    room.more = page.count == API.limit && (page.map(\.id).min() ?? cursor) < cursor
                }
                guard save(room, messages: merged) else { return }
                count += added
                if selected == room.name {
                    prepareImages(page)
                    if room.atBottom && !older { room.position = -1 }
                }
                if !reverse && page.count == API.limit && newest > cursor {
                    cursor = newest
                } else if !reverse && !checking && room.more && merged.count < API.limit {
                    reverse = true
                    cursor = merged.first?.id ?? Int(Int32.max)
                } else {
                    break
                }
            }
            if selected == room.name { prepareImages(room.messages) }
        } catch {
            guard rooms[room.name] === room, !Task.isCancelled else { return }
            room.error = failure(error)
        }
    }
}
