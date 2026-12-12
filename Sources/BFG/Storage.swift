import Foundation

/// A vehicle the user has seen on BLE. Passwords live in memory only: a
/// process restart requires pairing again, exactly like the reference app.
struct Vehicle: Equatable {
    var serial: String
    var detail: String

    static func == (lhs: Vehicle, rhs: Vehicle) -> Bool { lhs.serial == rhs.serial }
}

struct BackupSnapshot {
    var profile: Int = -1
    var capacity: Int = -1
    var time: Date = .distantPast
    var valid: Bool { profile >= 0 && capacity > 0 }
}

/// Session-only credential cache plus persisted, non-secret calibration backups.
final class VehicleStore {
    static let shared = VehicleStore()

    private let defaults = UserDefaults.standard
    private var passwords: [String: Data] = [:]
    private var vehicles: [Vehicle] = []

    private init() {}

    var allVehicles: [Vehicle] { vehicles }

    /// Keeps a vehicle in the list, preserving the first detail seen.
    @discardableResult
    func remember(serial: String, detail: String) -> Bool {
        let normalized = serial.trimmingCharacters(in: .whitespaces).uppercased()
        guard normalized.range(of: "^[A-Z0-9]{14}$", options: .regularExpression) != nil else {
            return false
        }
        if let index = vehicles.firstIndex(where: { $0.serial == normalized }) {
            if vehicles[index].detail.isEmpty { vehicles[index].detail = detail }
            return false
        }
        vehicles.append(Vehicle(serial: normalized, detail: detail))
        return true
    }

    /// Removes the vehicle from the list and drops its in-memory credential.
    func remove(serial: String) {
        let normalized = serial.trimmingCharacters(in: .whitespaces).uppercased()
        vehicles.removeAll { $0.serial == normalized }
        passwords[normalized] = nil
    }

    func index(of serial: String) -> Int? {
        vehicles.firstIndex(where: { $0.serial.caseInsensitiveCompare(serial) == .orderedSame })
    }

    func vehicle(at index: Int) -> Vehicle? {
        guard index >= 0, index < vehicles.count else { return nil }
        return vehicles[index]
    }

    /// The session key material is the first 16 bytes of the 32-byte pairing
    /// password, exactly like the reference implementation's Arrays.copyOf(p, 16).
    func password(for serial: String) -> Data? {
        passwords[serial.uppercased()].map { Data($0.prefix(16)) }
    }

    func store(password32: Data, for serial: String) {
        passwords[serial.uppercased()] = password32
    }

    func clearCredentials() {
        passwords.removeAll()
    }

    // MARK: - Backups (non-secret)

    private func key(_ serial: String, _ suffix: String) -> String { "bfg.backup.\(serial).\(suffix)" }

    func firstBackup(_ serial: String) -> BackupSnapshot { load(serial, "first") }
    func prewriteBackup(_ serial: String) -> BackupSnapshot { load(serial, "prewrite") }

    private func load(_ serial: String, _ suffix: String) -> BackupSnapshot {
        guard let raw = defaults.dictionary(forKey: key(serial, suffix)),
              let profile = raw["profile"] as? Int,
              let capacity = raw["capacity"] as? Int else { return BackupSnapshot() }
        let time = raw["time"] as? Double ?? 0
        return BackupSnapshot(profile: profile, capacity: capacity, time: Date(timeIntervalSince1970: time))
    }

    private func save(_ snapshot: BackupSnapshot, serial: String, suffix: String) {
        let payload: [String: Any] = ["profile": snapshot.profile,
                                      "capacity": snapshot.capacity,
                                      "time": snapshot.time.timeIntervalSince1970]
        defaults.set(payload, forKey: key(serial, suffix))
    }

    /// Persists the very first pre-write state once; never overwrites.
    func saveSafetyBackup(serial: String, profile: Int, capacity: Int) {
        guard !firstBackup(serial).valid, profile >= 0, capacity > 0 else { return }
        save(BackupSnapshot(profile: profile, capacity: capacity, time: Date()), serial: serial, suffix: "first")
    }

    func savePrewriteBackup(serial: String, profile: Int, capacity: Int) {
        guard profile >= 0, capacity > 0 else { return }
        save(BackupSnapshot(profile: profile, capacity: capacity, time: Date()), serial: serial, suffix: "prewrite")
    }

    func lastConfirmedProfile(_ serial: String) -> Int {
        defaults.object(forKey: key(serial, "lastConfirmed")) as? Int ?? -1
    }

    func saveLastConfirmed(serial: String, profile: Int) {
        defaults.set(profile, forKey: key(serial, "lastConfirmed"))
        defaults.set(Date().timeIntervalSince1970, forKey: key(serial, "lastConfirmedTime"))
    }

    func disConfigBackup(_ serial: String) -> Int {
        defaults.object(forKey: key(serial, "dis92")) as? Int ?? -1
    }

