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

@main struct Tests {
    @MainActor static func main() async throws {
        var passed = 0
        func check(_ condition: Bool, _ name: String) {
            guard condition else { print("FAIL:", name); exit(1) }
            passed += 1
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Mock.self]
        let api = API(session: URLSession(configuration: config))
        let account = Account(name: UUID().uuidString, token: UUID().uuidString)
        let model = ChatModel(api: api, account: account)
        let drafts = Drafts(user: account.name)
        defer { drafts.clear() }
        let room = Room("one@channel", drafts: drafts)
        model.rooms[room.name] = room
        room.draft.text = "первый"
        drafts["two"] = Draft(text: "второй")
        check(Room(room.name, drafts: drafts).draft.text == "первый", "восстановление черновика")
        check(drafts["two"].text == "второй", "разные каналы")
        check(Drafts(user: account.name + ".other")[room.name].text.isEmpty, "разные пользователи")

        Mock.reply = { _ in (401, "") }
        let login = ChatModel(api: api)
        await login.login("user", password: "wrong")
        check(login.loginError == .credentials, "неверный пароль")
        Mock.reply = { _ in (429, "") }
        await login.login("user", password: "test")
        check(login.loginError == .server, "ограничение запросов не означает неверный пароль")
        Mock.reply = { _ in (200, "test-token") }
        let cleaned = try await api.login(" user\n", " test ")
        check(cleaned.name == "user", "пробелы и переносы при вставке логина")
        Mock.reply = { _ in (200, #"["one@channel","two"]"#) }
        await model.loadChannels()
        Mock.reply = { _ in (503, "") }
        await model.loadChannels()
        check(model.channels.count == 2 && model.error == .server, "ошибка обновления каналов")

        Mock.reply = { request in
            let url = request.url!
            precondition(url.query!.contains("limit=20") && url.query!.contains("reverse=true"))
            let rows = (21...40).map { #"{"id":\#($0),"from":"A","data":{"Text":{"text":"hi"}}}"# }
            return (200, "[" + rows.joined(separator: ",") + "]")
        }
        await model.load(room)
        check(room.messages.count == 20 && room.more, "первая страница")
        Mock.reply = { _ in throw URLError(.notConnectedToInternet) }
        await model.load(room, older: true)
        check(room.error == .network && room.messages.count == 20, "история при потере сети")
        Mock.reply = { request in
            precondition(request.url!.query!.contains("lastKnownId=21"))
            return (200, #"[{"id":"20","from":"A","data":{"Image":{"link":"pic"}}},{"id":21,"from":"A","data":{"Text":{"text":"hi"}}}]"#)
        }
        model.thumbnails["pic"] = Photo("pic")
        await model.load(room, older: true)
        check(room.messages.first?.data.Image?.link == "pic", "изображение и строковый id")
        check(room.messages.count == 21 && !room.more, "страницы без дублей")

        var attempts = 0
        Mock.reply = { _ in attempts += 1; throw URLError(.timedOut) }
        room.draft.text = " \n "
        await model.send(room)
        check(attempts == 0, "пустое сообщение")
        room.draft.text = "текст"
        await model.send(room)
        await model.send(room)
        check(attempts == 1 && room.sendError == .network, "нет автоматического повтора")
        check(drafts[room.name].pending == "текст", "сохранение неподтверждённой отправки")
        room.draft.text = "новый"
        Mock.reply = { request in
            precondition(request.value(forHTTPHeaderField: "X-Auth-Token") == account.token)
            attempts += 1
            return (200, "41")
        }
        await model.send(room, retry: true)
        check(room.draft.text == "новый" && room.draft.pending == nil, "сохранение нового ввода")
        check(room.messages.last?.id == 41 && attempts == 2, "ручной повтор с серверным id")
        Mock.reply = { request in
            let query = request.url!.query!
            precondition(query.contains("lastKnownId=40") && query.contains("reverse=false"))
            return (200, #"[{"id":41,"from":"A","data":{"Text":{"text":"текст"}}}]"#)
        }
        await model.load(room)
        check(room.messages.count == 22, "обновление после отправки")
        room.draft.pending = "старый"
        room.editPending()
        check(room.draft.text == "старый\nновый", "возврат в редактор")
        let other = Room("two", drafts: drafts)
        model.rooms[other.name] = other
        model.selected = other.name
        Mock.reply = { request in
            let name = request.url!.lastPathComponent
            return (200, #"[{"id":42,"from":"A","data":{"Text":{"text":"\#(name)"}}}]"#)
        }
        async let first: Void = model.load(room)
        async let second: Void = model.load(other)
        _ = await (first, second)
        check(other.messages.last?.data.Text?.text == "two" && room.messages.last?.data.Text?.text == room.name,
              "одновременные ответы разных чатов")
        Mock.reply = { _ in attempts += 1; return (200, "43") }
        async let send: Void = model.send(other)
        async let duplicate: Void = model.send(other)
        _ = await (send, duplicate)
        check(attempts == 3 && other.messages.count == 2, "двойное нажатие отправляет один запрос")
        other.draft.text = "тест"
        Mock.reply = { _ in (401, "") }
        async let expired: Void = model.send(room)
        async let another: Void = model.send(other)
        _ = await (expired, another)
        check(model.account == nil && model.rooms.isEmpty && model.loginError == .expired, "выход при 401")
        check(drafts[room.name].pending == nil && drafts["two"].text.isEmpty, "удаление черновиков")
        model.account = account
        model.loginError = nil
        model.selected = room.name
        model.rooms[room.name] = room
        drafts[room.name] = Draft(text: "тест")
        Mock.reply = { _ in throw URLError(.notConnectedToInternet) }
        model.logout()
        check(model.account == nil && model.selected == nil && model.loginError == nil, "выход без сети")
        check(model.rooms.isEmpty && drafts[room.name].text.isEmpty, "очистка данных при ручном выходе")
        model.account = Account(name: "second", token: UUID().uuidString)
        Mock.reply = { request in
            precondition(request.url?.path == "/channels")
            return (200, #"["new@channel"]"#)
        }
        await model.loadChannels()
        check(model.channels == ["new@channel"], "запросы после смены аккаунта")
        print("Пройдено: \(passed)")
    }
}
