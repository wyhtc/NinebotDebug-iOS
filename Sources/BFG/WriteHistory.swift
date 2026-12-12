import Foundation

/// One write attempt or one refusal, kept in a human-readable form.
struct WriteRecord: Codable {
    /// Unix timestamp.
    var time: TimeInterval
    var serial: String
    /// "write" = a frame was transmitted, "blocked" = a gate refused before sending.
    var kind: String
    var targetType: String
    var targetVoltage: Int
    var targetCapacityAh: Double
    var beforeProfile: Int
    var beforeCapacityMah: Int
    var afterProfile: Int
    var afterCapacityMah: Int
    var disConfigBefore: Int
    var disConfigAfter: Int
    var measuredMilliVolts: Int
    var firmware: String
    var verified: Bool
    var note: String
}

/// Append-only write history, exported as a readable report plus CSV.
final class WriteHistoryStore {
    static let shared = WriteHistoryStore()

    private let queue = DispatchQueue(label: "com.bfgtools.bfg.history")
    private let maxRecords = 200
    private var records: [WriteRecord]

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("bfg_write_history.json")
    }

    private static var exportDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("bfg_exports", isDirectory: true)
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL),
           let decoded = try? JSONDecoder().decode([WriteRecord].self, from: data) {
            records = decoded
        } else {
            records = []
        }
    }

    // MARK: - Recording

    func append(_ record: WriteRecord) {
        queue.sync {
            records.append(record)
            if records.count > maxRecords {
                records.removeFirst(records.count - maxRecords)
            }
            persist()
        }
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: Self.fileURL, options: .atomic)
        } catch {
            // History is best-effort; a failed write must never block calibration.
        }
    }

    func count(for serial: String) -> Int {
        queue.sync { records.filter { $0.serial.caseInsensitiveCompare(serial) == .orderedSame }.count }
    }

    func records(for serial: String) -> [WriteRecord] {
        queue.sync {
            records.filter { $0.serial.caseInsensitiveCompare(serial) == .orderedSame }
                .sorted { $0.time > $1.time }
        }
    }

    func clear() {
        queue.sync {
            records.removeAll()
            persist()
        }
    }

    // MARK: - Export

    /// Writes `<serial>.txt` and `.csv` into Documents/bfg_exports and returns both URLs.
    func export(serial: String) -> [URL] {
        let items = records(for: serial)
        guard !items.isEmpty else { return [] }
        let stamp = Self.fileStamp.string(from: Date())
        do {
            try FileManager.default.createDirectory(at: Self.exportDirectory, withIntermediateDirectories: true)
        } catch {
            return []
        }

        let textURL = Self.exportDirectory.appendingPathComponent("bfg-write-history-\(serial)-\(stamp).txt")
        let csvURL = Self.exportDirectory.appendingPathComponent("bfg-write-history-\(serial)-\(stamp).csv")

        var urls: [URL] = []
        if (try? Self.textReport(serial: serial, records: items).write(to: textURL, atomically: true, encoding: .utf8)) != nil {
            urls.append(textURL)
        }
        if (try? Self.csvReport(records: items).write(to: csvURL, atomically: true, encoding: .utf8)) != nil {
            urls.append(csvURL)
        }
        return urls
    }

    // MARK: - Formatting

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let fileStamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private static func voltageName(_ profile: Int) -> String {
        switch profile & 0x0F {
        case 0: return "72V"
        case 1: return "60V"
        case 2: return "48V"
        default: return "--"
        }
    }

    private static func capacity(_ mah: Int) -> String {
        guard mah >= 0 else { return "--" }
        let ah = Double(mah) / 1000.0
        return mah % 1000 == 0 ? String(format: "%.0fAh", ah) : String(format: "%.1fAh", ah)
    }

    private static func volts(_ milliVolts: Int) -> String {
        milliVolts > 0 ? String(format: "%.2fV", Double(milliVolts) / 100.0) : "--"
    }

    private static func position(_ type: String) -> String {
        switch type {
        case "dashboard": return "仪表盘"
        case "meter": return "计量模块"
        default: return "--"
        }
    }

    private static func textReport(serial: String, records: [WriteRecord]) -> String {
        var lines: [String] = []
        lines.append("BFG 电量校准 · 写入历史")
        lines.append("车辆序列号：\(serial)")
        lines.append("导出时间：\(stamp.string(from: Date()))")
        lines.append("记录条数：\(records.count)（新的在上）")
        lines.append(String(repeating: "=", count: 46))
        for record in records {
            let when = stamp.string(from: Date(timeIntervalSince1970: record.time))
            let kind = record.kind == "write" ? "写入" : "已拦截"
            lines.append("")
            lines.append("[\(when)] \(kind) · \(position(record.targetType)) \(record.targetVoltage)V / \(String(format: "%.1f", record.targetCapacityAh))Ah")
            if record.kind == "write" {
                lines.append("  写入前：\(voltageName(record.beforeProfile)) · \(capacity(record.beforeCapacityMah))"
                             + "   写入后：\(voltageName(record.afterProfile)) · \(capacity(record.afterCapacityMah))")
                lines.append("  回读确认：\(record.verified ? "是" : "否（结果未确认）")")
                lines.append("  仪表配置：0x\(String(format: "%04X", record.disConfigBefore & 0xFFFF))"
                             + " → 0x\(String(format: "%04X", record.disConfigAfter & 0xFFFF))")
            }
            lines.append("  实测电池电压：\(volts(record.measuredMilliVolts))")
            lines.append("  固件组合：\(record.firmware)")
            if !record.note.isEmpty {
                lines.append("  备注：\(record.note)")
            }
        }
        lines.append("")
        lines.append(String(repeating: "=", count: 46))
        lines.append("说明：被拦截的记录表示工具在发送任何写入指令前主动拒绝，车辆参数未被修改。")
        lines.append("      写入记录不代表参数一定持久生效；计量模块写入断电后可能恢复原值。")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func csvReport(records: [WriteRecord]) -> String {
        var rows: [String] = []
        rows.append("time,kind,target_type,target_voltage,target_capacity_ah,before_profile,before_capacity_mah,"
                    + "after_profile,after_capacity_mah,dis_config_before,dis_config_after,measured_mv,firmware,verified,note")
        for record in records {
            let fields = [
                stamp.string(from: Date(timeIntervalSince1970: record.time)),
                record.kind,
                record.targetType,
                String(record.targetVoltage),
                String(format: "%.2f", record.targetCapacityAh),
                String(format: "0x%02X", record.beforeProfile & 0xFF),
                String(record.beforeCapacityMah),
                String(format: "0x%02X", record.afterProfile & 0xFF),
                String(record.afterCapacityMah),
                String(format: "0x%04X", record.disConfigBefore & 0xFFFF),
                String(format: "0x%04X", record.disConfigAfter & 0xFFFF),
                String(record.measuredMilliVolts),
                record.firmware,
                record.verified ? "yes" : "no",
                record.note
            ]
            rows.append(fields.map(csvEscape).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
