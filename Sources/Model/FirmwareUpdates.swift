import Foundation

/// A receipt identifies an existing local file. It never supplies a URL, a
/// write route or a trusted hash for a new download. Those come from the index.
struct FirmwareDownload: Codable, Equatable {
    let profile: String
    let kind: String
    let version: String
    let isTFT: Bool
    let pinnedVersion: Bool
    let sha256: String

    init(_ item: FirmwareEntry, cachedHash: String? = nil, pinHistory: Bool = true) {
        profile = item.profile
        kind = item.kind
        version = item.version
        isTFT = item.isTFT
        // Downloading a historical version is intentional. A later catalog can
        // still replace that version in place, e.g. the 2.5.17 theme branch.
        pinnedVersion = pinHistory && item.history
        sha256 = cachedHash ?? item.sha256
    }
}

struct FirmwareUpdate: Identifiable, Equatable {
    let downloaded: FirmwareDownload
    let target: FirmwareEntry
    var id: String { target.id }
    var title: String {
        target.displayName.localizedCaseInsensitiveContains(target.profile)
            ? target.displayName : target.profile + " · " + target.displayName
    }
    var board: String { target.isTFT ? "TFT 彩屏" : "DIS 仪表" }
    var versionChange: String? {
        guard !downloaded.version.isEmpty, !target.version.isEmpty, downloaded.version != target.version else { return nil }
        return "v\(downloaded.version) → v\(target.version)"
    }
    var change: String {
        versionChange ?? "SHA-256  \(downloaded.sha256.prefix(8)) → \(target.sha256.prefix(8))"
    }
}

struct FirmwareDownloadStore {
    let directory: URL
    private var manifest: URL { directory.appendingPathComponent("downloads.json") }

    /// Pre-158 builds named files by SHA alone. Recover orphaned Market8
    /// downloads from published catalogs 15602…15605. Older ones are already
    /// listed in FirmwareCatalog. Future revisions only need the JSON index.
    private static let legacyMarketHashes = [
        "2.6.2": [
            "e2574a84a5609e3c47f0d61fb37f436719441c079d288be95d81a38f3f86ea24",
            "81b626308328e52b78756969a5ca29cb9367a3dda4d52bdad2914a83e21b59a1",
            "60a789d1853463daa90208f261e0a4c027e562ed88cb7d5cb319a3ff4dd23a95",
            "fabb6dc7835b3795e45c4a3041eb02ff2c8c76feabdc313e1d56c2bdf5b0674f"
        ],
        "2.5.17": [
            "5ee4ab4fed6581925e1e64b90cabe3f616382aaa46d85890c9e570e7cf9be6b7",
            "f72651b6acc830cf31785d966dc019de724b17838a20a215bab5065c1b9972d4",
            "1642c7105f61942ff214f65a384d7fe5237d770bb048f8a90ab8153c7353c40d",
            "ae497841dd9a4a4fff85d567294c6d610bc3a507dafbad75327fcdd2a7bbcf24"
        ]
    ]

    /// Reconcile actual cache files, including downloads from before receipts.
    /// A shared BIN gets one owner and one notice, not one for every vehicle.
    func updates(in index: FirmwareIndex, preferredProfile: FirmwareProfile,
                 installed: FirmwareEntry? = nil) -> [FirmwareUpdate] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        let hashes = Set(names.filter(FirmwareDownloadClient.validDigest))
        let stored = (try? Data(contentsOf: manifest)).flatMap {
            try? JSONDecoder().decode([FirmwareDownload].self, from: $0)
        }
        var receipts = (stored ?? []).filter { hashes.contains($0.sha256) }
        if let installed, installed.isVisible, !installed.isBase, hashes.contains(installed.sha256) {
            receipts.removeAll { $0.sha256 == installed.sha256 }
            receipts.insert(FirmwareDownload(installed), at: 0)
        }
        var recorded = Set(receipts.map(\.sha256))
        let entries = index.entries.filter { $0.isVisible && !$0.isBase }
        for entry in entries.filter({ $0.profile == preferredProfile.rawValue }) + entries
            where hashes.contains(entry.sha256) && recorded.insert(entry.sha256).inserted {
            receipts.append(FirmwareDownload(entry))
        }
        if stored == nil {
            for item in entries where item.isMarket && !hashes.contains(item.sha256) {
                let known = Self.legacyMarketHashes[item.version, default: []] +
                    FirmwareCatalog.market8Assets.filter { $0.tftVersion == item.version }.map(\.sha256)
                if let hash = known.first(where: { hashes.contains($0) }), recorded.insert(hash).inserted {
                    receipts.append(FirmwareDownload(item, cachedHash: hash))
                }
            }
        }
        if receipts != stored, let data = try? JSONEncoder().encode(receipts) {
            try? data.write(to: manifest, options: .atomic)
        }

        var targets = Set<String>()
        return receipts.compactMap { old in
            guard let next = index.updateTarget(for: old), !next.isBase,
                  !hashes.contains(next.sha256), targets.insert(next.sha256).inserted else { return nil }
            return FirmwareUpdate(downloaded: old, target: next)
        }
    }
}
