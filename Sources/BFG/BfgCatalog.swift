import Foundation

/// Shared, statically audited BFG Profile table.
enum BfgProfileCatalog {
    private static let coreByIndex: [Int] = [
        20000, 10500, 18000, 36000,
        10500, 26000, 14000, 38000,
        13000, 22000, 39000, 45000,
        46000, 55000, 52000, 18000
    ]

    static func expectedCore(_ profile: Int) -> Int {
        let value = profile & 0xFF
        let voltageCode = value & 0x0F
        let index = (value >> 4) & 0x0F
        guard voltageCode >= 0, voltageCode <= 2 else { return -1 }
        // Confirmed voltage-specific exception in the BFG Profile table.
        if index == 5 && voltageCode == 2 { return 24500 }
        return coreByIndex[index]
    }

    static func nominalVoltage(_ profile: Int) -> Int {
        switch profile & 0x0F {
        case 0: return 72
        case 1: return 60
        case 2: return 48
        default: return -1
        }
    }

    static func voltageCode(_ voltage: Int) -> Int {
        switch voltage {
        case 72: return 0
        case 48: return 2
        default: return 1
        }
    }

    /// Distinct capacities in Ah for one voltage code, ascending.
    static func capacities(forVoltage voltage: Int) -> [Double] {
        let code = voltageCode(voltage)
        var seen: [Double] = []
        for index in 0...0xF {
            let ah = Double(expectedCore((index << 4) | code)) / 1000.0
            if !seen.contains(ah) { seen.append(ah) }
        }
        return seen.sorted()
    }
}

/// DIS 0x92 voltage selector. This is independent of the BFG Profile encoding.
enum DisVoltageConfig {
    static func nominalVoltage(_ raw: Int) -> Int {
        guard raw >= 0, raw <= 0xFF else { return -1 }
        switch raw & 0x0F {
        case 1: return 72
        case 2: return 60
        case 3: return 48
        default: return -1
        }
    }

    static func target(currentRaw: Int, voltage: Int) throws -> Int {
        guard nominalVoltage(currentRaw) > 0 else {
            throw BfgError.protocolViolation("仪表配置值无法识别，禁止猜测写入")
        }
        let lowNibble: Int
        switch voltage {
        case 72: lowNibble = 1
        case 60: lowNibble = 2
        case 48: lowNibble = 3
        default: throw BfgError.protocolViolation("不支持的电压档位")
        }
        return (currentRaw & 0xF0) | lowNibble
    }

    static func isObserved(_ raw: Int) -> Bool {
        raw == 0xC1 || raw == 0xC2 || raw == 0x51 || raw == 0x52 || raw == 0x53
    }

    static func requiresExtraWarning(currentRaw: Int, targetRaw: Int) -> Bool {
        !isObserved(currentRaw) || !isObserved(targetRaw)
    }

    static func writePacket(_ targetRaw: Int) throws -> Data {
        guard nominalVoltage(targetRaw) > 0 else {
            throw BfgError.protocolViolation("无效的仪表配置目标值")
        }
        // Ninebot packet: length 2, phone -> DIS, write-with-reply, 0x92, LE16.
        return Data([0x5A, 0xA5, 0x02, 0x3E, 0x01, 0x02, 0x92, UInt8(targetRaw & 0xFF), 0x00])
    }
}

/// Resolves the dashboard nominal voltage from DIS 0x1E / 0x44.
enum DashboardVoltageResolver {
    struct Reading {
        let nominalVoltage: Int
        let calculatedVoltage: Double

        var isKnown: Bool { nominalVoltage > 0 }
    }

    private static let supported = [48, 60, 72]
    private static let maxDistanceVolts = 4.5

    static func resolve(energyWh: Int, remainingCapacityMah: Int) -> Reading {
        guard energyWh > 0, remainingCapacityMah >= 500 else {
            return Reading(nominalVoltage: -1, calculatedVoltage: .nan)
        }
        let calculated = Double(energyWh) * 1000.0 / Double(remainingCapacityMah)
        guard calculated.isFinite, calculated >= 35.0, calculated <= 85.0 else {
            return Reading(nominalVoltage: -1, calculatedVoltage: calculated)
        }
        var nearest = -1
        var distance = Double.greatestFiniteMagnitude
        for candidate in supported {
            let current = abs(calculated - Double(candidate))
            if current < distance {
                nearest = candidate
                distance = current
            }
        }
        return Reading(nominalVoltage: distance <= maxDistanceVolts ? nearest : -1,
                       calculatedVoltage: calculated)
    }
}

