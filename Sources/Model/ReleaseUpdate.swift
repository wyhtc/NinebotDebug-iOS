import Foundation

struct AppVersion: Comparable {
    private let components: [Int]
    let build: Int?

    init?(version: String, build: String? = nil) {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        let values = parts.compactMap { Self.number($0) }
        guard values.count == parts.count else { return nil }
        self.components = values.count == 2 ? values + [0] : values
        if let build {
            guard let value = Self.number(build[...]), value > 0 else { return nil }
            self.build = value
        } else {
            self.build = nil
        }
    }

    init?(tag: String) {
        let value = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = value.components(separatedBy: "-build")
        guard parts.count <= 2 else { return nil }
        self.init(version: parts[0], build: parts.count == 2 ? parts[1] : nil)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.components != rhs.components {
            return lhs.components.lexicographicallyPrecedes(rhs.components)
        }
        return (lhs.build ?? 0) < (rhs.build ?? 0)
    }

    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(text)
    }

    var label: String {
        let version = "v" + components.map(String.init).joined(separator: ".")
        return build.map { "\(version)（Build \($0)）" } ?? version
    }
}

struct ReleaseUpdate: Decodable {
    private static let repository = "wyhtc/NinebotDebug-iOS"

    struct Asset: Decodable {
        let name: String
        let state: String
        let size: Int

        var isAvailableIPA: Bool {
            state == "uploaded" && size > 0 && name.lowercased().hasSuffix(".ipa")
        }
    }

    let tagName: String
    let draft: Bool
    let assets: [Asset]

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft, assets
    }

    var releaseURL: URL? {
        guard AppVersion(tag: tagName) != nil else { return nil }
        return URL(string: "https://github.com/\(Self.repository)/releases/tag")?
            .appendingPathComponent(tagName)
    }

    static func newest(in data: Data, newerThan current: AppVersion) throws -> Self? {
        let releases = try JSONDecoder().decode([Self].self, from: data)
        return releases.compactMap { release -> (Self, AppVersion)? in
            guard !release.draft, release.assets.contains(where: \.isAvailableIPA),
                  let version = AppVersion(tag: release.tagName), current < version else { return nil }
            return (release, version)
        }.max { $0.1 < $1.1 }?.0
    }

    static func check(newerThan current: AppVersion) async throws -> Self? {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=30") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try newest(in: data, newerThan: current)
    }
}
