import Foundation

/// 可手动维护的车型表：BLE 广播名 / SN 前四位 → 车型名称。
enum VehicleModelCatalog {
    // ===== 手动维护区 =====
    private static let models: [(String, String)] = [
        ("2PDE", "MzMIX 2025"),
        ("2PDA", "MzMAX 2025"),
        ("0WDA", "MzMIX 2024"),
        ("2PDD", "Mz110"),
        ("2VDA", "MMAX110 Mk2"),
        ("2PDA", "MMAX2 110P"),
        ("1RDA", "MMAX2 110P"),
        ("1RDF", "MMAX2 110P EVA"),
        ("N4DE", "Dz110P"),
        ("N4DI", "Dz110P Mk2"),
        ("1PDB", "Kz110"),
        ("0KDK", "F2z110 MAX"),
        ("0MDA", "Cz90"),
        ("26DA", "Fz1 60"),
        ("36DC", "FZ330"),
        ("36DB", "Fz3 110"),
        ("3QDB", "Fz5 110"),
        ("4LDA", "Mz3 30"),
        ("4LDB", "Mz3 30闪骑"),
        ("2HDC", "N3 70c"),
    ]
    // ===== 手动维护区结束 =====

    private static let grouped: [String: (code: String, names: [String])] = {
        var result: [String: (String, [String])] = [:]
        for (code, name) in models {
            let key = code.uppercased()
            if var existing = result[key] {
                if !existing.1.contains(name) { existing.1.append(name) }
                result[key] = existing
            } else {
                result[key] = (key, [name])
            }
        }
        return result
    }()

    struct Match {
        let code: String
        let displayName: String
    }

    static func normalize(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func find(_ serial: String?) -> Match? {
        let value = normalize(serial)
        guard value.count >= 4 else { return nil }
        let code = String(value.prefix(4))
        guard let entry = grouped[code] else { return nil }
        return Match(code: entry.code, displayName: entry.names.joined(separator: " / "))
    }

    static func displayName(_ serial: String?) -> String? {
        find(serial)?.displayName
    }

    static func scanLabel(_ serial: String?) -> String? {
        if let match = find(serial) {
            return "\(match.displayName) (\(match.code))"
        }
        let text = normalize(serial)
        if looksLikeSerial(text) {
            return "未知车型 (\(String(text.prefix(4))))"
        }
        return nil
    }


    /// 广播名像不像车辆 SN：14–15 位字母数字。
    /// 之前只认车型表里有的前缀（或 0W 开头），遇到新车型（如 2TDA）会被过滤掉扫不出来。
    /// 现在：前缀在表里、0W 开头，或者 14–15 位字母数字且数字不少于 5 个，都当作车辆候选。
    static func looksLikeSerial(_ value: String?) -> Bool {
        let text = normalize(value)
        guard (14...15).contains(text.count),
              text.allSatisfy({ $0.isLetter || $0.isNumber }) else { return false }
        if grouped[String(text.prefix(4))] != nil || text.hasPrefix("0W") { return true }
        return text.filter({ $0.isNumber }).count >= 5
    }
}