/// Chooses a readback strategy from validated normal or repeated compatibility reads.
enum CommunicationModeResolver {
    enum Mode: String {
        case standard
        case capacityScanCompat
        case unsupported
    }

    struct Decision {
        let mode: Mode
        let resolvedSoc: Int
        let resolvedCapacity: Int
        let writeSupported: Bool
        let reason: String
    }

    static func resolve(profile: Int,
                        bfgSoc: Int,
                        bfgCapacity: Int,
                        disSoc: Int,
                        disVoltage: Int,
                        dashboardVersion: Int,
                        bfgVersion: Int,
                        scannedCapacity: Int) -> Decision {
        let expectedCapacity = BfgProfileCatalog.expectedCore(profile)
        let profileValid = expectedCapacity > 0
        let bfgSocValid = isSocValid(bfgSoc)
        let disSocValid = isSocValid(disSoc)
        let fullBfgReadbackValid = profileValid && bfgSocValid && bfgCapacity == expectedCapacity

        let compatibilityEvidence = isCapacityPlausible(scannedCapacity)
        let anySocValid = bfgSocValid || disSocValid
        if profileValid && compatibilityEvidence && anySocValid {
            return Decision(mode: .capacityScanCompat,
                            resolvedSoc: bfgSocValid ? bfgSoc : disSoc,
                            resolvedCapacity: scannedCapacity,
                            writeSupported: true,
                            reason: "固件版本较旧或常规容量异常；已通过重复扫描识别有效容量")
        }
        if fullBfgReadbackValid {
            return Decision(mode: .standard,
                            resolvedSoc: bfgSoc,
                            resolvedCapacity: bfgCapacity,
                            writeSupported: true,
                            reason: "BFG Profile、SOC和容量回读一致")
        }
        let fallbackSoc = disSocValid ? disSoc : bfgSoc
        return Decision(mode: .unsupported,
                        resolvedSoc: fallbackSoc,
                        resolvedCapacity: -1,
                        writeSupported: false,
                        reason: "通信组合尚未验证，关键BFG回读不一致")
    }

    static func label(_ mode: Mode) -> String {
        switch mode {
        case .standard: return "标准完整回读"
        case .capacityScanCompat: return "兼容模式"
        case .unsupported: return "未验证通信组合"
        }
    }

    private static func isSocValid(_ value: Int) -> Bool {
        value >= 0 && value <= 100
    }

    private static func isCapacityPlausible(_ value: Int) -> Bool {
        value >= 5000 && value <= 100000
    }
}

/// Selects a trustworthy full-capacity value from repeated, read-only BFG probes.
enum CapacityCompatibilityResolver {
    static let registers = [0x0E, 0x0F, 0x1A, 0x1C, 0x1E]
    static let repeats = 3

    struct Result {
        let stableValues: [Int]
        let selectedCapacity: Int
        let selectedRegister: Int
        let reason: String

        func value(forRegister register: Int) -> Int {
            guard let index = CapacityCompatibilityResolver.registers.firstIndex(of: register) else {
                return -1
            }
            return stableValues[index]
        }
    }

