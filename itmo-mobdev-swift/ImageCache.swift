import CryptoKit
import Foundation

nonisolated func cacheKey(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

actor ImageCache {
    let directory: URL
    let limit: Int
    private let files = FileManager.default
    private var closed = false

    init(user: String, root: URL = .cachesDirectory, limit: Int = 30 * 1024 * 1024) {
        directory = root.appending(path: "thumbnails").appending(path: cacheKey(user))
        self.limit = limit
    }

    func read(_ link: String) -> Data? {
        let url = directory.appending(path: cacheKey(link))
        guard !closed, let data = try? Data(contentsOf: url) else { return nil }
        try? files.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func write(_ data: Data, for link: String) throws {
        guard !closed, data.count <= limit else { return }
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appending(path: cacheKey(link)), options: .atomic)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        var total = 0
        let entries = try urls.map { url in
            let values = try url.resourceValues(forKeys: keys)
            let size = values.fileSize ?? 0
            total += size
            return (url, size, values.contentModificationDate ?? .distantPast)
        }
        for (url, size, _) in entries.sorted(by: { $0.2 < $1.2 }) where total > limit {
            try files.removeItem(at: url)
            total -= size
        }
    }

    func clear() {
        closed = true
        try? files.removeItem(at: directory)
    }
}