    func saveDisConfigBackup(serial: String, raw: Int) {
        guard raw >= 0 else { return }
        defaults.set(raw, forKey: key(serial, "dis92"))
    }

    func clearAll() {
        vehicles.removeAll()
        passwords.removeAll()
        if let domain = Bundle.main.bundleIdentifier {
            let dictionary = defaults.persistentDomain(forName: domain) ?? [:]
            for key in dictionary.keys where key.hasPrefix("bfg.") {
                defaults.removeObject(forKey: key)
            }
        }
    }
}

/// Keeps one privacy-filtered BLE diagnostic session for user-initiated sharing.
final class DiagnosticRecorder {
    static let shared = DiagnosticRecorder()

    private let queue = DispatchQueue(label: "com.bfgtools.bfg.diagnostics")
    private var lines: [String] = []
    private var startedAt = Date()

    private init() {}

    var directory: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("bfg_diagnostics", isDirectory: true)
    }

    var latestFile: URL { directory.appendingPathComponent("latest_bfg_diagnostic.txt") }

    func start(serial: String, operation: String, target: Int) {
        queue.sync {
            lines.removeAll()
            startedAt = Date()
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
            lines.append("BFG capacity diagnostic")
            lines.append("format=6")
            lines.append("started=\(Self.stamp())")
            lines.append("app=\(version) (\(build))")
            lines.append("platform=iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
            lines.append("operation=\(operation)")
            if operation == BfgOperation.writeDisVoltage.rawValue {
                lines.append("targetDashboardVoltage=\(target)V")
            } else if operation == BfgOperation.registerScan.rawValue {
                lines.append(String(format: "scanModule=0x%02X", target & 0xFF))
            } else {
                lines.append(String(format: "targetProfile=0x%02X", target & 0xFF))
            }
            lines.append(String(repeating: "-", count: 40))
        }
    }

    func record(_ tag: String, _ text: String) {
        queue.async {
            self.lines.append("[\(Self.stamp())] \(tag) \(text)")
        }
    }

    func appendResult(_ result: BfgResult) {
        queue.async {
            self.lines.append("RESULT operation=\(result.operation.rawValue)")
            self.lines.append("RESULT beforeProfile=0x\(String(format: "%02X", result.beforeProfile & 0xFF))")
            self.lines.append("RESULT soc=\(result.displaySoc()) beforeCapacity=\(result.displayBeforeCapacity())")
            self.lines.append("RESULT afterProfile=0x\(String(format: "%02X", result.afterProfile & 0xFF)) afterCapacity=\(result.displayAfterCapacity())")
            self.lines.append("RESULT communicationMode=\(result.communicationMode.rawValue) reason=\(result.communicationModeReason)")
            self.lines.append("RESULT writeSupported=\(result.writeSupported) writeSent=\(result.writeCommandSent) ack=\(result.writeAckSeen)")
            self.lines.append("RESULT profileVerified=\(result.profileReadbackVerified) capacityVerified=\(result.capacityReadbackVerified)")
            self.lines.append("RESULT dashboardVersion=0x\(String(format: "%04X", result.disDashboardVersionRaw & 0xFFFF))")
            self.lines.append("RESULT colorDisplay=0x\(String(format: "%04X", result.colorDisplayVersionRaw & 0xFFFF))")
            self.lines.append("RESULT centre=0x\(String(format: "%04X", result.centreControllerVersionRaw & 0xFFFF))")
            self.lines.append("RESULT meter=0x\(String(format: "%04X", result.disBfgVersionRaw & 0xFFFF))")
            self.lines.append("RESULT disConfig=0x\(String(format: "%04X", result.disConfigRaw & 0xFFFF))")
            self.lines.append("RESULT disConfigTarget=0x\(String(format: "%04X", result.disConfigTargetRaw & 0xFFFF))")
            self.lines.append("RESULT disConfigAfter=0x\(String(format: "%04X", result.disConfigAfterRaw & 0xFFFF))")
            self.lines.append("RESULT scannedSelected=\(result.scannedSelectedCapacityRaw) register=\(result.scannedSelectedCapacityRegister)")
            for (name, value) in [("rawBeforeProfile", result.rawBeforeProfileFrame),
                                  ("rawBeforeSoc", result.rawBeforeSocFrame),
                                  ("rawBeforeCapacity", result.rawBeforeCapacityFrame),
                                  ("rawAfterProfile", result.rawAfterProfileFrame),
                                  ("rawAfterCapacity", result.rawAfterCapacityFrame)] where !value.isEmpty {
                self.lines.append("FRAME \(name)=\(value)")
            }
            self.lines.append(contentsOf: result.registerScanLog)
        }
    }

    /// Writes the latest session and returns the file URL.
    @discardableResult
    func flush() -> URL? {
        queue.sync {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                lines.append("--- end \(Self.stamp()) ---")
                let body = lines.joined(separator: "\n") + "\n"
                try body.write(to: latestFile, atomically: true, encoding: .utf8)
                return latestFile
            } catch {
                return nil
            }
        }
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}
