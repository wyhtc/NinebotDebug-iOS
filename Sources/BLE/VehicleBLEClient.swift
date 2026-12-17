import Foundation
import CoreBluetooth

struct ScanHit: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    let name: String
    let rssi: Int
    let manufacturerIds: [Int]

    var modelLabel: String? {
        VehicleModelCatalog.scanLabel(name)
    }

    var isVehicleCandidate: Bool {
        guard !name.isEmpty, !name.hasPrefix("NBNavi") else { return false }
        return VehicleModelCatalog.looksLikeSerial(name)
    }

    var shortIdentifier: String {
        let text = id.uuidString.replacingOccurrences(of: "-", with: "")
        return "****" + String(text.suffix(5))
    }
}

struct VehicleIdentity {
    let savedKey: Bool
    let authParameter: [UInt8]
    let serialBytes: Data
    let serial: String

    var maskedSerial: String {
        serial.count < 4 ? "****" : "****" + String(serial.suffix(4))
    }
}

/// CoreBluetooth 版的 VehicleBleClient：帧格式、认证流程、IAP 时序与安卓版一致。
final class VehicleBLEClient: NSObject {
    static let serviceNordic = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static let txNordic = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let rxNordic = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    static let serviceNinebot = CBUUID(string: "6E400001-0000-0000-006E-696E65626F74")
    static let txNinebot = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    static let rxNinebot = CBUUID(string: "6E400003-0000-0000-006E-696E65626F74")

    // 协议常量（来自 VehicleBleClient.java）
    private static let disBoardId = 1
    private static let tftBoardId = 0x23
    private static let protocolBtId = 0x3E
    private static let cmdIapBegin = 7
    private static let cmdIapWrite = 8
    private static let cmdIapCrc = 9
    private static let cmdIapReset = 10
    private static let cmdWriteNoResponse = 3
    private static let disHandleRgb1Index = 142
    private static let disHandleRgb2Index = 157
    private static let disIapLength = 128
    private static let tftIapLength = 128
    private static let tftPacketInterval: UInt64 = 10_000_000
    private static let rgbInterval: UInt64 = 120_000_000
    private static let resetSettle: UInt64 = 1_500_000_000

    // MARK: - 回调（全部在主线程触发）

    var onStatus: ((String) -> Void)?
    var onLog: ((String) -> Void)?
    var onIdentity: ((VehicleIdentity) -> Void)?
    var onAuthenticated: (() -> Void)?
    var onDisconnected: ((String) -> Void)?
    var onScanUpdate: (([ScanHit]) -> Void)?
    var onScanFinished: (() -> Void)?
    var onBluetoothState: ((CBManagerState) -> Void)?

    // MARK: - 状态

    let queue = DispatchQueue(label: "com.reawork.ninebot.ble")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var rxCharacteristic: CBCharacteristic?
    private var encryption: NinebotEncryption2?
    private var deviceName = ""
    private(set) var identity: VehicleIdentity?
    private(set) var authenticated = false
    private(set) var connected = false
    private(set) var busy = false

    private var counter = 2
    private var highestReceived = -1
    private var receiveBuffer = Data()
    private var writeQueue: [Data] = []
    private struct WriteWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    private var writeWaiters: [WriteWaiter] = []
    private var writeInFlight = false
    private var hasWrittenOnce = false
    private var scanTimer: DispatchWorkItem?

    private var scanHits: [UUID: ScanHit] = [:]
    private var scanning = false

    private struct PendingRequest {
        let id: UUID
        let predicate: (Data) -> Bool
        let initial: Bool
        var interim: ((Data) -> Void)?
        let continuation: CheckedContinuation<Data, Error>
        var timeout: DispatchWorkItem?
    }

