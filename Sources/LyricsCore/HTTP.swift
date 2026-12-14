import Foundation

enum HTTP {
    /// Keeps no cookies and no response cache. NetEase returns unrelated search results to a client
    /// that sends its cookies back, and none of the lyric services needs them.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Returns nil on 404. Throws when the server cannot be reached or answers badly.
    static func data(_ base: String, _ query: [String: String] = [:], headers: [String: String] = [:],
                     timeout: Double = 15) async throws -> Data? {
        var components = URLComponents(string: base)!
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }
                .map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves "+" alone, and servers read it as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        var request = URLRequest(url: components.url!, timeoutInterval: timeout)
        request.setValue("lyrics-overlay/0.1", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    static func get<T: Decodable>(_ base: String, _ query: [String: String] = [:],
                                  headers: [String: String] = [:], timeout: Double = 15) async throws -> T? {
        guard let data = try await data(base, query, headers: headers, timeout: timeout) else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

enum DiskCache {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("local.lyrics.overlay.menubar", isDirectory: true)

    static func file(_ kind: String, _ track: Track) -> URL {
        let key = "\(track.artist)|\(track.title)|\(Int(exactly: track.duration.rounded()) ?? 0)".lowercased()
        // FNV-1a: stable across launches, unlike Hasher.
        let hash = key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return directory.appendingPathComponent("\(kind)-\(String(hash, radix: 16)).json")
    }

    static func rawFile(_ name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    static func read<T: Decodable>(_ url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    static func write<T: Encodable>(_ value: T, to url: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    static func isFresh(_ url: URL, maxAge: TimeInterval) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attrs[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(modified) < maxAge
    }
}
