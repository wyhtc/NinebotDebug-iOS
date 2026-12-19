import Foundation

/// 体积优化：很多「解速 / 救砖 / 彩蛋」固件与同车型的「原厂」只差几个字节，或在某处插入了一小段。
/// 包里只存一份整包（base），其余由 `Resources/Firmware/deltas.json` 的补丁重建。
///
/// 补丁格式：分号分隔的段
///   `c<偏移>,<长度>`  从 base 拷贝
///   `l<hex>`          字面量
/// 重建结果会交回 FirmwareCatalog.load 做明文 / 加密 SHA-256 校验，不一致会阻止写入。
enum FirmwareDeltas {
    private struct Entry: Decodable {
        let base: String
        let patch: String
    }

    private static let table: [String: Entry] = {
        guard let url = Bundle.main.url(forResource: "deltas", withExtension: "json", subdirectory: "Firmware"),
              let data = try? Data(contentsOf: url),
              let dict = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return dict
    }()

    static func isDerived(_ fileName: String) -> Bool { table[fileName] != nil }

    /// 用补丁从 base 重建内容；失败返回 nil。
    static func rebuild(_ fileName: String) -> Data? {
        guard let entry = table[fileName] else { return nil }
        // 允许链式（base 本身也可能是重建出来的）
        guard let base = FirmwareCatalog.readBundled(entry.base) else { return nil }
        return apply(base: base, patch: entry.patch)
    }

    static func apply(base: Data, patch: String) -> Data? {
        var out = Data()
        out.reserveCapacity(base.count)
        for raw in patch.split(separator: ";") where !raw.isEmpty {
            if raw.hasPrefix("c") {
                let nums = raw.dropFirst().split(separator: ",").compactMap { Int($0) }
                guard nums.count == 2, nums[0] >= 0, nums[1] >= 0,
                      nums[0] + nums[1] <= base.count else { return nil }
                let start = base.startIndex + nums[0]
                out.append(base[start..<(start + nums[1])])
            } else if raw.hasPrefix("l") {
                let hex = String(raw.dropFirst())
                guard hex.count % 2 == 0 else { return nil }
                let bytes = Hex.data(hex)
                guard bytes.count == hex.count / 2 else { return nil }
                out.append(bytes)
            } else {
                return nil
            }
        }
        return out
    }
}