    private var pending: PendingRequest?
    /// 把已认证的加密会话借给其他协议层（BFG 校准）使用
    private var sharedFrameHandler: ((Data) -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: queue,
            options: [
                CBCentralManagerOptionShowPowerAlertKey: true,
                // App 被系统回收后，靠 BLE 事件重新拉起并恢复连接（刷机时尤其重要）
                CBCentralManagerOptionRestoreIdentifierKey: VehicleBLEClient.restoreIdentifier,
            ]
        )
    }

    static let restoreIdentifier = "com.reawork.tftpatcher.central"

    // MARK: - 扫描

    func startScan(unfiltered: Bool) {
        queue.async {
            guard self.central.state == .poweredOn else {
                self.emitStatus("请先开启系统蓝牙（iOS 设置 › 蓝牙）")
                DispatchQueue.main.async { self.onScanFinished?() }
                return
            }
            guard !self.scanning else {
                self.emitStatus("扫描正在进行，请等待本次扫描结束")
                return
            }
            self.scanning = true
            self.scanUnfiltered = unfiltered
            self.scanHits.removeAll()
            self.emitStatus(unfiltered
                ? "无过滤扫描中：正在收集全部 BLE 广播…"
                : "扫描中，请让车辆仪表保持通电…")
            self.central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
            let work = DispatchWorkItem { [weak self] in self?.finishScan() }
            self.scanTimer = work
            self.queue.asyncAfter(deadline: .now() + 12, execute: work)
        }
    }

    private var scanUnfiltered = false

    func stopScan() {
        queue.async { self.finishScan() }
    }

    private func finishScan() {
        guard scanning else { return }
        scanTimer?.cancel()
        scanning = false
        central.stopScan()
        var hits = Array(scanHits.values)
        if !scanUnfiltered {
            hits = hits.filter { $0.isVehicleCandidate || VehicleModelCatalog.displayName($0.name) != nil }
        }
        hits.sort { $0.rssi > $1.rssi }
        let unfiltered = scanUnfiltered
        scanUnfiltered = false
        DispatchQueue.main.async {
            self.onScanUpdate?(hits)
            self.onScanFinished?()
        }
        if hits.isEmpty {
            emitStatus(unfiltered
                ? "无过滤扫描未发现 BLE 广播，请缩短距离后重试"
                : "没有扫描到九号车辆，请缩短距离后重试")
        } else if !unfiltered && hits.count == 1 {
            emitStatus("已找到目标车辆：\(hits[0].name)")
        } else {
            emitStatus(unfiltered ? "无过滤扫描完成，请人工选择设备" : "扫描完成，请选择车辆")
        }
    }

    // MARK: - 连接

    /// 同一台车已经在连/已连接时，不再重复 teardown（否则会把刚建立的会话打断）
    private func isConnectionActive(for id: UUID) -> Bool {
        guard let p = peripheral, p.identifier == id else { return false }
        return connected || p.state == .connecting || p.state == .connected
    }

    func connect(_ hit: ScanHit) {
        queue.async {
            if self.isConnectionActive(for: hit.id) {
                self.emitLog("[BLE] 已在连接该设备，忽略重复连接")
                return
            }
            self.finishScan()
            self.teardown(reason: nil)
            self.deviceName = hit.name
            self.peripheral = hit.peripheral
            hit.peripheral.delegate = self
            self.emitStatus("正在连接 \(hit.name)…")
            self.central.connect(hit.peripheral, options: nil)
        }
    }

    func disconnect() {
        queue.async { self.teardown(reason: "已断开车辆连接") }
    }

    /// 绕过扫描，直接用系统记住的 UUID 重连（车不广播时唯一的办法）。
    func connectKnown(id: UUID, name: String) {
        queue.async {
            if self.isConnectionActive(for: id) {
                self.emitLog("[BLE] 已在连接该设备，忽略重复连接")
                return
            }
            self.finishScan()
            self.teardown(reason: nil)
            let known = self.central.retrievePeripherals(withIdentifiers: [id])
            guard let target = known.first else {
                self.emitStatus("系统里已经没有这台设备的记录，请让仪表断电重启后再扫描")
                DispatchQueue.main.async { self.onDisconnected?("未找到已保存的设备") }
                return
            }
            self.deviceName = name
            self.peripheral = target
            target.delegate = self
            self.emitStatus("正在直连上次的设备 \(name)…")
            self.central.connect(target, options: nil)
        }
    }

    private func teardown(reason: String?) {
        if let peripheral {
            central.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        connected = false
        authenticated = false
        identity = nil
        encryption = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        writeQueue.removeAll()
        let waiters = writeWaiters
        writeWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: BLEError.message("蓝牙连接已断开"))
        }
        receiveBuffer = Data()
        if let pending {
            self.pending = nil
            pending.timeout?.cancel()
            pending.continuation.resume(throwing: BLEError.message("蓝牙连接已断开"))
        }
        if let reason {
            DispatchQueue.main.async { self.onDisconnected?(reason) }
        }
    }

    // MARK: - 认证

    func readIdentity() async throws -> VehicleIdentity {
        let plain = try await performRequest(
            initial: true,
            timeout: 6,
            predicate: { $0.count >= 37 && $0.u8(3) == 0x04 && $0.u8(5) == 0x5B }
        ) {
            try self.sendInitial(Hex.data("5AA5003E045B00"))
        }

        guard plain.count >= 37 else { throw BLEError.message("车辆身份应答过短") }
        let auth = Array(plain.slice(7, 23))
        let serialBytes = plain.slice(23, 37)
        let serial = String(bytes: serialBytes, encoding: .ascii)?
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""

        guard serial.count == 14,
              serial.allSatisfy({ $0.isLetter || $0.isNumber }) else {
            throw BLEError.message("车辆未返回有效的 14 位序列号")
        }

        let vehicle = VehicleIdentity(
            savedKey: plain.u8(6) != 0,
            authParameter: auth,
            serialBytes: serialBytes,
            serial: serial
        )
        identity = vehicle
        DispatchQueue.main.async { self.onIdentity?(vehicle) }
        return vehicle
    }

    /// 取消当前挂起的请求，让配对/登录可以立刻抢到通道
    func cancelPendingRequest(_ reason: String = "已取消上一条请求") {
        queue.async {
            guard self.pending != nil else { return }
            self.completePending(with: .failure(BLEError.message(reason)))
        }
    }

    func login(key: [UInt8]) async throws {
        guard let identity else { throw BLEError.message("尚未读取到车辆身份") }
        guard identity.savedKey else {
            throw BLEError.message("车辆没有已保存的 BLE 密码，请先临时配对")
        }
        try await runOnQueue {
            try self.encryption?.establish(password: key, auth: identity.authParameter)
            self.counter = 2
            self.highestReceived = -1
        }
        self.emitStatus("正在使用本机保存的密钥认证…")
        do {
            try await authenticate(identity)
        } catch {
            self.emitStatus("第一次认证没回应，500ms 后重试…")
            try await Task.sleep(nanoseconds: 500_000_000)
            try await authenticate(identity)
        }
    }

    func pair() async throws -> [UInt8] {
        guard let identity else { throw BLEError.message("尚未读取到车辆身份") }
        guard encryption != nil else {
            throw BLEError.message("连接已断开（会话丢失），请重新连接后再配对")
        }
        cancelPendingRequest()
        let secret = NinebotEncryption2.randomBytes(32)
        try await runOnQueue {
            try self.encryption?.establish(password: Array(secret[0..<16]), auth: identity.authParameter)
            self.counter = 2
            self.highestReceived = -1
        }
        self.emitStatus("正在准备临时配对…")
        for _ in 0..<3 {
            try await runOnQueue {
                try self.sendEncryptedNoWait(Hex.data("5AA50E3E045D00") + identity.serialBytes)
            }
            try await Task.sleep(nanoseconds: 510_000_000)
        }

        try await runOnQueue {
            try self.encryption?.establishPairing(auth: identity.authParameter)
            self.highestReceived = -1
        }

        let reply = try await performRequest(
            initial: false,
            timeout: 60,
            predicate: { $0.count >= 7 && $0.u8(3) == 0x04 && $0.u8(5) == 0x5C && $0.u8(6) != 0 },
            interim: { frame in
                if frame.u8(6) == 0 {
                    self.emitStatus("请在车辆按键上确认配对，最多等待 60 秒…")
                }
            }
        ) {
            try self.sendEncryptedRequest(Hex.data("5AA5203E045C00") + Data(secret))
        }

        guard reply.u8(6) == 1 else { throw BLEError.message("车辆拒绝临时配对") }
        self.emitStatus("配对已确认，正在完成认证…")

        try await runOnQueue {
            try self.encryption?.establish(password: Array(secret[0..<16]), auth: identity.authParameter)
        }
        try await authenticate(identity)
        return Array(secret[0..<16])
    }

    private func authenticate(_ identity: VehicleIdentity) async throws {
        let reply = try await performRequest(
            initial: false,
            timeout: 6,
            predicate: { $0.count >= 7 && $0.u8(3) == 0x04 && $0.u8(5) == 0x5D },
            teardownOnTimeout: false
        ) {
            try self.sendEncryptedRequest(Hex.data("5AA50E3E045D00") + identity.serialBytes)
        }
        guard reply.u8(6) == 1 else { throw BLEError.message("车辆拒绝认证") }
        self.authenticated = true
        DispatchQueue.main.async { self.onAuthenticated?() }
    }

    // MARK: - 灯条

    func setHandleRGB(_ rgb: Data, useResponseWrite: Bool = true) async throws {
        guard authenticated else { throw BLEError.message("车辆尚未完成 Encryption2 认证") }
        guard rgb.count == 4 else { throw BLEError.message("灯条颜色必须是 4 字节 RGBW") }

        // 安卓用 WRITE_NO_RESPONSE；iOS 上部分车机固件会静默丢弃无应答写，
        // 所以这里强制走 ATT 带应答写，至少能确认包到了对端 GATT 层。
        let first = try await runOnQueue { try self.encryptedBoardFrame(index: Self.disHandleRgb1Index, data: rgb) }
        if useResponseWrite {
            try await writeWithResponse(first, label: "RGB1 142")
        } else {
            try await runOnQueue { self.enqueueWrite(first) }
        }
        try await Task.sleep(nanoseconds: 180_000_000)
        let second = try await runOnQueue { try self.encryptedBoardFrame(index: Self.disHandleRgb2Index, data: rgb) }
        if useResponseWrite {
            try await writeWithResponse(second, label: "RGB2 157")
        } else {
            try await runOnQueue { self.enqueueWrite(second) }
        }
        emitLog("[RGB] 142/157 已发送 (\(Hex.spaced(rgb))) · \(useResponseWrite ? "带应答" : "无应答")")
    }

    private func encryptedBoardFrame(index: Int, data: Data) throws -> Data {
        let plain = Self.buildBoardPlainFrame(
            board: Self.disBoardId,
            command: Self.cmdWriteNoResponse,
            index: index,
            data: data
        )
        let counter = try nextCounter()
        guard let encryption else { throw BLEError.message("Encryption2 会话尚未建立") }
        return try encryption.encryptFrame(counter: counter, plain: plain)
    }

    private func writeWithResponse(_ data: Data, label: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                guard let peripheral = self.peripheral, let tx = self.txCharacteristic else {
                    continuation.resume(throwing: BLEError.message("\(label)：蓝牙写入通道不可用"))
                    return
                }
                guard tx.properties.contains(.write) else {
                    // 特性不支持带应答写，退回无应答队列
                    self.enqueueWrite(data)
                    continuation.resume()
                    return
                }
                let waiter = WriteWaiter(id: UUID(), continuation: continuation)
                self.writeWaiters.append(waiter)
                peripheral.writeValue(data, for: tx, type: .withResponse)
                self.queue.asyncAfter(deadline: .now() + 3) {
                    guard let index = self.writeWaiters.firstIndex(where: { $0.id == waiter.id }) else { return }
                    let stale = self.writeWaiters.remove(at: index)
                    stale.continuation.resume(throwing: BLEError.message("\(label)：等待写入确认超时"))
                }
            }
        }
    }

    /// 通用收发：发送一帧明文并等待匹配的回应（用于 BFG 计量模块寄存器）
    func sendPlain(_ plain: Data, timeout: Double = 4,
                   match: @escaping (Data) -> Bool) async throws -> Data {
        try await performRequest(initial: false, timeout: timeout,
                                 predicate: match, teardownOnTimeout: false) {
            try self.sendEncryptedRequest(plain)
        }
    }

    // MARK: - 共享会话（给 BFG 校准复用同一条连接与同一个加密会话）

    /// 复用已有会话收发；调用方负责协议时序与超时
    func attachSharedSession(_ handler: @escaping (Data) -> Void) {
        queue.async { self.sharedFrameHandler = handler }
    }

    func detachSharedSession() {
        queue.async { self.sharedFrameHandler = nil }
    }

    /// 用当前会话加密并发送一帧明文（不等待回应，回应通过 attachSharedSession 回调）
    func sendSharedPlain(_ plain: Data) throws {
        try queue.sync {
            guard encryption != nil else { throw BLEError.message("会话尚未建立") }
            try sendEncryptedRequest(plain)
        }
    }

    var isSessionReady: Bool {
        queue.sync { encryption != nil }
    }

    // MARK: - 油门爆闪（F2 / F3）

    func readThrottleFlash() async throws -> ThrottleLighting.Settings {
        let reply = try await performRequest(
            initial: false,
            timeout: 5,
            predicate: { ThrottleLighting.isSettingsReply($0) },
            teardownOnTimeout: false
        ) {
            try self.sendEncryptedRequest(ThrottleLighting.readSettingsRequest())
        }
        return try ThrottleLighting.settings(from: reply)
    }

    func writeThrottleFlash(_ settings: ThrottleLighting.Settings) async throws -> ThrottleLighting.Settings {
        let checked = try settings.validated()
        let reply = try await performRequest(
            initial: false,
            timeout: 5,
            predicate: { ThrottleLighting.isSettingsReply($0) },
            teardownOnTimeout: false
        ) {
            try self.sendEncryptedRequest(ThrottleLighting.setRequest(checked))
        }
        return try ThrottleLighting.settings(from: reply)
    }

    func resetThrottleFlash() async throws -> ThrottleLighting.Settings {
        let reply = try await performRequest(
            initial: false,
            timeout: 5,
            predicate: { ThrottleLighting.isSettingsReply($0) },
            teardownOnTimeout: false
        ) {
            try self.sendEncryptedRequest(ThrottleLighting.resetSettingsRequest())
        }
        return try ThrottleLighting.settings(from: reply)
    }

    func readThrottleInputs() async throws -> ThrottleLighting.Inputs {
        let reply = try await performRequest(
            initial: false,
            timeout: 5,
            predicate: { ThrottleLighting.isInputsReply($0) },
            teardownOnTimeout: false
        ) {
            try self.sendEncryptedRequest(ThrottleLighting.readInputsRequest())
        }
        return try ThrottleLighting.inputs(from: reply)
    }

    // MARK: - 灯效与功率（F0/F1/F4/F5）

    func readLighting() async throws -> LightingProtocol.Settings {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { LightingProtocol.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(LightingProtocol.readRequest())
        }
        return try LightingProtocol.settings(from: reply)
    }

    func writeLighting(_ settings: LightingProtocol.Settings) async throws -> LightingProtocol.Settings {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { LightingProtocol.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(LightingProtocol.setRequest(settings))
        }
        return try LightingProtocol.settings(from: reply)
    }

    func resetLighting() async throws -> LightingProtocol.Settings {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { LightingProtocol.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(LightingProtocol.resetRequest())
        }
        return try LightingProtocol.settings(from: reply)
    }

    func readPBreathe() async throws -> (Int, Int, Int) {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PBreathe.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PBreathe.readRequest())
        }
        return try PBreathe.color(from: reply)
    }

    func writePBreathe(red: Int, green: Int, blue: Int) async throws -> (Int, Int, Int) {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PBreathe.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PBreathe.setRequest(red: red, green: green, blue: blue))
        }
        return try PBreathe.color(from: reply)
    }

    func resetPBreathe() async throws -> (Int, Int, Int) {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PBreathe.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PBreathe.resetRequest())
        }
        return try PBreathe.color(from: reply)
    }





    func readPowerDiagnostic() async throws -> PowerDiagnostic.Sample {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PowerDiagnostic.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PowerDiagnostic.readRequest())
        }
        return try PowerDiagnostic.sample(from: reply)
    }

    func readPowerPeak() async throws -> PowerPeak.Snapshot {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PowerPeak.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PowerPeak.readRequest())
        }
        return try PowerPeak.snapshot(from: reply)
    }

    func writePowerPeak(_ settings: PowerPeak.Settings) async throws -> PowerPeak.Snapshot {
        let request = try PowerPeak.setRequest(settings)
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PowerPeak.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(request)
        }
        return try PowerPeak.snapshot(from: reply)
    }

    func clearPowerPeak() async throws -> PowerPeak.Snapshot {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { PowerPeak.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(PowerPeak.clearPeakRequest())
        }
        return try PowerPeak.snapshot(from: reply)
    }

    // MARK: - MZ3 速度显示开关（DIS 0xFE）

    struct Mz3SpeedToggle: Equatable {
        let unlocked: Bool
        let raw: Int
    }

    private static let mz3SpeedReg = 0xFE
    private static let mz3UnlockMagic = 0x5A01
    private static let mz3LockMagic = 0x5A00

    private func mz3BoardFrame(command: Int, index: Int, payload: [UInt8]) -> Data {
        Data([0x5A, 0xA5, UInt8(payload.count & 0xFF), 0x3E, 0x01, UInt8(command), UInt8(index)] + payload)
    }

    private func mz3ReadReply(_ value: Data) -> Bool {
        value.count >= 9
            && value.u8(0) == 0x5A && value.u8(1) == 0xA5
            && value.u8(3) == 0x01 && value.u8(4) == 0x3E
            && value.u8(5) == 0x04 && value.u8(6) == 0xFE
    }

    private func mz3WriteAck(_ value: Data) -> Bool {
        guard value.count >= 7,
              value.u8(0) == 0x5A, value.u8(1) == 0xA5,
              value.u8(3) == 0x01, value.u8(4) == 0x3E,
              value.u8(5) == 0x05 else { return false }
        if value.u8(6) == 0xFE { return true }
        if value.count >= 8 && value.u8(7) == 0xFE { return true }
        return value.count == 7 && value.u8(6) == 0
    }

    func readMz3SpeedUnlock() async throws -> Mz3SpeedToggle {
        try await exchangeMz3SpeedUnlock(nil)
    }

    func setMz3SpeedUnlock(_ unlock: Bool) async throws -> Mz3SpeedToggle {
        try await exchangeMz3SpeedUnlock(unlock)
    }

    private func exchangeMz3SpeedUnlock(_ target: Bool?) async throws -> Mz3SpeedToggle {
        guard authenticated else { throw BLEError.message("车辆尚未完成 Encryption2 认证") }

        if let target {
            let magic = target ? Self.mz3UnlockMagic : Self.mz3LockMagic
            let payload: [UInt8] = [UInt8(magic & 0xFF), UInt8((magic >> 8) & 0xFF)]
            _ = try await performRequest(initial: false, timeout: 3,
                                         predicate: { self.mz3WriteAck($0) },
                                         teardownOnTimeout: false) {
                try self.sendEncryptedRequest(self.mz3BoardFrame(command: 0x02, index: Self.mz3SpeedReg, payload: payload))
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }

        let reply = try await performRequest(initial: false, timeout: 3,
                                             predicate: { self.mz3ReadReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(self.mz3BoardFrame(command: 0x01, index: Self.mz3SpeedReg, payload: [0x02]))
        }
        let raw = Int(reply.u8(7)) | (Int(reply.u8(8)) << 8)
        let unlocked = raw == Self.mz3UnlockMagic
        if let target, unlocked != target {
            throw BLEError.message(String(format: "写入校验不一致（回读 0x%04X），请确认已刷入 MZ3 30 可控速度显示固件", raw))
        }
        return Mz3SpeedToggle(unlocked: unlocked, raw: raw)
    }

    /// 探测当前 DIS 是否支持 F1 灯效协议（即是否刷了灯效固件 v12）
    func probeLightingFirmware() async -> Bool {
        do {
            _ = try await sendPlain(LightingProtocol.readRequest(), timeout: 2) { LightingProtocol.isReply($0) }
            return true
        } catch {
            return false
        }
    }

    // MARK: - 显示修复（F7）

    func readDisplayCap() async throws -> Bool {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { DisplayCap.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(DisplayCap.readRequest())
        }
        return try DisplayCap.enabled(from: reply)
    }

    func setDisplayCap(_ enabled: Bool) async throws -> Bool {
        let reply = try await performRequest(initial: false, timeout: 5,
                                             predicate: { DisplayCap.isReply($0) },
                                             teardownOnTimeout: false) {
            try self.sendEncryptedRequest(DisplayCap.setRequest(enabled))
        }
        return try DisplayCap.enabled(from: reply)
    }

    // MARK: - OTA

    func writeDIS(
        firmware: Data,
        onStage: @escaping (String) -> Void,
        onProgress: @escaping (Int, Int, Int) -> Void
    ) async throws {
        guard authenticated else { throw BLEError.message("车辆尚未完成 Encryption2 认证") }
        busy = true
        defer { busy = false }

        let checksum = ninebotIapChecksum(firmware)
        let packetCount = (firmware.count + Self.disIapLength - 1) / Self.disIapLength
        onStage("DIS OTA：trans_mode=1，IAP BEGIN，size=\(firmware.count)，packets=\(packetCount)")

        let begin = try await sendBoardIapAndWait(
            board: Self.disBoardId, command: Self.cmdIapBegin, index: 0,
            data: Data.le32(UInt32(firmware.count)),
            timeout: 3, stage: "DIS IAP BEGIN", minimumAckIndex: -1
        )
        try Self.requireIapSuccess(begin, stage: "DIS IAP BEGIN")

        var retry = 0
        var packetIndex = 0
        while packetIndex < packetCount {
            let offset = packetIndex * Self.disIapLength
            let length = min(Self.disIapLength, firmware.count - offset)
            var chunk = firmware.slice(offset, offset + length)
            if chunk.count < Self.disIapLength {
                chunk.append(Data(repeating: 0, count: Self.disIapLength - chunk.count))
            }
            let response = try await sendBoardIapAndWait(
                board: Self.disBoardId, command: Self.cmdIapWrite, index: packetIndex & 0xFF,
                data: chunk, timeout: 5,
                stage: "DIS IAP WRITE \(packetIndex)", minimumAckIndex: -1
            )
            let status = response.u8(6)
            if status == 5 && retry < 3 {
                retry += 1
                onStage("DIS 请求重传，第 \(packetIndex + 1) 包，重试 \(retry)/3")
                continue
            }
            if status != 0 {
                throw BLEError.message("DIS IAP WRITE 失败，status=\(status)，packet=\(packetIndex)")
            }
            retry = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            onProgress(percent, packetIndex, packetCount)
        }

        onStage(String(format: "DIS 分包完成，发送 IAP CRC 0x%08X", checksum))
        let crcReply = try await sendBoardIapAndWait(
            board: Self.disBoardId, command: Self.cmdIapCrc, index: 0,
            data: Data.le32(checksum), timeout: 5, stage: "DIS IAP CRC", minimumAckIndex: -1
        )
        try Self.requireIapSuccess(crcReply, stage: "DIS IAP CRC")

        onStage("DIS IAP CRC 成功，发送 IAP RESET")
        try await runOnQueue {
            try self.sendEncryptedNoWait(
                Self.buildBoardPlainFrame(board: Self.disBoardId, command: Self.cmdIapReset, index: 0, data: Data())
            )
        }
        try await Task.sleep(nanoseconds: Self.resetSettle)
        onProgress(100, packetCount, packetCount)
        onStage("DIS OTA 完成；若蓝牙断开，等待仪表重启")
    }

    func writeTFT(
        firmware: Data,
        onStage: @escaping (String) -> Void,
        onProgress: @escaping (Int, Int, Int) -> Void
    ) async throws {
        guard authenticated else { throw BLEError.message("车辆尚未完成 Encryption2 认证") }
        busy = true
        defer { busy = false }

        let checksum = ninebotIapChecksum(firmware)
        var beginData = Data.le32(UInt32(firmware.count))
        beginData.append(md5(firmware))
        onStage("TFT OTA：trans_mode=5，IAP BEGIN，size=\(firmware.count)")

        let begin = try await sendBoardIapAndWait(
            board: Self.tftBoardId, command: Self.cmdIapBegin, index: 0,
            data: beginData, timeout: 5, stage: "TFT IAP BEGIN", minimumAckIndex: -1
        )
        try Self.requireIapSuccess(begin, stage: "TFT IAP BEGIN")

        let payload = Self.iapPayload(begin)
        let newProtocol = payload.count >= 3
        let responsePacketCount = newProtocol ? payload.u16le(1) : 0
        var resumeIndex = 0
        if newProtocol, payload.count >= 7, payload.u8(6) & 0x80 == 0 {
            resumeIndex = Int(payload.u32le(3))
        }

        let packetCount = (firmware.count + Self.tftIapLength - 1) / Self.tftIapLength
        var packetIndex = resumeIndex > 0 ? resumeIndex + 1 : 0
        guard packetIndex >= 0, packetIndex <= packetCount else {
            throw BLEError.message("TFT 断点索引非法：\(resumeIndex)/\(packetCount)")
        }
        onStage("TFT IAP BEGIN 成功；responsePackCount=\(responsePacketCount)，resumeIndex=\(resumeIndex)，共 \(packetCount) 包")

        var retry = 0
        while packetIndex < packetCount {
            let offset = packetIndex * Self.tftIapLength
            let length = min(Self.tftIapLength, firmware.count - offset)
            let chunk = firmware.slice(offset, offset + length)
            let needResponse = !newProtocol
                || responsePacketCount == 0
                || (packetIndex + 1) % responsePacketCount == 0
                || packetIndex == packetCount - 1
            let indexField = !newProtocol
                ? packetIndex & 0xFF
                : (responsePacketCount > 0 ? packetIndex % responsePacketCount : 0)

            var ackStatus = 0
            var acknowledgedIndex = packetIndex
            if needResponse {
                let minimumAckIndex = newProtocol && responsePacketCount > 0
                    ? max(0, packetIndex - responsePacketCount + 1)
                    : packetIndex
                let response = try await sendBoardIapAndWait(
                    board: Self.tftBoardId, command: Self.cmdIapWrite, index: indexField & 0xFF,
                    data: chunk, timeout: 5,
                    stage: "TFT IAP WRITE \(packetIndex)", minimumAckIndex: minimumAckIndex
                )
                ackStatus = response.u8(6)
                let responseData = Self.iapPayload(response)
                if responseData.count >= 4 {
                    acknowledgedIndex = Int(responseData.u32le(0))
                }
            } else {
                try await runOnQueue {
                    try self.sendEncryptedNoWait(
                        Self.buildBoardPlainFrame(board: Self.tftBoardId, command: Self.cmdIapWrite,
                                                  index: indexField & 0xFF, data: chunk)
                    )
                }
                await drainWrites()
            }

            if ackStatus == 5 && retry < 3 {
                retry += 1
                packetIndex = (acknowledgedIndex >= 0 && acknowledgedIndex < packetCount)
                    ? acknowledgedIndex + 1
                    : packetIndex + 1
                onStage("TFT 请求重传；已重试 \(retry)/3，从包 \(packetIndex) 继续")
                continue
            }
            if ackStatus != 0 {
                throw BLEError.message("TFT IAP WRITE 失败，status=\(ackStatus)，packet=\(packetIndex)")
            }

            retry = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            onProgress(percent, packetIndex, packetCount)
            if packetIndex < packetCount {
                try await Task.sleep(nanoseconds: Self.tftPacketInterval)
            }
        }

        onStage(String(format: "TFT 分包完成，发送 IAP CRC 0x%08X", checksum))
        let crcReply = try await sendBoardIapAndWait(
            board: Self.tftBoardId, command: Self.cmdIapCrc, index: 0,
            data: Data.le32(checksum), timeout: 5, stage: "TFT IAP CRC", minimumAckIndex: -1
        )
        try Self.requireIapSuccess(crcReply, stage: "TFT IAP CRC")

        onStage("TFT IAP CRC 成功，发送 IAP RESET")
        try await runOnQueue {
            try self.sendEncryptedNoWait(
                Self.buildBoardPlainFrame(board: Self.tftBoardId, command: Self.cmdIapReset, index: 0, data: Data())
            )
        }
        try await Task.sleep(nanoseconds: Self.resetSettle)
        onProgress(100, packetCount, packetCount)
        onStage("TFT OTA 完成；若蓝牙断开，等待仪表重启")
    }

    // MARK: - 帧

    private func sendBoardIapAndWait(
        board: Int, command: Int, index: Int, data: Data,
        timeout: TimeInterval, stage: String, minimumAckIndex: Int
    ) async throws -> Data {
        do {
            return try await performRequest(
                initial: false,
                timeout: timeout,
                predicate: { frame in
                    frame.count >= 7
                        && frame.u8(3) == board
                        && frame.u8(4) == Self.protocolBtId
                        && (Self.cmdIapBegin...11).contains(frame.u8(5))
                        && Self.isMatchingIapAck(frame, minimumAckIndex: minimumAckIndex)
                }
            ) {
                try self.sendEncryptedRequest(
                    Self.buildBoardPlainFrame(board: board, command: command, index: index, data: data)
                )
            }
        } catch {
            throw BLEError.message("\(stage) 失败：\(error.localizedDescription)")
        }
    }

    private static func isMatchingIapAck(_ frame: Data, minimumAckIndex: Int) -> Bool {
        if minimumAckIndex < 0 || frame.u8(6) != 0 { return true }
        if frame.count < 11 { return true }
        return frame.u32le(7) >= UInt32(minimumAckIndex)
    }

    private static func requireIapSuccess(_ response: Data, stage: String) throws {
        guard response.count >= 7 else { throw BLEError.message("\(stage) 应答过短") }
        let status = response.u8(6)
        guard status == 0 else { throw BLEError.message("\(stage) 被设备拒绝，status=\(status)") }
    }

    private static func iapPayload(_ response: Data) -> Data {
        response.count <= 7 ? Data() : response.slice(7, response.count)
    }

    private static func buildBoardPlainFrame(board: Int, command: Int, index: Int, data: Data) -> Data {
        Data([0x5A, 0xA5, UInt8(data.count & 0xFF), UInt8(protocolBtId),
              UInt8(board & 0xFF), UInt8(command & 0xFF), UInt8(index & 0xFF)]) + data
    }

    private func sendInitial(_ plain: Data) throws {
        guard let encryption else { throw BLEError.message("Encryption2 尚未初始化") }
        enqueueWrite(try encryption.encryptInitial(plain))
    }

    private func sendEncryptedNoWait(_ plain: Data) throws {
        let value = try nextCounter()
        try sendEncrypted(counter: value, plain: plain)
    }

    private func sendEncryptedRequest(_ plain: Data) throws {
        let value = try nextCounter()
        try sendEncrypted(counter: value, plain: plain)
    }

    private func sendEncrypted(counter value: Int, plain: Data) throws {
        guard let encryption else { throw BLEError.message("Encryption2 会话尚未建立") }
        enqueueWrite(try encryption.encryptFrame(counter: value, plain: plain))
    }

    private func nextCounter() throws -> Int {
        guard counter <= 0xFFFF else {
            throw BLEError.message("Encryption2 counter exhausted")
        }
        let value = counter
        counter += 1
        return value
    }

    private func performRequest(
        initial: Bool,
        timeout: TimeInterval,
        predicate: @escaping (Data) -> Bool,
        interim: ((Data) -> Void)? = nil,
        teardownOnTimeout: Bool = true,
        send: @escaping () throws -> Void
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard self.pending == nil else {
                    continuation.resume(throwing: BLEError.message("上一条 BLE 请求尚未完成"))
                    return
                }
                var request = PendingRequest(
                    id: UUID(), predicate: predicate, initial: initial, interim: interim,
                    continuation: continuation, timeout: nil
                )
                let requestID = request.id
                let work = DispatchWorkItem { [weak self] in
                    guard let self, let current = self.pending, current.id == requestID else { return }
                    self.pending = nil
                    if teardownOnTimeout {
                        continuation.resume(throwing: BLEError.message("车辆响应超时；连接已停止以确保状态确定"))
                        self.fail("车辆响应超时，已断开连接")
                    } else {
                        continuation.resume(throwing: BLEError.message("车辆没有回应（应答不匹配或固件不支持）"))
                        self.emitStatus("认证超时，连接保留；可删除本机密钥后重新配对")
                    }
                }
                request.timeout = work
                self.pending = request
                self.queue.asyncAfter(deadline: .now() + timeout, execute: work)
                do {
                    try send()
                } catch {
                    self.completePending(with: .failure(error))
                }
            }
        }
    }

    private func completePending(with result: Result<Data, Error>) {
        guard let request = pending else { return }
        pending = nil
        request.timeout?.cancel()
        request.continuation.resume(with: result)
    }

    private func runOnQueue<T>(_ block: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try block()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func enqueueWrite(_ data: Data) {
        if data.count <= 24 { emitLog("TX \(Hex.spaced(data))") }
        writeQueue.append(data)
        pumpWrites()
    }

    private func pumpWrites() {
        guard let peripheral, let tx = txCharacteristic else { return }
        let type: CBCharacteristicWriteType =
            tx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        while !writeQueue.isEmpty {
            if type == .withoutResponse {
                if hasWrittenOnce && !peripheral.canSendWriteWithoutResponse { return }
            } else {
                guard !writeInFlight else { return }
            }
            let frame = writeQueue.removeFirst()
            hasWrittenOnce = true
            writeInFlight = (type == .withResponse)
            peripheral.writeValue(frame, for: tx, type: type)
        }
    }

    private func drainWrites(limit: Int = 6) async {
        while queue.sync(execute: { writeQueue.count }) > limit {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - 回调派发

    private func emitStatus(_ text: String) {
        DispatchQueue.main.async { self.onStatus?(text) }
    }

    private func emitLog(_ text: String) {
        DispatchQueue.main.async { self.onLog?(text) }
    }

    private func fail(_ message: String) {
        emitStatus(message)
        teardown(reason: message)
    }
}
import Foundation
import CoreBluetooth

extension VehicleBLEClient: CBCentralManagerDelegate, CBPeripheralDelegate {

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let target = restored.first else { return }
        emitLog("[BLE] 系统恢复会话：\(target.name ?? target.identifier.uuidString)")
        peripheral = target
        target.delegate = self
        deviceName = target.name ?? deviceName
        if target.state == .connected {
            connected = true
            target.discoverServices(nil)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        DispatchQueue.main.async { self.onBluetoothState?(central.state) }
        switch central.state {
        case .poweredOff:
            emitStatus("系统蓝牙已关闭，请在设置中开启")
        case .unauthorized:
            emitStatus("Minis/NinebotDebug 没有蓝牙权限，请到 设置 › 隐私 › 蓝牙 中允许")
        case .unsupported:
            emitStatus("此设备不支持 BLE")
        default:
            break
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertised = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (advertised?.isEmpty == false ? advertised : peripheral.name) ?? ""
        var manufacturers: [Int] = []
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           data.count >= 2 {
            manufacturers.append(Int(data[0]) | (Int(data[1]) << 8))
        }
        let hit = ScanHit(
            id: peripheral.identifier,
            peripheral: peripheral,
            name: name,
            rssi: RSSI.intValue,
            manufacturerIds: manufacturers
        )
        queue.async {
            self.scanHits[hit.id] = hit
            let snapshot = Array(self.scanHits.values).sorted { $0.rssi > $1.rssi }
            DispatchQueue.main.async { self.onScanUpdate?(snapshot) }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        // 广播里可能没有 local name；连上后系统通常能读到 GAP 名，优先用它派生密钥
        if let gapName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           VehicleModelCatalog.looksLikeSerial(gapName),
           !VehicleModelCatalog.looksLikeSerial(deviceName) {
            deviceName = gapName
            emitLog("[BLE] 采用 GAP 名派生密钥：\(gapName)")
        }
        emitStatus("蓝牙通道已连接，正在发现服务…")
        peripheral.discoverServices([Self.serviceNordic, Self.serviceNinebot])
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        fail("连接失败：\(error?.localizedDescription ?? "未知错误")")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        let wasConnected = connected || self.peripheral != nil
        self.peripheral = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        encryption = nil
        connected = false
        authenticated = false
        writeQueue.removeAll()
        if let pending {
            self.pending = nil
            pending.timeout?.cancel()
            pending.continuation.resume(throwing: BLEError.message("蓝牙连接已断开"))
        }
        hasWrittenOnce = false
        if wasConnected {
            let reason = error?.localizedDescription ?? "车辆已断开连接"
            DispatchQueue.main.async { self.onDisconnected?(reason) }
        }
    }

    // MARK: - 服务 / 特征

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            fail("发现服务失败：\(error.localizedDescription)")
            return
        }
        guard let services = peripheral.services else { return }
        let nordic = services.first { $0.uuid == Self.serviceNordic }
        let ninebot = services.first { $0.uuid == Self.serviceNinebot }
        guard let service = nordic ?? ninebot else {
            fail("未找到九号 BLE 服务（可能不是车辆主控通道）")
            return
        }
        let txUUID = service.uuid == Self.serviceNordic ? Self.txNordic : Self.txNinebot
        let rxUUID = service.uuid == Self.serviceNordic ? Self.rxNordic : Self.rxNinebot
        peripheral.discoverCharacteristics([txUUID, rxUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            fail("发现特征失败：\(error.localizedDescription)")
            return
        }
        let txUUID = service.uuid == Self.serviceNordic ? Self.txNordic : Self.txNinebot
        let rxUUID = service.uuid == Self.serviceNordic ? Self.rxNordic : Self.rxNinebot
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == txUUID { txCharacteristic = characteristic }
            if characteristic.uuid == rxUUID { rxCharacteristic = characteristic }
        }
        guard let rx = rxCharacteristic else {
            fail("车辆通知通道缺失")
            return
        }
        peripheral.setNotifyValue(true, for: rx)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            fail("无法启用车辆通知：\(error.localizedDescription)")
            return
        }
        guard characteristic.uuid == rxCharacteristic?.uuid else { return }
        connected = true
        if let peripheral = self.peripheral {
            emitLog("[BLE] 最大无应答写入 \(peripheral.maximumWriteValueLength(for: .withoutResponse)) 字节")
        }
        startHandshake()
    }

    private func startHandshake() {
        guard !deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            fail("没有拿到车辆广播名，无法派生 Encryption2 初始密钥。请在设备列表里长按手动输入 SN。")
            return
        }
        emitLog("[BLE] 用于派生密钥的广播名: \(deviceName) (\(deviceName.count) 字符)")
        do {
            encryption = try NinebotEncryption2(bluetoothName: deviceName)
        } catch {
            fail("Encryption2 初始化失败：\(error.localizedDescription)")
            return
        }
        emitStatus("蓝牙通道已连接，正在识别车辆…")
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            do {
                _ = try await self.readIdentity()
            } catch {
                self.queue.async { self.fail(error.localizedDescription) }
            }
        }
    }

    // MARK: - 数据

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            emitStatus("接收失败：\(error.localizedDescription)")
            return
        }
        guard let value = characteristic.value, !value.isEmpty else { return }
        receiveBuffer.append(value)
        let bytes = [UInt8](receiveBuffer)
        var offset = 0
        while bytes.count - offset >= 3 {
            if bytes[offset] != 0x5A || bytes[offset + 1] != 0xA5 {
                offset += 1
                continue
            }
            let wireLength = Int(bytes[offset + 2]) + 13
            if bytes.count - offset < wireLength { break }
            let wire = Data(bytes[offset..<(offset + wireLength)])
            offset += wireLength
            dispatch(wire)
        }
        receiveBuffer = offset < bytes.count ? Data(bytes[offset...]) : Data()
    }

    private func dispatch(_ wire: Data) {
        if let shared = sharedFrameHandler {
            do {
                guard let encryption else { throw BLEError.message("Encryption2 会话尚未建立") }
                let decoded = try encryption.decryptFrame(wire)
                guard decoded.valid else { throw BLEError.message("车辆响应 MAC 校验失败") }
                if decoded.counter <= highestReceived { return }
                highestReceived = decoded.counter
                counter = max(counter, decoded.counter + 1)
                shared(decoded.plain)
            } catch {
                emitLog("[SHARED] 解密失败：\(error.localizedDescription)")
            }
            return
        }
        guard let request = pending else { return }
        do {
            let plain: Data
            if request.initial {
                guard let encryption else { throw BLEError.message("Encryption2 尚未初始化") }
                plain = try encryption.decryptInitial(wire)
            } else {
                guard let encryption else { throw BLEError.message("Encryption2 会话尚未建立") }
                let decoded = try encryption.decryptFrame(wire)
                guard decoded.valid else { throw BLEError.message("车辆响应 MAC 校验失败") }
                if decoded.counter <= highestReceived { return }
                highestReceived = decoded.counter
                counter = max(counter, decoded.counter + 1)
                plain = decoded.plain
            }
            if plain.count <= 40 { emitLog("RX \(Hex.spaced(plain))") }
            guard plain.count >= 7, plain.count == plain.u8(2) + 7 else {
                throw BLEError.message("车辆响应长度字段不一致")
            }
            if request.predicate(plain) {
                pending = nil
                request.timeout?.cancel()
                request.continuation.resume(returning: plain)
            } else if let interim = request.interim {
                interim(plain)
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        writeInFlight = false
        if !writeWaiters.isEmpty {
            let waiter = writeWaiters.removeFirst()
            if let error {
                waiter.continuation.resume(throwing: error)
            } else {
                waiter.continuation.resume()
            }
        }
        if let error {
            emitStatus("写入失败：\(error.localizedDescription)")
        }
        pumpWrites()
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pumpWrites()
    }
}
