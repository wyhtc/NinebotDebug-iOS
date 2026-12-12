import Foundation

/// Additional automatic guards that do not depend on the user reading warnings.
///
/// Everything here fails closed: missing data never counts as "looks fine".
enum PackVoltageGuard {
    struct Verdict {
        let allowed: Bool
        let reason: String
        /// Target voltage differs from the currently stored meter profile.
        let changesVoltage: Bool
    }

    /// `measuredMilliVolts` is DIS 0xB1 (raw / 100 = volts).
    /// `derivedNominal` is the SoC-independent estimate from 0x1E / 0x44.
    /// `dashboardNominal` is DIS 0x92 (or the derived estimate when 0x92 is absent).
    static func evaluate(targetVoltage: Int,
                         measuredMilliVolts: Int,
                         derivedNominal: Int,
                         dashboardNominal: Int,
                         meterNominal: Int) -> Verdict {
        let changesVoltage = meterNominal > 0 && meterNominal != targetVoltage

        if measuredMilliVolts > 0 {
            let volts = Double(measuredMilliVolts) / 100.0
            if volts < 20 || volts > 95 {
                return Verdict(allowed: false,
                               reason: String(format: "实测电池电压 %.2fV 不在任何 48/60/72V 电池组的合理范围，本次未写入。请重新连接读取确认。", volts),
                               changesVoltage: changesVoltage)
            }
            switch targetVoltage {
            case 72 where volts < 56:
                return Verdict(allowed: false,
                               reason: String(format: "目标是 72V，但实测电池电压只有 %.2fV（72V 电池组空电也在 60V 左右）。疑似车型或电压选错，本次未写入。", volts),
                               changesVoltage: changesVoltage)
            case 60 where volts < 42 || volts > 72:
                return Verdict(allowed: false,
                               reason: String(format: "目标是 60V，但实测电池电压为 %.2fV，超出 60V 电池组范围。本次未写入。", volts),
                               changesVoltage: changesVoltage)
            case 48 where volts > 60:
                return Verdict(allowed: false,
                               reason: String(format: "目标是 48V，但实测电池电压为 %.2fV（48V 电池组满电约 54.6V）。疑似车型或电压选错，本次未写入。", volts),
                               changesVoltage: changesVoltage)
            default:
                break
            }
        }

        if derivedNominal > 0 && derivedNominal != targetVoltage {
            return Verdict(allowed: false,
                           reason: "仪表运行数据推算的标称电压为 \(derivedNominal)V，与目标 \(targetVoltage)V 不一致。本次未写入，请先核对车辆实际配置。",
                           changesVoltage: changesVoltage)
        }

        if dashboardNominal > 0 && dashboardNominal != targetVoltage {
            return Verdict(allowed: false,
                           reason: "仪表当前配置为 \(dashboardNominal)V，与目标 \(targetVoltage)V 不一致。跨电压等级写入风险最高，本次未写入。",
                           changesVoltage: changesVoltage)
        }

        return Verdict(allowed: true, reason: "", changesVoltage: changesVoltage)
    }
}

/// Per-launch write budget: stops people from hammering a parameter that keeps
/// reverting (temporary writes are supposed to revert after a power cycle).
final class WriteSessionGuard {
    static let shared = WriteSessionGuard()

    private let cooldown: TimeInterval = 60
    private let maxWrites = 3
    private var lastWriteAt: Date?
    private var writeCount = 0

    private init() {}

    /// Returns a blocking message, or nil when a write may start.
    func blockReason(now: Date = Date()) -> String? {
        if writeCount >= maxWrites {
            return "本次运行已经写入 \(writeCount) 次，达到上限。请彻底结束应用后重新打开，再核对车辆参数后决定是否继续。"
        }
        if let lastWriteAt {
            let elapsed = now.timeIntervalSince(lastWriteAt)
            if elapsed < cooldown {
                let remaining = Int((cooldown - elapsed).rounded(.up))
                return "写入后需要冷却 \(remaining) 秒再操作，避免连续重复写入。"
            }
        }
        return nil
    }

    func recordWrite(now: Date = Date()) {
        lastWriteAt = now
        writeCount += 1
    }
}

/// Remembers the four firmware versions per vehicle so a hardware swap or a
/// firmware update forces a fresh human confirmation before the next write.
enum FirmwareFingerprint {
    private static let defaults = UserDefaults.standard

    static func signature(_ result: BfgResult) -> String {
        [result.disDashboardVersionRaw,
         result.colorDisplayVersionRaw,
         result.centreControllerVersionRaw,
         result.disBfgVersionRaw]
            .map { $0 < 0 ? "----" : String(format: "%04X", $0 & 0xFFFF) }
            .joined(separator: "-")
    }

    private static func key(_ serial: String) -> String { "bfg.fw.\(serial)" }

    static func stored(for serial: String) -> String? {
        defaults.string(forKey: key(serial))
    }

    static func store(_ result: BfgResult, serial: String) {
        let value = signature(result)
        guard !value.contains("----") else { return }
        defaults.set(value, forKey: key(serial))
    }

    /// True when a previously seen combination no longer matches.
    static func changed(_ result: BfgResult, serial: String) -> Bool {
        guard let previous = stored(for: serial) else { return false }
        let current = signature(result)
        guard !current.contains("----") else { return false }
        return previous != current
    }
}
