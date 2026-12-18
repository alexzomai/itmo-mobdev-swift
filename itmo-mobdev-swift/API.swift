import Foundation

nonisolated struct Account: Codable, Equatable {
    let name: String
    let token: String
}

nonisolated struct Message: Codable, Identifiable {
    let id: Int
    let from: String
    let data: Content

    struct Content: Codable {
        struct Body: Codable { let text: String }
        struct Picture: Codable { let link: String }
        let Text: Body?
        let Image: Picture?

        init(_ text: String) {
            Text = Body(text: text)
            Image = nil
        }
    }

    init(id: Int, from: String, text: String) {
        self.id = id
        self.from = from
        data = Content(text)
    }

    enum CodingKeys: CodingKey { case id, from, data }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? values.decode(Int.self, forKey: .id) {
            id = number
        } else {
            let string = try values.decode(String.self, forKey: .id)
            guard let number = Int(string) else { throw APIError.server }
            id = number
        }
        from = try values.decode(String.self, forKey: .from)
        data = try values.decode(Content.self, forKey: .data)
    }
}

nonisolated enum APIError: Error {
    case credentials, expired, network, server, storage, rejected
}

nonisolated struct API {
    let session: URLSession
    private let base = URL(string: "https://faerytea.name")!
    static let limit = 20

    init(session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
    }

    private func request(_ url: URL, token: String? = nil, body: Data? = nil) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(token, forHTTPHeaderField: "X-Auth-Token")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if url == base.appending(path: "login") && [400, 401, 403].contains(status) {
            throw APIError.credentials
        }
        if status == 401 { throw APIError.expired }
        if url == base.appending(path: "messages") && (400...499).contains(status) && status != 408 {
            throw APIError.rejected
        }
        guard (200...299).contains(status) else { throw APIError.server }
        return data
    }

    func login(_ name: String, _ password: String) async throws -> Account {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !password.isEmpty else { throw APIError.credentials }
        let body = try JSONEncoder().encode(["name": name, "pwd": password])
        let data = try await request(base.appending(path: "login"), body: body)
        let token = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw APIError.server }
        return Account(name: name, token: token)
    }

    mutating func resetSession() {
        let configuration = session.configuration
        session.invalidateAndCancel()
        self = API(session: URLSession(configuration: configuration))
    }

    func channels() async throws -> [String] {
        let data = try await request(base.appending(path: "channels"))
        return try JSONDecoder().decode([String].self, from: data)
    }

    func messages(_ channel: String, from id: Int, reverse: Bool, limit: Int = limit) async throws -> [Message] {
        let url = base.appending(path: "channel").appending(component: channel).appending(queryItems: [
            URLQueryItem(name: "lastKnownId", value: String(id)),
            URLQueryItem(name: "reverse", value: String(reverse)),
            URLQueryItem(name: "limit", value: String(min(limit, Self.limit)))
        ])
        return try JSONDecoder().decode([Message].self, from: await request(url))
    }

    func send(_ text: String, to channel: String, as account: Account) async throws -> Int {
        struct Post: Encodable {
            let from: String
            let to: String
            let data: Message.Content
        }
        let body = try JSONEncoder().encode(Post(from: account.name, to: channel, data: .init(text)))
        let data = try await request(base.appending(path: "messages"), token: account.token, body: body)
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = Int(value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) else {
            throw APIError.server
        }
        return id
    }

    func image(_ link: String, full: Bool) async throws -> Data {
        try await request(base.appending(path: full ? "img" : "thumb").appending(path: link))
    }
}
