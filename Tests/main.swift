import Foundation

final class Mock: URLProtocol {
    static var reply: (URLRequest) throws -> (Int, String) = { _ in (200, "[]") }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let (status, text) = try Self.reply(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

func page(_ ids: ClosedRange<Int>, from: String = "Bob") -> String {
    let rows = ids.map { #"{"id":"\#($0)","from":"\#(from)","data":{"Text":{"text":"line \#($0)"}}}"# }
    return "[" + rows.joined(separator: ",") + "]"
}

@main struct Tests {
    @MainActor static func main() async throws {
        var passed = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { print("FAIL:", name); exit(1) }
            passed += 1
        }

        let directory = URL(filePath: CommandLine.arguments[1])
        let url = directory.appending(path: "test.store")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock.self]
        let api = API(session: URLSession(configuration: config))
        let account = Account(name: "Alice", token: UUID().uuidString)
        if CommandLine.arguments.last == "seed" {
            let suite = UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let key = "draft.5.Alice.legacy"
            defaults.set(Data(#"{"text":"old","pending":"unsure"}"#.utf8), forKey: key)
            let store = try Storage(user: account.name, url: url, defaults: defaults)
            let migrated = try store.restore()
            check(defaults.data(forKey: key) == nil && migrated["legacy"]?.saved.draft == "old", "перенос данных ЛР3")
        }
        let model = ChatModel(api: api, account: account, databaseURL: url)
        check(model.account == account, "SwiftData открывается")
        let one = model.room(named: "one")!
        let two = model.room(named: "two")!
        if CommandLine.arguments.last == "seed" {
            model.online = true
            Mock.reply = { _ in (200, #"["one","two","empty","unknown"]"#) }
            await model.loadChannels()
            Mock.reply = { _ in (200, "[]") }
            await model.load(model.room(named: "empty")!)
            Mock.reply = { request in
                precondition(request.url!.query!.contains("limit=20"))
                return (200, page(21...40))
            }
            await model.load(one)
            Mock.reply = { _ in (200, page(1...20)) }
            await model.load(one, older: true)
            check(one.messages.count == 40, "две страницы")
            model.online = false
            for text in ["первое", "второе", "третье"] {
                one.saved.draft = text
                model.enqueue(one)
            }
            model.edit(one, id: one.queue[0].id, text: "исправлено")
            model.remove(one, id: one.queue[1].id)
            two.saved.draft = "другой канал"
            model.enqueue(two)
            one.saved.draft = "новый черновик"
            two.saved.draft = "другой черновик"
            model.toggleMute(two)
            model.storage!.mailbox.alerts = true
            model.save()
            let interrupted = model.room(named: "interrupted")!
            model.save(interrupted, queue: [Outgoing(text: "тест", status: .sending)])
            try await model.images!.write(Data([1, 2, 3]), for: "pic")
            print("Создана база для проверки перезапуска")
            return
        }

        check(model.channels.count == 4 && one.messages.map(\.id) == Array(1...40), "история без сети")
        check(model.rooms["empty"]?.loaded == true && !model.room(named: "unknown")!.loaded, "пустой и незагруженный")
        check(one.saved.draft == "новый черновик" && two.saved.draft == "другой черновик", "черновики")
        check(one.queue.map(\.text) == ["исправлено", "третье"] && two.queue.count == 1, "правка и удаление в очереди")
        check(two.saved.muted && model.storage!.mailbox.alerts, "настройки после перезапуска")
        check(model.rooms["interrupted"]?.queue.first?.status == .unconfirmed, "прерванная отправка")
        check(model.rooms["legacy"]?.queue.first?.status == .unconfirmed, "pending из ЛР3 не уходит повторно")
        check(await model.images!.read("pic") == Data([1, 2, 3]), "миниатюра на диске")
        await model.load(one)
        check(one.error == .network && one.messages.count == 40, "офлайн не очищает историю")
        model.online = true
        model.active = true
        var alerts: [Int] = []
        model.notify = { _, _, count in alerts.append(count) }
        Mock.reply = { _ in (503, "") }
        await model.loadChannels()
        await model.load(one, older: true)
        check(model.channels.count == 4 && one.error == .server && one.messages.count == 40, "сбой обновления")
        Mock.reply = { request in
            let query = request.url!.query!
            precondition(query.contains("reverse=false") && query.contains("limit=20"))
            return (200, query.contains("lastKnownId=40") ? page(41...60) : page(61...65))
        }
        await model.load(one)
        await model.load(one)
        check(one.messages.count == 65 && one.saved.unread == 25 && alerts == [25], "25 новых, повтор без дублей")
        Mock.reply = { _ in (200, page(66...66, from: account.name)) }
        await model.load(one)
        check(one.saved.unread == 25 && alerts == [25], "собственное сообщение")
        Mock.reply = { _ in (200, page(1...5)) }
        await model.load(one, older: true)
        check(one.saved.unread == 25 && one.messages.count == 66, "старая страница")
        model.selected = one.name
        one.atBottom = false
        one.position = 10
        Mock.reply = { _ in (200, page(70...71)) }
        await model.load(one)
        model.markRead(one)
        check(one.position == 10 && one.saved.unread == 27 && alerts == [25], "чтение в середине истории")
        one.atBottom = true
        model.markRead(one)
        check(one.saved.unread == 0 && one.saved.readID == 71, "дошли до конца")
        Mock.reply = { _ in (200, page(1...1)) }
        await model.load(two, checking: true)
        check(two.saved.unread == 0 && !two.loaded, "начальная граница")
        Mock.reply = { _ in (200, page(100...101)) }
        await model.load(two, checking: true)
        check(two.saved.unread == 2 && alerts == [25], "тихий режим и разрывы ID")
        model.storage!.mailbox.alerts = false
        model.toggleMute(two)
        Mock.reply = { _ in (200, page(102...102)) }
        await model.load(two, checking: true)
        check(two.saved.unread == 3 && alerts == [25], "нет разрешения на уведомления")

        var attempts = 0
        Mock.reply = { request in
            precondition(request.value(forHTTPHeaderField: "X-Auth-Token") == account.token)
            attempts += 1
            throw URLError(.timedOut)
        }
        await model.drain(one)
        await model.drain(one)
        check(attempts == 1 && one.queue.count == 2 && one.queue.first?.status == .unconfirmed, "потеря ответа блокирует очередь")
        Mock.reply = { _ in (200, "103") }
        await model.drain(two)
        check(two.queue.isEmpty && two.messages.last?.id == 103, "независимая очередь")
        Mock.reply = { _ in attempts += 1; return (200, String(70 + attempts)) }
        model.retry(one, id: one.queue[0].id)
        await model.drain(one)
        check(one.queue.isEmpty && one.messages.suffix(2).compactMap(\.data.Text?.text) == ["исправлено", "третье"], "ручной повтор и FIFO")
        check(one.saved.draft == "новый черновик", "отправка не стирает новый текст")
        Mock.reply = { _ in (200, page(72...73, from: account.name)) }
        await model.load(one)
        check(one.messages.filter { $0.id == 72 }.count == 1, "серверный ID не дублируется")
        let interrupted = model.rooms["interrupted"]!
        model.remove(interrupted, id: interrupted.queue[0].id, toEditor: true)
        check(interrupted.queue.isEmpty && interrupted.saved.draft == "тест", "вернуть в редактор")
        Mock.reply = { _ in (403, "") }
        model.enqueue(interrupted)
        await model.drain(interrupted)
        check(interrupted.queue.first?.status == .rejected, "явный отказ сервера")
        model.remove(interrupted, id: interrupted.queue[0].id)
        check(interrupted.queue.isEmpty, "убрать локальную запись")

        model.active = false
        model.enqueue(one)
        model.active = true
        Mock.reply = { _ in (401, "") }
        await model.drain(one)
        check(model.account == nil && model.rooms.isEmpty && model.channels.isEmpty, "401 скрывает данные")
        model.setActive(false)
        model.online = false
        model.destination = (cacheKey(account.name), "two")
        let other = Account(name: "Other", token: UUID().uuidString)
        model.restore(other)
        check(model.selected == nil && model.rooms.isEmpty, "чужая очередь и переход недоступны")
        model.logout()
        model.restore(account)
        check(model.selected == "two" && model.rooms["two"]?.saved.unread == 3, "отложенный переход и непрочитанные")
        check(model.rooms["one"]?.queue.first?.status == .queued, "401 не удаляет очередь")
        model.online = true
        Mock.reply = { _ in (200, page(100...102)) }
        await model.load(model.rooms["two"]!)
        check(model.rooms["two"]?.saved.unread == 3, "повтор после перезапуска")
        let unseen = model.room(named: "unseen")!
        Mock.reply = { request in
            let query = request.url!.query!
            if query.contains("limit=1&") || query.hasSuffix("limit=1") { return (200, page(10...10)) }
            if query.contains("lastKnownId=10&") { return (200, page(11...30)) }
            return (200, page(31...35))
        }
        await model.load(unseen, checking: true)
        await model.load(unseen)
        check(unseen.saved.unread == 25 && unseen.messages.count == 25, "все страницы после начальной границы")
        let empty = model.rooms["empty"]!
        empty.saved.accessed = .distantPast
        let large = model.room(named: "large")!
        let messages = (1...230).map { Message(id: $0, from: "Bob", text: "test") }
        model.save(large, messages: messages)
        let cached = try JSONDecoder().decode([Message].self, from: large.saved.history!)
        check(large.messages.count == 230 && cached.count == 200 && cached.first?.id == 31, "лимит истории")
        for i in 1...35 {
            let room = model.room(named: "room\(i)")!
            room.saved.accessed = Date()
            model.save(room, messages: Array(messages.prefix(1)))
        }
        check(model.rooms.values.filter(\.loaded).count == 30 && model.rooms["one"]?.queue.count == 1, "вытеснение не трогает очередь")
        let restarted = ChatModel(api: API(session: URLSession(configuration: config)), account: account, databaseURL: url)
        restarted.online = true
        let evicted = restarted.rooms["empty"]!
        check(!evicted.loaded, "история вытеснена с диска")
        Mock.reply = { _ in (200, "[]") }
        await restarted.load(evicted)
        check(evicted.loaded && evicted.messages.isEmpty, "повторное открытие вытесненного пустого канала")
        let cache = ImageCache(user: "limits", root: directory, limit: 6)
        for key in ["a", "b", "c"] { try await cache.write(Data([1, 2, 3]), for: key) }
        check(await cache.read("a") == nil, "лимит миниатюр")
        model.logout()
        model.restore(account)
        check(model.rooms.isEmpty && model.channels.isEmpty, "явный выход удаляет данные")
        Mock.reply = { _ in (401, "") }
        let login = ChatModel(api: API(session: URLSession(configuration: config)), databaseURL: url)
        await login.login("user", password: "wrong")
        check(login.loginError == .credentials, "неверный пароль")
        print("Пройдено: \(passed)")
    }
}