    static func resolve(expectedCapacity: Int, readings: [[Int]]) -> Result {
        var stable = [Int](repeating: -1, count: registers.count)
        for index in 0..<stable.count where index < readings.count {
            stable[index] = stableValue(readings[index])
        }

        let cap0e = stable[0], cap0f = stable[1], cap1a = stable[2], cap1c = stable[3], cap1e = stable[4]

        // The abnormal 0Ah vehicle returned the same 26000mAh word from 0x0E/0x0F.
        if isPlausible(cap0e) && cap0e == cap0f {
            return Result(stableValues: stable, selectedCapacity: cap0e,
                          selectedRegister: 0x0E, reason: "0x0E与0x0F稳定一致")
        }
        if isPlausible(expectedCapacity) {
            if cap0e == expectedCapacity {
                return Result(stableValues: stable, selectedCapacity: cap0e,
                              selectedRegister: 0x0E, reason: "0x0E与Profile容量一致")
            }
            if cap0f == expectedCapacity {
                return Result(stableValues: stable, selectedCapacity: cap0f,
                              selectedRegister: 0x0F, reason: "0x0F与Profile容量一致")
            }
            if cap1c == expectedCapacity {
                return Result(stableValues: stable, selectedCapacity: cap1c,
                              selectedRegister: 0x1C, reason: "0x1C与Profile容量一致")
            }
        }
        if isPlausible(cap1c) && (cap1c == cap0e || cap1c == cap0f) {
            return Result(stableValues: stable, selectedCapacity: cap1c,
                          selectedRegister: 0x1C, reason: "常规容量与兼容候选一致")
        }
        if isPlausible(cap1a) && cap1a == cap1e {
            return Result(stableValues: stable, selectedCapacity: cap1a,
                          selectedRegister: 0x1A, reason: "0x1A与0x1E稳定一致")
        }
        if isPlausible(cap0e) {
            return Result(stableValues: stable, selectedCapacity: cap0e,
                          selectedRegister: 0x0E, reason: "0x0E连续读取稳定")
        }
        if isPlausible(cap0f) {
            return Result(stableValues: stable, selectedCapacity: cap0f,
                          selectedRegister: 0x0F, reason: "0x0F连续读取稳定")
        }
        if isPlausible(cap1c) {
            return Result(stableValues: stable, selectedCapacity: cap1c,
                          selectedRegister: 0x1C, reason: "0x1C连续读取稳定")
        }
        return Result(stableValues: stable, selectedCapacity: -1,
                      selectedRegister: -1, reason: "未找到稳定且合理的容量值")
    }

    private static func stableValue(_ values: [Int]) -> Int {
        for value in values where value >= 0 {
            let matches = values.filter { $0 == value }.count
            if matches >= 2 { return value }
        }
        return -1
    }

    static func isPlausible(_ value: Int) -> Bool {
        value >= 5000 && value <= 100000
    }
}

/// Exact firmware allowlist for DIS 0x92 writes. Unknown values fail closed.
enum DashboardWritePolicy {
    static let dashboard = 0x0259
    static let colorDisplay = 0x0155
    static let centre = 0x05CA
    static let meter = 0x0429

    static func allows(dashboard: Int, colorDisplay: Int, centre: Int, meter: Int) -> Bool {
        dashboard == Self.dashboard && colorDisplay == Self.colorDisplay
            && centre == Self.centre && meter == Self.meter
    }

    static let blockedMessage = "当前车辆不满足仪表盘写入条件，本次未发送写入指令。"
        + "请在参数写入页查看四项固件的核对结果；计量模块临时写入有独立条件。"
}

/// Bounded diagnostic reads for the dashboard and the BFG metering module.
enum RegisterReadPlan {
    static let dashboard = 0x01
    static let meter = 0x10

    static func supports(_ module: Int) -> Bool {
        module == dashboard || module == meter
    }

    static func length(module: Int, index: Int) throws -> Int {
        guard supports(module), index >= 0, index <= 0xFF else {
            throw BfgError.protocolViolation("Unsupported register scan target")
        }
        return module == meter && (index == 0x00 || index == 0x02) ? 1 : 2
    }

    static func request(module: Int, index: Int) throws -> Data {
        Data([0x5A, 0xA5, 0x01, 0x3E, UInt8(module), 0x01, UInt8(index),
              UInt8(try length(module: module, index: index))])
    }
}

enum WriteAccessPolicy {
    static func isReadOnlySerial(_ serial: String?) -> Bool {
        guard let serial else { return false }
        return serial.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("N")
    }
}

/// Decides whether a delayed vehicle update needs another read, never another write.
enum PostWriteCheckPolicy {
    static let maxReads = 3

    static func targetMatches(actualProfile: Int, expectedProfile: Int,
                              actualDisRaw: Int, expectedDisRaw: Int) -> Bool {
        if expectedProfile >= 0 { return actualProfile == expectedProfile }
        if expectedDisRaw >= 0 { return actualDisRaw == expectedDisRaw }
        return false
    }

    static func capacityPending(soc: Int, remainingCapacityRaw: Int) -> Bool {
        soc > 0 && remainingCapacityRaw == 0
    }

    static func shouldRetry(readsCompleted: Int, targetMatches: Bool, capacityPending: Bool) -> Bool {
        readsCompleted < maxReads && (!targetMatches || capacityPending)
    }
}

/// Monotonic-time gate shared by every parameter-write risk confirmation.
enum TimedRiskGate {
    static let dashboardSeconds = 30
    static let meterSeconds = 3
}
