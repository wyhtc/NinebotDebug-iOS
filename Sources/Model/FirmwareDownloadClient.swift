import Foundation

/// Only GitHub supplies the catalog. The CDN can serve bytes, never paths or checksums.
enum FirmwareDownloadClient {
    private static let repo = "wyhtc/NinebotDebug-iOS"
    private static let catalog = "Resources/FirmwareIndex/catalog.json"
    private static let session = URLSession(configuration: configuration(accelerated: false))
    private static let cdnSession = URLSession(configuration: configuration(accelerated: true))

    static func configuration(accelerated: Bool) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        // The request timeout resets as bytes arrive. Bound the CDN's whole attempt, too.
        config.timeoutIntervalForResource = accelerated ? 12 : 60
        return config
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func index() async throws -> Data {
        try await index(session: session)
    }

    static func index(session: URLSession) async throws -> Data {
        let urls = [
            URL(string: "https://raw.githubusercontent.com/\(repo)/main/\(catalog)")!,
            URL(string: "https://api.github.com/repos/\(repo)/contents/\(catalog)?ref=main")!
        ]
        return try await fetch(urls.map { ($0, session) }, limit: 1_048_576, refresh: true) { data in
            // Reject captive portals. The catalog loader validates the schema before caching.
            (try? JSONSerialization.jsonObject(with: data)) != nil
        }
    }

    private static func hex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validDigest(_ value: String) -> Bool { hex(value, count: 64) }

    static func valid(revision: String, path: String, size: Int, sha256: String) -> Bool {
        guard (1...16_777_216).contains(size), hex(revision, count: 40), validDigest(sha256) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "Resources", parts[1] == "Firmware" || parts[1] == "Market8" else {
            return false
        }
        let name = parts[2]
        return name.utf8.count <= 255 && !name.hasPrefix(".") && !name.contains("..") &&
            (name.hasSuffix(".bin") || (parts[1] == "Firmware" && name.hasSuffix(".fw"))) &&
            name.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) ||
                    byte == 95 || byte == 45 || byte == 46
            }
    }

    static func file(revision: String, path: String, size: Int, sha256: String) async throws -> Data {
        try await file(revision: revision, path: path, size: size, sha256: sha256,
                       session: session, cdnSession: cdnSession)
    }

    static func file(revision: String, path: String, size: Int, sha256: String,
                     session: URLSession, cdnSession: URLSession? = nil) async throws -> Data {
        guard valid(revision: revision, path: path, size: size, sha256: sha256) else { throw URLError(.badURL) }
        let cdn = URL(string: "https://cdn.jsdelivr.net/gh/\(repo)@\(revision)/\(path)")!
        let raw = URL(string: "https://raw.githubusercontent.com/\(repo)/\(revision)/\(path)")!
        return try await fetch([(cdn, cdnSession ?? session), (raw, session)], limit: size) { data in
            data.count == size && sha256Hex(data) == sha256
        }
    }

    private static func fetch(_ sources: [(URL, URLSession)], limit: Int, refresh: Bool = false,
                              verify: (Data) -> Bool) async throws -> Data {
        var failure: Error = URLError(.badServerResponse)
        for (url, session) in sources {
            try Task.checkCancellation()
            do {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                if url.host == "api.github.com" {
                    request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
                }
                // Only the index is mutable. A pinned file can use the CDN's edge cache.
                if refresh { request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
                let (stream, response) = try await session.bytes(for: request, delegate: NoRedirect())
                defer { stream.task.cancel() }
                guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
                var data = Data()
                data.reserveCapacity(limit)
                for try await byte in stream {
                    guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
                try Task.checkCancellation()
                guard verify(data) else { throw URLError(.cannotDecodeContentData) }
                return data
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                failure = error
            }
        }
        throw failure
    }
}
