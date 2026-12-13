import Foundation
import CoreBluetooth
import Security

enum BfgOperation: String {
    case readOnly = "READ_ONLY"
    case compareRead = "COMPARE_READ"
    case writeProfile = "WRITE_PROFILE"
    case writeDisVoltage = "WRITE_DIS_VOLTAGE"
    case pairAndRead = "PAIR_AND_READ"
    case registerScan = "REGISTER_SCAN"
}

/// Everything one calibration session learned. Mirrors the Android Result 1:1.
struct BfgResult {
    var operation: BfgOperation
    var pairingConfirmed = false
    var requestedProfile = -1
    var requestedDashboardVoltage = -1
    var beforeProfile = -1
    var beforeSoc = -1
    var beforeCapacityRaw = -1
    var scannedCapacity0ERaw = -1
    var scannedCapacity0FRaw = -1
    var scannedDynamicCapacityRaw = -1
    var scannedCoreCapacityRaw = -1
    var scannedMirrorCapacityRaw = -1
    var scannedSelectedCapacityRaw = -1
    var scannedSelectedCapacityRegister = -1
    var capacityScanReason = ""
    var resolvedBeforeSoc = -1
    var resolvedBeforeCapacityRaw = -1
    var disDashboardVersionRaw = -1
    var colorDisplayVersionRaw = -1
    var centreControllerVersionRaw = -1
    var disEnergyWhRaw = -1
    var disRemainingCapacityRaw = -1
    var disBatteryRaw = -1
    var disVrlaVoltageRaw = -1
    var disBfgVersionRaw = -1
    var disConfigRaw = -1
    var registerScanModule = -1
    var registerScanReplies = 0
    var registerScanTimeouts = 0
    var disConfigTargetRaw = -1
    var disConfigAfterRaw = -1
    var disConfigReadbackVerified = false
    var afterProfile = -1
    var afterCapacityRaw = -1
    var resolvedAfterCapacityRaw = -1
    var communicationMode: CommunicationModeResolver.Mode = .unsupported
    var communicationModeReason = ""
    var writeSupported = false
    var writeCommandSent = false
    var writeAckSeen = false
    var profileReadbackVerified = false
    var capacityReadbackVerified = false
    var verificationRetried = false
    /// A required read fell back to a timeout path: data is incomplete, so no write.
    var degradedReadback = false
    var writeAckFrame = ""
    var rawBeforeProfileFrame = ""
    var rawBeforeSocFrame = ""
    var rawBeforeCapacityFrame = ""
    var rawScannedCapacity0EFrame = ""
    var rawScannedCapacity0FFrame = ""
    var rawScannedDynamicCapacityFrame = ""
    var rawScannedCoreCapacityFrame = ""
    var rawScannedMirrorCapacityFrame = ""
    var rawDisDashboardVersionFrame = ""
    var rawColorDisplayVersionFrame = ""
    var rawCentreControllerVersionFrame = ""
    var rawDisEnergyWhFrame = ""
    var rawDisRemainingCapacityFrame = ""
    var rawDisBatteryFrame = ""
    var rawDisVrlaVoltageFrame = ""
    var rawDisBfgVersionFrame = ""
    var rawDisConfigFrame = ""
    var rawDisConfigAfterFrame = ""
    var rawAfterProfileFrame = ""
    var rawAfterCapacityFrame = ""
    var registerScanLog: [String] = []

    func displaySoc() -> Int { resolvedBeforeSoc >= 0 ? resolvedBeforeSoc : beforeSoc }

    func displayBeforeCapacity() -> Int {
        if resolvedBeforeCapacityRaw >= 0 { return resolvedBeforeCapacityRaw }
        if communicationMode == .unsupported { return -1 }
        return beforeCapacityRaw
    }

    func displayAfterCapacity() -> Int {
        if resolvedAfterCapacityRaw >= 0 { return resolvedAfterCapacityRaw }
        if afterCapacityRaw >= 0 { return afterCapacityRaw }
        return BfgProfileCatalog.expectedCore(requestedProfile)
    }

    var communicationModeLabel: String { CommunicationModeResolver.label(communicationMode) }

    var dashboardVoltageReading: DashboardVoltageResolver.Reading {
        DashboardVoltageResolver.resolve(energyWh: disEnergyWhRaw, remainingCapacityMah: disRemainingCapacityRaw)
    }

    func dashboardNominalVoltage() -> Int {
        let configured = DisVoltageConfig.nominalVoltage(disConfigRaw)
        return configured > 0 ? configured : dashboardVoltageReading.nominalVoltage
    }

    func meterNominalVoltage() -> Int { BfgProfileCatalog.nominalVoltage(beforeProfile) }

    func voltageMismatch() -> Bool {
        let dashboard = dashboardNominalVoltage()
        let meter = meterNominalVoltage()
        return dashboard > 0 && meter > 0 && dashboard != meter
    }
}

protocol BfgSessionDelegate: AnyObject {
    func sessionStatus(_ text: String)
    func sessionLog(_ text: String)
    func sessionFinished(_ result: BfgResult, message: String)
    func sessionFailed(_ message: String)
}

/// Ninebot BFG profile tester over CoreBluetooth.
///
/// Supported operations: read Profile/SOC/capacity_core, write BFG register 0x00
/// (Profile byte), or experimentally write DIS 0x92. Every write is verified by
/// reading the same register back. No OTA, RAM/NVM or vehicle-control commands.
final class BfgBleClient: NSObject {
    // MARK: - BLE identifiers

    private static let serviceUUID = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let txUUID = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let rxUUID = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    private static let maxProfileVerifyAttempts = 4
    private static let maxCapacityVerifyAttempts = 3
    private static let maxDisVerifyAttempts = 4

    // Phone/client=0x3E. BLE board=0x04. BFG=0x10.
    private static let preComm = try! BFGHex.decode("5AA5003E045B00")
    private static let readProfile = try! BFGHex.decode("5AA5013E10010001")
    private static let readSoc = try! BFGHex.decode("5AA5013E10010201")
    private static let readCapacity = try! BFGHex.decode("5AA5013E10011C02")

    private static let readDisBattery = try! BFGHex.decode("5AA5013E0101B502")
    private static let readDisVrlaVoltage = try! BFGHex.decode("5AA5013E0101B102")
    private static let readDisBfgVersion = try! BFGHex.decode("5AA5013E01013D02")
    private static let readDisDashboardVersion = try! BFGHex.decode("5AA5013E01011A02")
    private static let readColorDisplayVersion = try! BFGHex.decode("5AA5013E0101D102")
    private static let readCentreControllerVersion = try! BFGHex.decode("5AA5013E09010202")
    private static let readDisEnergyWh = try! BFGHex.decode("5AA5013E01011E02")
    private static let readDisRemainingCapacity = try! BFGHex.decode("5AA5013E01014402")
    private static let readDisConfig = try! BFGHex.decode("5AA5013E01019202")

    private enum State: Int {
        case idle, scanning, connecting, discovering, subscribing
        case waitPreComm, waitPairAuthRetries, waitPairConfirm, waitAuth
        case waitBeforeProfile, waitBeforeSoc, waitBeforeCapacity
        case waitDisDashboardVersion, waitDisEnergyWh, waitDisRemainingCapacity
        case waitDisBattery, waitDisVrlaVoltage, waitDisBfgVersion
        case waitColorDisplayVersion, waitCentreControllerVersion
        case waitDisConfig, waitDisWriteAck, waitDisAfter
        case waitCapacityCompatScan, waitRegisterScan
        case waitWriteAck, waitAfterProfile, waitAfterCapacity
        case done
    }

    // MARK: - Inputs

    private let serial: String
    private let operation: BfgOperation
    private let targetProfile: Int
    private let expectedDisConfigRaw: Int
    private let allowUnverifiedDis: Bool
    private var password16: Data?
    weak var delegate: BfgSessionDelegate?

    /// Called once the vehicle confirms a fresh pairing. The credential stays in memory only.
    var onPairingEstablished: ((_ serial: String, _ password32: Data) -> Void)?

    // MARK: - Runtime

    private let queue = DispatchQueue(label: "com.bfgtools.bfg.ble")
    /// 非空表示复用仪表端已建立的会话，不再自己扫描/连接/握手
    private var bridge: VehicleBLEClient?
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var crypto: Encryption2?
    private var state: State = .idle
    private var nextCounter = 2
    private var finished = false
    private var verifyScheduled = false
    private var profileRetryPending = false
    private var profileVerifyAttempts = 0
    private var capacityVerifyAttempts = 0
    private var disVerifyAttempts = 0
    private var capacityScanValues = Array(repeating: Array(repeating: -1, count: CapacityCompatibilityResolver.repeats),
                                          count: CapacityCompatibilityResolver.registers.count)
    private var capacityScanLastFrames = Array(repeating: "", count: CapacityCompatibilityResolver.registers.count)
    private var capacityScanRegisterIndex = 0
    private var capacityScanRepeatIndex = 0
    private var registerScanIndex = 0
    private var registerScanModule = 0
    private var timeoutToken = 0
    private var pairingPassword32: Data?
    private var pairingChallenge16: Data?
    private var pairingSerial14: Data?
    private var scannedName: String = ""
    private var lastNotifyHex = ""
    private var lastNotifyAt: TimeInterval = 0
    private var result: BfgResult

    init(serial: String,
         operation: BfgOperation,
         targetProfile: Int = 0,
         expectedDisConfigRaw: Int = -1,
         allowUnverifiedDis: Bool = false,
         password16: Data?,
         bridge: VehicleBLEClient? = nil,
         delegate: BfgSessionDelegate) {
        self.bridge = bridge
        self.serial = serial.trimmingCharacters(in: .whitespaces).uppercased()
        self.operation = operation
        self.targetProfile = targetProfile & 0xFF
        self.expectedDisConfigRaw = expectedDisConfigRaw
        self.allowUnverifiedDis = allowUnverifiedDis
        self.password16 = password16
        self.delegate = delegate
        var seed = BfgResult(operation: operation)
        seed.requestedProfile = operation == .writeProfile ? self.targetProfile : -1
        seed.requestedDashboardVoltage = operation == .writeDisVoltage ? targetProfile : -1
        result = seed
        super.init()
    }

    // MARK: - Lifecycle

    func start() {
        if let bridge {
            queue.async { [weak self] in
                guard let self else { return }
                guard !WriteAccessPolicy.isReadOnlySerial(self.serial)
                        || (self.operation != .writeProfile && self.operation != .writeDisVoltage) else {
                    self.fail("该序列号以 N 开头，仅允许读取，不发送任何写入指令。")
                    return
                }
                guard bridge.isSessionReady else {
                    self.fail("仪表端会话尚未建立，请先在「仪表调试」里完成认证。")
                    return
                }
                self.status("复用已认证的蓝牙会话…")
                bridge.attachSharedSession { [weak self] plain in
                    guard let self else { return }
                    self.queue.async { self.handleBridgeFrame(plain) }
                }
                do {
                    if self.operation == .registerScan {
                        self.registerScanModule = self.targetProfile
                        guard RegisterReadPlan.supports(self.registerScanModule) else {
                            self.fail("只读扫描只支持仪表盘和计量模块")
                            return
                        }
                        self.result.registerScanModule = self.registerScanModule
                        self.registerScanIndex = 0
                        self.state = .waitBeforeProfile
                        try self.requestRegisterScan()
                    } else {
                        self.state = .waitBeforeProfile
                        try self.sendSn(Self.readProfile)
                        self.scheduleTimeout(.waitBeforeProfile, 4000, "读取Profile无回复")
                    }
                } catch {
                    self.fail("共享会话发送失败：\(self.message(of: error))")
                }
            }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            guard !WriteAccessPolicy.isReadOnlySerial(self.serial) || (self.operation != .writeProfile && self.operation != .writeDisVoltage) else {
                self.fail("该序列号以 N 开头，仅允许读取，不发送任何写入指令。")
                return
            }
            self.central = CBCentralManager(delegate: self, queue: self.queue)
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self, !self.finished else { return }
            self.finished = true
            self.state = .done
            self.timeoutToken += 1
            self.stopScan()
            bridge?.detachSharedSession()
            self.cleanup()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.delegate?.sessionFailed("操作已取消")
            }
        }
    }

    // MARK: - Helpers

    private func status(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.delegate?.sessionStatus(text) }
    }

    private func log(_ text: String) {
        DispatchQueue.main.async { [weak self] in self?.delegate?.sessionLog(text) }
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        finished = true
        state = .done
        timeoutToken += 1
        wipeSecrets()
        stopScan()
        cleanup()
        DispatchQueue.main.async { [weak self] in self?.delegate?.sessionFailed(message) }
    }

    private func finish(_ message: String) {
        guard !finished else { return }
        state = .done
        finished = true
        timeoutToken += 1
        status(message)
        let snapshot = result
        stopScan()
        cleanup()
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.sessionFinished(snapshot, message: message)
        }
    }

    private func cleanup() {
        bridge?.detachSharedSession()
        if let peripheral {
            peripheral.delegate = nil
            central?.cancelPeripheralConnection(peripheral)
        }
        peripheral = nil
        tx = nil
        wipeSecrets()
    }

    private func wipeSecrets() {
        if password16 != nil { password16 = nil }
        if pairingPassword32 != nil { pairingPassword32 = nil }
    }

    private func stopScan() {
        if central?.state == .poweredOn { central?.stopScan() }
    }

    private func isFrame(_ data: Data, src: Int, dst: Int, cmd: Int) -> Bool {
        data.count >= 7
            && BFGHex.u8(data, 0) == 0x5A && BFGHex.u8(data, 1) == 0xA5
            && BFGHex.u8(data, 3) == src && BFGHex.u8(data, 4) == dst && BFGHex.u8(data, 5) == cmd
    }

    private func isReadAck(from data: Data, src: Int, index: Int, length: Int) -> Bool {
        isFrame(data, src: src, dst: 0x3E, cmd: 0x04)
            && data.count >= 7 + length
            && BFGHex.u8(data, 6) == index
    }

    private func requireReadAck(_ data: Data, index: Int, length: Int) throws {
        try requireReadAck(from: data, src: 0x10, index: index, length: length)
    }

    private func requireReadAck(from data: Data, src: Int, index: Int, length: Int) throws {
        guard isFrame(data, src: src, dst: 0x3E, cmd: 0x04) else {
            throw BfgError.protocolViolation(String(format: "不是0x%02X READ_ACK: %@", src, BFGHex.encode(data)))
        }
        guard data.count >= 7 + length else { throw BfgError.protocolViolation("READ_ACK长度不足") }
        guard BFGHex.u8(data, 6) == index else {
            throw BfgError.protocolViolation(String(format: "READ_ACK寄存器不匹配，期望0x%02X 实际0x%02X",
                                                   index, BFGHex.u8(data, 6)))
        }
    }

    private func scheduleTimeout(_ expected: State, _ milliseconds: Int, _ message: String?) {
        timeoutToken += 1
        let token = timeoutToken
        queue.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [weak self] in
            guard let self, !self.finished, self.state == expected, token == self.timeoutToken else { return }
            self.handleTimeout(expected, message)
        }
    }

    private func sendSn(_ plain: Data) throws {
        if let bridge {
            try bridge.sendSharedPlain(plain)
            log("TX(shared) plain=" + BFGHex.encode(plain))
            return
        }
        let counter = nextCounter
        nextCounter += 1
        guard let crypto else { throw BfgError.protocolViolation("加密会话未建立") }
        let encrypted = try crypto.encryptSn(plain, counter: counter)
        if isFrame(plain, src: 0x3E, dst: 0x04, cmd: 0x5D) {
            log("TX ctr=\(counter) AUTH 身份数据已隐藏")
        } else {
            log("TX ctr=\(counter) plain=" + BFGHex.encode(plain))
        }
        try sendRaw(encrypted)
    }

    private func sendRaw(_ data: Data) throws {
        guard let peripheral, let tx else { throw BfgError.transport("GATT TX未就绪") }
        let type: CBCharacteristicWriteType
        if tx.properties.contains(.writeWithoutResponse)
            && data.count <= peripheral.maximumWriteValueLength(for: .withoutResponse) {
            type = .withoutResponse
        } else {
            type = .withResponse
        }
        peripheral.writeValue(data, for: tx, type: type)
    }

    private func buildAuth(_ serial14: Data) throws -> Data {
        guard serial14.count == 14 else { throw BfgError.protocolViolation("SN must be 14 bytes") }
        var out = try BFGHex.decode("5AA50E3E045D00")
        out.append(serial14)
        return out
    }

    private func buildWriteProfile(_ profile: Int) -> Data {
        // Ninebot packet: 5A A5 LEN SRC DST CMD INDEX DATA
        // LEN is data segment length only. CMD 0x02 = write with reply.
        Data([0x5A, 0xA5, 0x01, 0x3E, 0x10, 0x02, 0x00, UInt8(profile & 0xFF)])
    }

    private func buildReadBfgWord(_ register: Int) -> Data {
        Data([0x5A, 0xA5, 0x01, 0x3E, 0x10, 0x01, UInt8(register & 0xFF), 0x02])
    }

    private func formatVersionRaw(_ raw: Int) -> String {
        guard raw >= 0 else { return "unknown" }
        let major = (raw >> 8) & 0x0F
        let minor = (raw >> 4) & 0x0F
        let patch = raw & 0x0F
        return "\(major).\(minor).\(patch)"
    }
}

// MARK: - CoreBluetooth

extension BfgBleClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            beginScan()
        case .poweredOff:
            fail("系统蓝牙未开启")
        case .unauthorized:
            fail("蓝牙权限被拒绝，请在系统设置中允许本应用使用蓝牙")
        case .unsupported:
            fail("此设备不支持蓝牙低功耗")
        default:
            fail("蓝牙状态异常，请稍后重试")
        }
    }

    private func beginScan() {
        state = .scanning
        status("正在扫描目标车辆；无需先连接官方APP…")
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        scheduleTimeout(.scanning, 10000, "未扫描到目标车辆；请唤醒车辆并靠近手机后重试")
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard !finished, state == .scanning else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let candidate = (advertised?.isEmpty == false ? advertised : peripheral.name) ?? ""
        guard matches(advertisedName: candidate, advertisement: advertisementData, peripheral: peripheral) else {
            return
        }
        scannedName = candidate.trimmingCharacters(in: .whitespaces)
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        crypto = Encryption2(bluetoothName: scannedName.isEmpty ? serial : scannedName)
        state = .connecting
        status("已扫描到目标车辆；正在以 LE 模式连接…")
        central.connect(peripheral, options: nil)
        scheduleTimeout(.connecting, 12000, "连接超时")
    }

    private func matches(advertisedName: String,
                         advertisement: [String: Any],
                         peripheral: CBPeripheral) -> Bool {
        let wanted = serial.uppercased()
        if advertisedName.uppercased() == wanted { return true }
        if let name = peripheral.name, name.uppercased() == wanted { return true }
        // Some firmware keeps the Serial Number in the manufacturer payload only.
        if let manufacturer = advertisement[CBAdvertisementDataManufacturerDataKey] as? Data,
           let serialBytes = wanted.data(using: .ascii),
           manufacturer.range(of: serialBytes) != nil {
            return true
        }
        return false
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard !finished else { return }
        state = .discovering
        status("发现GATT服务…")
        peripheral.discoverServices([Self.serviceUUID])
        scheduleTimeout(.discovering, 6000, "发现服务超时")
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        fail("连接失败" + (error.map { "：\($0.localizedDescription)" } ?? ""))
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard !finished else { return }
        let reason = error.map { "断开原因：\($0.localizedDescription)" } ?? "车辆连接已断开"
        if handlePostWriteConnectionLoss(reason) { return }
        if state == .connecting {
            fail("连接失败：\(reason)")
        } else {
            fail(reason)
        }
    }
}

extension BfgBleClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard !finished else { return }
        if let error {
            fail("发现服务失败：\(error.localizedDescription)")
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            fail("没有找到九号 Legacy UART Service")
            return
        }
        peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard !finished else { return }
        if let error {
            fail("初始化GATT失败：\(error.localizedDescription)")
            return
        }
        let characteristics = service.characteristics ?? []
        let txCharacteristic = characteristics.first { $0.uuid == Self.txUUID }
        let rxCharacteristic = characteristics.first { $0.uuid == Self.rxUUID }
        guard let txCharacteristic, let rxCharacteristic else {
            fail("缺少 0002/0003 特征")
            return
        }
        tx = txCharacteristic
        state = .subscribing
        status("找到九号BLE通道；开启通知…")
        peripheral.setNotifyValue(true, for: rxCharacteristic)
        scheduleTimeout(.subscribing, 5000, "开启通知超时")
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard !finished, state == .subscribing else { return }
        if let error {
            fail("开启Notify失败：\(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else {
            fail("Notify 未开启")
            return
        }
        do {
            guard let crypto else { throw BfgError.protocolViolation("加密会话未初始化") }
            let encrypted = try crypto.encryptPreComm(Self.preComm)
            guard encrypted.count == 13 else { throw BfgError.protocolViolation("PRE_COMM加密长度异常") }
            state = .waitPreComm
            status("Notify已开启；发送 PRE_COMM…")
            try sendRaw(encrypted)
            scheduleTimeout(.waitPreComm, 5000, "PRE_COMM无回复")
        } catch {
            fail("PRE_COMM失败：\(message(of: error))")
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard !finished else { return }
        if let error {
            log("通知读取失败：\(error.localizedDescription)")
            return
        }
        handleNotify(characteristic.value ?? Data())
    }

}

// MARK: - Protocol state machine

extension BfgBleClient {
    private func handleNotify(_ encrypted: Data) {
        guard !finished, !encrypted.isEmpty else { return }
        let hex = BFGHex.encode(encrypted)
        let now = Date().timeIntervalSince1970
        if hex == lastNotifyHex && now - lastNotifyAt < 0.15 { return }
        lastNotifyHex = hex
        lastNotifyAt = now

        do {
            if state == .waitPreComm {
                guard let crypto else { throw BfgError.protocolViolation("加密会话未初始化") }
                let plain = try crypto.decryptPreComm(encrypted)
                log("PRE_COMM 回复已收到；车辆身份数据已隐藏")
                guard isFrame(plain, src: 0x04, dst: 0x3E, cmd: 0x5B) else {
                    throw BfgError.protocolViolation("PRE_COMM回复格式不符")
                }
                guard plain.count >= 37 else { throw BfgError.protocolViolation("PRE_COMM回复过短") }
                let index = BFGHex.u8(plain, 6)
                let authParam = BFGHex.slice(plain, 7, 23)
                let serialBytes = BFGHex.slice(plain, 23, 37)
                let serialText = String(data: serialBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
                guard !serialText.isEmpty else { throw BfgError.protocolViolation("PRE_COMM未返回车辆SN") }

                if operation == .pairAndRead {
                    guard serial.isEmpty || serial.caseInsensitiveCompare(serialText) == .orderedSame else {
                        throw BfgError.protocolViolation("车辆序列号与所选设备不一致，已停止配对")
                    }
                    pairingChallenge16 = authParam
                    pairingSerial14 = serialBytes
                    var random = Data(count: 32)
                    _ = random.withUnsafeMutableBytes { buffer in
                        SecRandomCopyBytes(kSecRandomDefault, 32, buffer.baseAddress!)
                    }
                    pairingPassword32 = random
                    try crypto.establishSession(password16: random.prefix(16), authParam16: authParam)
                    state = .waitPairAuthRetries
                    nextCounter = 2
                    status("车辆已识别；正在请求配对…")
                    sendPairAuthRetry(0)
                    return
                }

                guard index != 0 else {
                    throw BfgError.protocolViolation("车辆没有已保存BLE密码；请先完成车辆配对")
                }
                guard let password16 else {
                    throw BfgError.protocolViolation("缺少配对凭据，请重新配对")
                }
                // Defensive: a 32-byte pairing password must be cut to the 16-byte
                // session key, otherwise establishSession rejects it.
                let sessionKey = Data(password16.prefix(16))
                log("配对凭据长度=\(password16.count) 会话密钥长度=\(sessionKey.count)")
                try crypto.establishSession(password16: sessionKey, authParam16: authParam)
                self.password16 = nil
                let authPlain = try buildAuth(serialBytes)
                state = .waitAuth
                nextCounter = 2
                status("PRE_COMM成功；AUTH…")
                try sendSn(authPlain)
                scheduleTimeout(.waitAuth, 5000, "AUTH无回复")
                return
            }

            if state == .waitPairAuthRetries { return }

            guard let crypto else { throw BfgError.protocolViolation("加密会话未初始化") }
            let decoded = try crypto.decryptSn(encrypted)
            log("RX state=\(state) ctr=\(decoded.counter) mac=\(decoded.macOk ? "OK" : "FAIL") plain=" + BFGHex.encode(decoded.plain))
            guard decoded.macOk else { throw BfgError.protocolViolation("Encryption2 MAC校验失败") }
            nextCounter = max(nextCounter, decoded.counter + 1)
            try handleDecoded(decoded.plain)
        } catch {
            fail("协议处理失败：\(message(of: error))")
        }
    }

    private func handleBridgeFrame(_ plain: Data) {
        guard !finished else { return }
        do {
            if plain.count >= 7 { log("RX(shared) plain=" + BFGHex.encode(plain)) }
            try handleDecoded(plain)
        } catch {
            fail("协议处理失败：\(message(of: error))")
        }
    }

    private func handleDecoded(_ plain: Data) throws {
        switch state {
        case .waitPairConfirm:
            guard isFrame(plain, src: 0x04, dst: 0x3E, cmd: 0x5C), plain.count == 7 else {
                throw BfgError.protocolViolation("车辆返回了无法识别的配对状态")
            }
            let code = BFGHex.u8(plain, 6)
            if code == 0 {
                status("请在车辆上按键确认配对（60 秒内）")
                break
            }
            guard code == 1 else { throw BfgError.protocolViolation("车辆拒绝了配对请求") }
            guard let password32 = pairingPassword32, let serial14 = pairingSerial14, let challenge = pairingChallenge16 else {
                throw BfgError.protocolViolation("配对状态异常")
            }
            let serialText = String(data: serial14, encoding: .ascii) ?? serial
            let handler = onPairingEstablished
            DispatchQueue.main.async { handler?(serialText, password32) }
            result.pairingConfirmed = true
            try crypto?.establishSession(password16: password32.prefix(16), authParam16: challenge)
            pairingPassword32 = nil
            state = .waitAuth
            status("车端已确认；正在验证新配对凭据…")
            try sendSn(try buildAuth(serial14))
            scheduleTimeout(.waitAuth, 6000, "车端已确认，但新凭据认证无回复；请重新连接验证")

        case .waitAuth:
            guard isFrame(plain, src: 0x04, dst: 0x3E, cmd: 0x5D), plain.count >= 7, BFGHex.u8(plain, 6) == 1 else {
                throw BfgError.protocolViolation("AUTH被车辆拒绝")
            }
            if operation == .registerScan {
                registerScanModule = targetProfile
                guard RegisterReadPlan.supports(registerScanModule) else {
                    throw BfgError.protocolViolation("只读扫描只支持仪表盘和计量模块")
                }
                result.registerScanModule = registerScanModule
                registerScanIndex = 0
                try requestRegisterScan()
                break
            }
            state = .waitBeforeProfile
            status("认证成功；读取写入前 Profile…")
            try sendSn(Self.readProfile)
            scheduleTimeout(.waitBeforeProfile, 4000, "读取Profile无回复")

        case .waitBeforeProfile:
            try requireReadAck(plain, index: 0x00, length: 1)
            result.beforeProfile = BFGHex.u8(plain, 7)
            result.rawBeforeProfileFrame = BFGHex.encode(plain)
            state = .waitBeforeSoc
            status("读取写入前 SOC…")
            try sendSn(Self.readSoc)
            scheduleTimeout(.waitBeforeSoc, 4000, "读取SOC无回复")

        case .waitRegisterScan:
            let readLength = try RegisterReadPlan.length(module: registerScanModule, index: registerScanIndex)
            guard isReadAck(from: plain, src: registerScanModule, index: registerScanIndex, length: readLength) else {
                log("寄存器扫描忽略非当前响应：" + BFGHex.encode(plain))
                break
            }
            result.registerScanReplies += 1
            let payload = BFGHex.encode(BFGHex.slice(plain, 7, 7 + readLength))
            let line = String(format: "REGISTER_READ module=0x%02X index=0x%02X length=%d data=%@",
                              registerScanModule, registerScanIndex, readLength, payload)
            log(line)
            result.registerScanLog.append("module=0x" + String(format: "%02X", registerScanModule)
                + " index=0x" + String(format: "%02X", registerScanIndex)
                + " data=" + payload)
            advanceRegisterScan()

        case .waitBeforeSoc:
            try requireReadAck(plain, index: 0x02, length: 1)
            result.beforeSoc = BFGHex.u8(plain, 7)
            result.rawBeforeSocFrame = BFGHex.encode(plain)
            state = .waitBeforeCapacity
            status("读取写入前 capacity_core…")
            try sendSn(Self.readCapacity)
            scheduleTimeout(.waitBeforeCapacity, 4000, "读取容量参数无回复")

        case .waitBeforeCapacity:
            try requireReadAck(plain, index: 0x1C, length: 2)
            result.beforeCapacityRaw = BFGHex.le16(plain, 7)
            result.rawBeforeCapacityFrame = BFGHex.encode(plain)
            log("CAPACITY_BEFORE reg=0x1C le16=\(result.beforeCapacityRaw) frameLen=\(plain.count)")
            try beginCommunicationIdentification()

        case .waitDisDashboardVersion:
            guard isReadAck(from: plain, src: 0x01, index: 0x1A, length: 2) else {
                log("仪表版本阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disDashboardVersionRaw = BFGHex.le16(plain, 7)
            result.rawDisDashboardVersionFrame = BFGHex.encode(plain)
            state = .waitDisEnergyWh
            status("仪表版本读取完成；识别仪表标称电压…")
            try sendSn(Self.readDisEnergyWh)
            scheduleTimeout(.waitDisEnergyWh, 4000, "读取仪表能量参数无回复")

        case .waitDisEnergyWh:
            guard isReadAck(from: plain, src: 0x01, index: 0x1E, length: 2) else {
                log("仪表能量参数阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disEnergyWhRaw = BFGHex.le16(plain, 7)
            result.rawDisEnergyWhFrame = BFGHex.encode(plain)
            state = .waitDisRemainingCapacity
            status("仪表能量参数读取完成；读取剩余容量…")
            try sendSn(Self.readDisRemainingCapacity)
            scheduleTimeout(.waitDisRemainingCapacity, 4000, "读取仪表剩余容量无回复")

        case .waitDisRemainingCapacity:
            guard isReadAck(from: plain, src: 0x01, index: 0x44, length: 2) else {
                log("仪表剩余容量阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disRemainingCapacityRaw = BFGHex.le16(plain, 7)
            result.rawDisRemainingCapacityFrame = BFGHex.encode(plain)
            state = .waitDisBattery
            status("仪表参数读取完成；读取车辆电量…")
            try sendSn(Self.readDisBattery)
            scheduleTimeout(.waitDisBattery, 4000, "读取DIS rBattery(0xB5)无回复")

        case .waitDisBattery:
            guard isReadAck(from: plain, src: 0x01, index: 0xB5, length: 2) else {
                log("DIS电量阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disBatteryRaw = BFGHex.le16(plain, 7)
            result.rawDisBatteryFrame = BFGHex.encode(plain)
            state = .waitDisVrlaVoltage
            status("DIS SOC完成；读取DIS铅酸电压…")
            try sendSn(Self.readDisVrlaVoltage)
            scheduleTimeout(.waitDisVrlaVoltage, 4000, "读取DIS rVrlaVoltage(0xB1)无回复")

        case .waitDisVrlaVoltage:
            guard isReadAck(from: plain, src: 0x01, index: 0xB1, length: 2) else {
                log("DIS电压阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disVrlaVoltageRaw = BFGHex.le16(plain, 7)
            result.rawDisVrlaVoltageFrame = BFGHex.encode(plain)
            state = .waitDisBfgVersion
            status("车辆电压读取完成；读取计量模块版本…")
            try sendSn(Self.readDisBfgVersion)
            scheduleTimeout(.waitDisBfgVersion, 4000, "读取DIS rBFGV(0x3D)无回复")

        case .waitDisBfgVersion:
            guard isReadAck(from: plain, src: 0x01, index: 0x3D, length: 2) else {
                log("计量模块版本阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disBfgVersionRaw = BFGHex.le16(plain, 7)
            result.rawDisBfgVersionFrame = BFGHex.encode(plain)
            try readColorDisplayVersion()

        case .waitColorDisplayVersion:
            guard isReadAck(from: plain, src: 0x01, index: 0xD1, length: 2) else {
                log("彩屏仪表版本阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.colorDisplayVersionRaw = BFGHex.le16(plain, 7)
            result.rawColorDisplayVersionFrame = BFGHex.encode(plain)
            try readCentreControllerVersion()

        case .waitCentreControllerVersion:
            guard isReadAck(from: plain, src: 0x09, index: 0x02, length: 2) else {
                log("中控版本阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.centreControllerVersionRaw = BFGHex.le16(plain, 7)
            result.rawCentreControllerVersionFrame = BFGHex.encode(plain)
            try readDisConfig()

        case .waitDisConfig:
            guard isReadAck(from: plain, src: 0x01, index: 0x92, length: 2) else {
                log("仪表配置读取阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disConfigRaw = BFGHex.le16(plain, 7)
            result.rawDisConfigFrame = BFGHex.encode(plain)
            log(String(format: "DIS_CONFIG_BEFORE raw=0x%04X voltage=%d",
                       result.disConfigRaw, DisVoltageConfig.nominalVoltage(result.disConfigRaw)))
            try afterDisConfigRead()

        case .waitDisWriteAck:
            if isFrame(plain, src: 0x01, dst: 0x3E, cmd: 0x05) {
                result.writeAckSeen = true
                result.writeAckFrame = BFGHex.encode(plain)
                log("DIS_CONFIG_WRITE_ACK=" + result.writeAckFrame)
                queue.asyncAfter(deadline: .now() + .milliseconds(700)) { [weak self] in
                    self?.verifyAfterDisWriteSafely()
                }
            } else {
                log("仪表写入确认阶段忽略其他通知：" + BFGHex.encode(plain))
            }

        case .waitDisAfter:
            guard isReadAck(from: plain, src: 0x01, index: 0x92, length: 2) else {
                log("仪表配置回读阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.disConfigAfterRaw = BFGHex.le16(plain, 7)
            result.rawDisConfigAfterFrame = BFGHex.encode(plain)
            if result.disConfigAfterRaw == result.disConfigTargetRaw {
                result.disConfigReadbackVerified = true
                finish("仪表电压配置已回读为目标值；断电保持仍需实车验证。")
            } else if disVerifyAttempts < Self.maxDisVerifyAttempts {
                result.verificationRetried = true
                queue.asyncAfter(deadline: .now() + .milliseconds(1000)) { [weak self] in
                    self?.retryDisVerificationSafely()
                }
            } else {
                fail("仪表配置连续回读仍与目标不一致，请重新连接读取当前配置。")
            }

        case .waitCapacityCompatScan:
            let expectedRegister = CapacityCompatibilityResolver.registers[capacityScanRegisterIndex]
            guard isReadAck(from: plain, src: 0x10, index: expectedRegister, length: 2) else {
                log(String(format: "兼容容量扫描0x%02X阶段忽略其他通知：%@", expectedRegister, BFGHex.encode(plain)))
                break
            }
            let scannedValue = BFGHex.le16(plain, 7)
            capacityScanValues[capacityScanRegisterIndex][capacityScanRepeatIndex] = scannedValue
            capacityScanLastFrames[capacityScanRegisterIndex] = BFGHex.encode(plain)
            log(String(format: "CAPACITY_COMPAT_RX reg=0x%02X pass=%d value=%d",
                       expectedRegister, capacityScanRepeatIndex + 1, scannedValue))
            try advanceCapacityCompatibilityScan()

        case .waitWriteAck:
            if isFrame(plain, src: 0x10, dst: 0x3E, cmd: 0x05) {
                result.writeAckSeen = true
                result.writeAckFrame = BFGHex.encode(plain)
                log("WRITE_ACK=" + result.writeAckFrame)
                scheduleVerifySoon()
            } else {
                log("写入等待阶段忽略非WRITE_ACK帧：" + BFGHex.encode(plain))
            }

        case .waitAfterProfile:
            guard isReadAck(from: plain, src: 0x10, index: 0x00, length: 1) else {
                log("Profile回读阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.afterProfile = BFGHex.u8(plain, 7)
            result.rawAfterProfileFrame = BFGHex.encode(plain)
            if result.afterProfile != targetProfile {
                if profileVerifyAttempts < Self.maxProfileVerifyAttempts {
                    result.verificationRetried = true
                    timeoutToken += 1
                    status(String(format: "暂时仍是旧档位 0x%02X；等待车辆保存后再次回读（%d/%d）…",
                                  result.afterProfile, profileVerifyAttempts + 1, Self.maxProfileVerifyAttempts))
                    if !profileRetryPending {
                        profileRetryPending = true
                        queue.asyncAfter(deadline: .now() + .milliseconds(1000)) { [weak self] in
                            self?.retryProfileVerificationSafely()
                        }
                    }
                    break
                }
                throw BfgError.protocolViolation(String(format: "连续%d次回读仍为0x%02X，目标为0x%02X",
                                                       profileVerifyAttempts, result.afterProfile, targetProfile))
            }
            result.profileReadbackVerified = true
            if result.communicationMode == .capacityScanCompat {
                result.resolvedAfterCapacityRaw = BfgProfileCatalog.expectedCore(targetProfile)
                finish(String(format: "Profile 0x%02X 已通过%@回读确认。",
                              targetProfile, result.communicationModeLabel))
                break
            }
            state = .waitAfterCapacity
            status("Profile回读完成；读取新的 capacity_core…")
            try requestCapacityVerification()

        case .waitAfterCapacity:
            guard isReadAck(from: plain, src: 0x10, index: 0x1C, length: 2) else {
                log("容量回读阶段忽略其他通知：" + BFGHex.encode(plain)); break
            }
            result.afterCapacityRaw = BFGHex.le16(plain, 7)
            result.rawAfterCapacityFrame = BFGHex.encode(plain)
            result.capacityReadbackVerified = true
            result.resolvedAfterCapacityRaw = result.afterCapacityRaw
            log("CAPACITY_AFTER reg=0x1C le16=\(result.afterCapacityRaw) frameLen=\(plain.count)")
            finish(String(format: "Profile 0x%02X 已写入并回读确认。", targetProfile))

        default:
            log("忽略当前状态通知：\(state) " + BFGHex.encode(plain))
        }
    }
}

// MARK: - Chained steps

extension BfgBleClient {
    private func handleTimeout(_ expected: State, _ error: String?) {
        if expected == .waitRegisterScan {
            result.registerScanTimeouts += 1
            advanceRegisterScan()
            return
        }

        if expected == .waitDisDashboardVersion {
            result.degradedReadback = true
            do {
                log("仪表版本地址无回复；继续通过数据一致性识别通信模式。")
                state = .waitDisEnergyWh
                try sendSn(Self.readDisEnergyWh)
                scheduleTimeout(.waitDisEnergyWh, 4000, "读取仪表能量参数无回复")
            } catch {
                fail("继续读取仪表能量参数失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisEnergyWh {
            result.degradedReadback = true
            do {
                log("仪表能量参数无回复；继续读取剩余容量。")
                state = .waitDisRemainingCapacity
                try sendSn(Self.readDisRemainingCapacity)
                scheduleTimeout(.waitDisRemainingCapacity, 4000, "读取仪表剩余容量无回复")
            } catch {
                fail("继续读取仪表剩余容量失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisRemainingCapacity {
            result.degradedReadback = true
            do {
                log("仪表剩余容量无回复；继续读取车辆电量。")
                state = .waitDisBattery
                try sendSn(Self.readDisBattery)
                scheduleTimeout(.waitDisBattery, 4000, "读取DIS rBattery(0xB5)无回复")
            } catch {
                fail("继续读取车辆电量失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisBattery {
            do {
                log("DIS电量地址无回复；继续读取电压用于通信识别。")
                state = .waitDisVrlaVoltage
                try sendSn(Self.readDisVrlaVoltage)
                scheduleTimeout(.waitDisVrlaVoltage, 4000, "读取DIS rVrlaVoltage(0xB1)无回复")
            } catch {
                fail("继续读取DIS电压失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisVrlaVoltage {
            do {
                log("DIS电压地址无回复；继续读取计量模块版本。")
                state = .waitDisBfgVersion
                try sendSn(Self.readDisBfgVersion)
                scheduleTimeout(.waitDisBfgVersion, 4000, "读取DIS rBFGV(0x3D)无回复")
            } catch {
                fail("继续读取计量模块版本失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisBfgVersion {
            do {
                log("计量模块版本地址无回复；继续读取彩屏仪表版本。")
                try readColorDisplayVersion()
            } catch {
                fail("通信模式识别失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitColorDisplayVersion {
            do {
                log("彩屏仪表版本无回复；仪表盘写入将被禁止。")
                try readCentreControllerVersion()
            } catch {
                fail("继续读取中控版本失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitCentreControllerVersion {
            do {
                log("中控版本无回复；仪表盘写入将被禁止。")
                try readDisConfig()
            } catch {
                fail("继续读取仪表配置失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitDisConfig {
            result.degradedReadback = true
            if operation == .writeDisVoltage {
                fail("仪表配置未读取到，本次没有发送写入。")
            } else {
                do {
                    log("仪表配置无回复；使用原有读数继续。")
                    try afterDisConfigRead()
                } catch {
                    fail("继续读取车辆数据失败：\(message(of: error))")
                }
            }
            return
        }

        if expected == .waitDisAfter && result.writeCommandSent {
            if disVerifyAttempts < Self.maxDisVerifyAttempts {
                result.verificationRetried = true
                retryDisVerificationSafely()
            } else {
                fail("仪表写入指令已发送，但多次回读无回复；请重新连接读取当前配置。")
            }
            return
        }

        if expected == .waitCapacityCompatScan {
            do {
                let register = CapacityCompatibilityResolver.registers[capacityScanRegisterIndex]
                log(String(format: "兼容容量地址0x%02X第%d次无回复；继续扫描。",
                           register, capacityScanRepeatIndex + 1))
                capacityScanValues[capacityScanRegisterIndex][capacityScanRepeatIndex] = -1
                try advanceCapacityCompatibilityScan()
            } catch {
                fail("继续兼容容量扫描失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitAfterProfile && result.writeCommandSent
            && profileVerifyAttempts < Self.maxProfileVerifyAttempts {
            result.verificationRetried = true
            do {
                try requestProfileVerification()
            } catch {
                fail("写入后再次回读失败：\(message(of: error))")
            }
            return
        }

        if expected == .waitAfterCapacity && result.profileReadbackVerified {
            if capacityVerifyAttempts < Self.maxCapacityVerifyAttempts {
                result.verificationRetried = true
                do {
                    status(String(format: "Profile已确认；再次读取容量参数（%d/%d）…",
                                  capacityVerifyAttempts + 1, Self.maxCapacityVerifyAttempts))
                    try requestCapacityVerification()
                } catch {
                    finish("Profile已回读确认；容量参数再次读取失败，按Profile确认写入成功。")
                }
            } else {
                finish("Profile已回读确认；容量参数多次无响应，按Profile确认写入成功。")
            }
            return
        }

        if expected == .waitAfterProfile && result.writeCommandSent {
            fail("写入指令已发送，但连续\(profileVerifyAttempts)次未收到Profile回读，暂时无法完成回读确认；"
                + "这不代表写入失败，请重新连接读取当前参数。")
            return
        }

        if let error {
            fail(error)
        } else if expected == .connecting, let peripheral {
            state = .discovering
            status("发现GATT服务…")
            peripheral.discoverServices([CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")])
            scheduleTimeout(.discovering, 6000, "发现服务超时")
        }
    }

    private func sendPairAuthRetry(_ attempt: Int) {
        queue.asyncAfter(deadline: .now() + .milliseconds(attempt == 0 ? 0 : 510)) { [weak self] in
            guard let self, !self.finished, self.state == .waitPairAuthRetries else { return }
            do {
                if attempt < 3 {
                    guard let serial14 = self.pairingSerial14 else {
                        throw BfgError.protocolViolation("配对序列号缺失")
                    }
                    try self.sendSn(try self.buildAuth(serial14))
                    self.sendPairAuthRetry(attempt + 1)
                } else {
                    guard let challenge = self.pairingChallenge16, let password32 = self.pairingPassword32,
                          let crypto = self.crypto, let serial14 = self.pairingSerial14 else {
                        throw BfgError.protocolViolation("配对状态异常")
                    }
                    try crypto.establishNameSession(authParam16: challenge)
                    var plain = try BFGHex.decode("5AA5203E045C00")
                    plain.append(password32)
                    let counter = self.nextCounter
                    self.nextCounter += 1
                    self.state = .waitPairConfirm
                    self.log("TX ctr=\(counter) SET_PWD 内容已隐藏")
                    try self.sendRaw(try crypto.encryptSn(plain, counter: counter))
                    self.status("配对请求已发出；请在车辆上按键确认")
                    self.scheduleTimeout(.waitPairConfirm, 60000, "配对确认超时；请唤醒车辆后重试")
                }
            } catch {
                self.fail("配对请求未完成：\(self.message(of: error))")
            }
        }
    }

    private func beginCommunicationIdentification() throws {
        state = .waitDisDashboardVersion
        status("识别车辆通信模式：读取仪表版本…")
        try sendSn(Self.readDisDashboardVersion)
        scheduleTimeout(.waitDisDashboardVersion, 4000, "读取仪表版本(0x1A)无回复")
    }

    private func requestRegisterScan() throws {
        if registerScanIndex > 0xFF {
            finish(String(format: "只读扫描完成：0x%02X 模块，%d 个地址有响应。",
                          registerScanModule, result.registerScanReplies))
            return
        }
        state = .waitRegisterScan
        if registerScanIndex % 16 == 0 {
            status(String(format: "正在只读扫描 %@：%d/256（可取消）",
                          registerScanModule == 0x01 ? "仪表盘" : "计量模块", registerScanIndex))
        }
        try sendSn(try RegisterReadPlan.request(module: registerScanModule, index: registerScanIndex))
        scheduleTimeout(.waitRegisterScan, 650, nil)
    }

    private func advanceRegisterScan() {
        timeoutToken += 1
        registerScanIndex += 1
        queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            guard let self, !self.finished, self.state == .waitRegisterScan else { return }
            do { try self.requestRegisterScan() }
            catch { self.fail("继续只读扫描失败：\(self.message(of: error))") }
        }
    }

    private func readDisConfig() throws {
        state = .waitDisConfig
        status("正在读取仪表电压配置…")
        try sendSn(Self.readDisConfig)
        scheduleTimeout(.waitDisConfig, 4000, "仪表电压配置没有回复")
    }

    private func readColorDisplayVersion() throws {
        state = .waitColorDisplayVersion
        status("正在读取彩屏仪表版本…")
        try sendSn(Self.readColorDisplayVersion)
        scheduleTimeout(.waitColorDisplayVersion, 3000, nil)
    }

    private func readCentreControllerVersion() throws {
        state = .waitCentreControllerVersion
        status("正在读取中控版本…")
        try sendSn(Self.readCentreControllerVersion)
        scheduleTimeout(.waitCentreControllerVersion, 3000, nil)
    }

    private func afterDisConfigRead() throws {
        if needsCapacityCompatibilityScan() {
            try beginCapacityCompatibilityScan()
        } else {
            try completeCommunicationIdentification()
        }
    }

    private func needsCapacityCompatibilityScan() -> Bool {
        let knownMeterVersion = result.disBfgVersionRaw == 0x0429 || result.disBfgVersionRaw == 0x0286
        let expected = BfgProfileCatalog.expectedCore(result.beforeProfile)
        let capacityInvalid = !CapacityCompatibilityResolver.isPlausible(result.beforeCapacityRaw)
            || (expected > 0 && result.beforeCapacityRaw != expected)
        return !knownMeterVersion || capacityInvalid
    }

    private func beginCapacityCompatibilityScan() throws {
        for index in capacityScanValues.indices {
            for inner in capacityScanValues[index].indices { capacityScanValues[index][inner] = -1 }
        }
        capacityScanLastFrames = Array(repeating: "", count: CapacityCompatibilityResolver.registers.count)
        capacityScanRegisterIndex = 0
        capacityScanRepeatIndex = 0
        state = .waitCapacityCompatScan
        status("容量读取异常；正在使用兼容模式核对容量信息…")
        log(String(format: "CAPACITY_COMPAT_SCAN_BEGIN bfgVersion=%@ profile=0x%02X core=%d registers=0E,0F,1A,1C,1E repeats=%d writes=false",
                   formatVersionRaw(result.disBfgVersionRaw), result.beforeProfile & 0xFF,
                   result.beforeCapacityRaw, CapacityCompatibilityResolver.repeats))
        try requestCurrentCapacityCompatibilityRegister()
    }

    private func requestCurrentCapacityCompatibilityRegister() throws {
        let register = CapacityCompatibilityResolver.registers[capacityScanRegisterIndex]
        let progress = capacityScanRegisterIndex * CapacityCompatibilityResolver.repeats + capacityScanRepeatIndex + 1
        let total = CapacityCompatibilityResolver.registers.count * CapacityCompatibilityResolver.repeats
        status(String(format: "兼容模式正在核对容量信息（%d/%d）…", progress, total))
        try sendSn(buildReadBfgWord(register))
        scheduleTimeout(.waitCapacityCompatScan, 4000,
                        String(format: "读取兼容容量地址0x%02X无回复", register))
    }

    private func advanceCapacityCompatibilityScan() throws {
        capacityScanRepeatIndex += 1
        if capacityScanRepeatIndex >= CapacityCompatibilityResolver.repeats {
            capacityScanRepeatIndex = 0
            capacityScanRegisterIndex += 1
        }
        if capacityScanRegisterIndex >= CapacityCompatibilityResolver.registers.count {
            finishCapacityCompatibilityScan()
        } else {
            try requestCurrentCapacityCompatibilityRegister()
        }
    }

    private func finishCapacityCompatibilityScan() {
        let expected = BfgProfileCatalog.expectedCore(result.beforeProfile)
        let resolution = CapacityCompatibilityResolver.resolve(expectedCapacity: expected,
                                                               readings: capacityScanValues)
        result.scannedCapacity0ERaw = resolution.value(forRegister: 0x0E)
        result.scannedCapacity0FRaw = resolution.value(forRegister: 0x0F)
        result.scannedDynamicCapacityRaw = resolution.stableValues.count > 2 ? resolution.stableValues[2] : -1
        result.scannedCoreCapacityRaw = resolution.stableValues.count > 3 ? resolution.stableValues[3] : -1
        result.scannedMirrorCapacityRaw = resolution.stableValues.count > 4 ? resolution.stableValues[4] : -1
        result.scannedSelectedCapacityRaw = resolution.selectedCapacity
        result.scannedSelectedCapacityRegister = resolution.selectedRegister
        result.capacityScanReason = resolution.reason
        result.rawScannedCapacity0EFrame = capacityScanLastFrames[0]
        result.rawScannedCapacity0FFrame = capacityScanLastFrames[1]
        result.rawScannedDynamicCapacityFrame = capacityScanLastFrames[2]
        result.rawScannedCoreCapacityFrame = capacityScanLastFrames[3]
        result.rawScannedMirrorCapacityFrame = capacityScanLastFrames[4]
        log(String(format: "CAPACITY_COMPAT_RESULT 0E=%d 0F=%d 1A=%d 1C=%d 1E=%d selected=%d reg=%@ reason=%@",
                   result.scannedCapacity0ERaw, result.scannedCapacity0FRaw,
                   result.scannedDynamicCapacityRaw, result.scannedCoreCapacityRaw,
                   result.scannedMirrorCapacityRaw, result.scannedSelectedCapacityRaw,
                   result.scannedSelectedCapacityRegister < 0 ? "none"
                    : String(format: "0x%02X", result.scannedSelectedCapacityRegister),
                   result.capacityScanReason))
        do { try completeCommunicationIdentification() }
        catch { fail("通信模式识别失败：\(message(of: error))") }
    }

    private func resolveCommunicationMode() {
        let decision = CommunicationModeResolver.resolve(
            profile: result.beforeProfile,
            bfgSoc: result.beforeSoc,
            bfgCapacity: result.beforeCapacityRaw,
            disSoc: result.disBatteryRaw,
            disVoltage: result.disVrlaVoltageRaw,
            dashboardVersion: result.disDashboardVersionRaw,
            bfgVersion: result.disBfgVersionRaw,
            scannedCapacity: result.scannedSelectedCapacityRaw)
        result.communicationMode = decision.mode
        result.communicationModeReason = decision.reason
        result.resolvedBeforeSoc = decision.resolvedSoc
        result.resolvedBeforeCapacityRaw = decision.resolvedCapacity
        result.writeSupported = decision.writeSupported
        let dashboardVoltage = result.dashboardVoltageReading
        log(String(format: "COMM_MODE=%@ dashboard=%@ bfg=%@ disConfig=0x%04X dashboardEnergyWh=%d dashboardRemainingCapacity=%d dashboardCalculatedVoltage=%.2f dashboardNominalVoltage=%d meterNominalVoltage=%d voltageMismatch=%@ rawSoc=%d disSoc=%d rawCapacity=%d scannedDynamic=%d scannedMirror=%d scannedSelected=%d selectedRegister=%@ resolvedCapacity=%d reason=%@",
                   String(describing: decision.mode),
                   formatVersionRaw(result.disDashboardVersionRaw),
                   formatVersionRaw(result.disBfgVersionRaw),
                   result.disConfigRaw,
                   result.disEnergyWhRaw,
                   result.disRemainingCapacityRaw,
                   dashboardVoltage.calculatedVoltage,
                   result.dashboardNominalVoltage(),
                   result.meterNominalVoltage(),
                   result.voltageMismatch() ? "true" : "false",
                   result.beforeSoc,
                   result.disBatteryRaw,
                   result.beforeCapacityRaw,
                   result.scannedDynamicCapacityRaw,
                   result.scannedMirrorCapacityRaw,
                   result.scannedSelectedCapacityRaw,
                   result.scannedSelectedCapacityRegister < 0 ? "none"
                    : String(format: "0x%02X", result.scannedSelectedCapacityRegister),
                   result.resolvedBeforeCapacityRaw,
                   decision.reason))
    }

    private func completeCommunicationIdentification() throws {
        resolveCommunicationMode()
        if operation == .writeDisVoltage {
            try beginDisVoltageWrite()
        } else if !result.writeSupported && operation == .writeProfile {
            fail("当前仪表与计量模块组合尚未通过写入验证；本次没有发送写入。请先导出诊断数据用于适配。")
        } else if operation == .writeProfile {
            try beginProfileWrite()
        } else {
            finish("车辆数据读取完成；已自动识别通信模式，本次没有写入。")
        }
    }

    private func beginProfileWrite() throws {
        guard !WriteAccessPolicy.isReadOnlySerial(serial) else {
            fail("该序列号以 N 开头，仅允许读取，不发送任何写入指令。")
            return
        }
        state = .waitWriteAck
        verifyScheduled = false
        profileVerifyAttempts = 0
        capacityVerifyAttempts = 0
        status(String(format: "%@；准备写入 Profile 0x%02X…", result.communicationModeLabel, targetProfile))
        try sendSn(buildWriteProfile(targetProfile))
        result.writeCommandSent = true
        // CMD 0x02 should reply with CMD 0x05. Even if the ACK is lost,
        // verify by a fresh READ instead of retransmitting the WRITE.
        queue.asyncAfter(deadline: .now() + .milliseconds(2400)) { [weak self] in
            self?.verifyAfterWriteSafely()
        }
    }

    private func beginDisVoltageWrite() throws {
        guard !WriteAccessPolicy.isReadOnlySerial(serial) else {
            fail("该序列号以 N 开头，仅允许读取，不发送任何写入指令。")
            return
        }
        guard DashboardWritePolicy.allows(dashboard: result.disDashboardVersionRaw,
                                          colorDisplay: result.colorDisplayVersionRaw,
                                          centre: result.centreControllerVersionRaw,
                                          meter: result.disBfgVersionRaw) else {
            fail(DashboardWritePolicy.blockedMessage)
            return
        }
        guard result.disConfigRaw == expectedDisConfigRaw else {
            fail("仪表配置在确认后发生变化；本次未写入，请重新连接读取。")
            return
        }
        let targetRaw: Int
        do {
            targetRaw = try DisVoltageConfig.target(currentRaw: result.disConfigRaw, voltage: targetProfile)
        } catch {
            fail(message(of: error))
            return
        }
        if DisVoltageConfig.requiresExtraWarning(currentRaw: result.disConfigRaw, targetRaw: targetRaw)
            && !allowUnverifiedDis {
            fail("该仪表配置尚未验证；本次未写入。")
            return
        }
        result.disConfigTargetRaw = targetRaw
        if targetRaw == result.disConfigRaw {
            result.disConfigAfterRaw = targetRaw
            result.disConfigReadbackVerified = true
            finish("仪表已是所选电压档位，无需写入。")
            return
        }
        state = .waitDisWriteAck
        disVerifyAttempts = 0
        status("正在尝试写入仪表电压配置；之后会自动回读…")
        try sendSn(try DisVoltageConfig.writePacket(targetRaw))
        result.writeCommandSent = true
        log(String(format: "DIS_CONFIG_WRITE before=0x%02X target=0x%02X", result.disConfigRaw, targetRaw))
        // A lost ACK must not cause a second write. Verification only repeats reads.
        queue.asyncAfter(deadline: .now() + .milliseconds(2200)) { [weak self] in
            self?.verifyAfterDisWriteSafely()
        }
    }

    private func verifyAfterDisWriteSafely() {
        guard !finished, state == .waitDisWriteAck else { return }
        do {
            state = .waitDisAfter
            try requestDisVerification()
        } catch {
            fail("仪表写入后无法回读：\(message(of: error))")
        }
    }

    private func retryDisVerificationSafely() {
        guard !finished, state == .waitDisAfter else { return }
        do { try requestDisVerification() }
        catch { fail("仪表配置再次回读失败：\(message(of: error))") }
    }

    private func requestDisVerification() throws {
        disVerifyAttempts += 1
        status(String(format: "仪表写入已发送，正在回读配置（%d/%d）…",
                      disVerifyAttempts, Self.maxDisVerifyAttempts))
        try sendSn(Self.readDisConfig)
        scheduleTimeout(.waitDisAfter, 4500, "仪表配置回读无回复")
    }

    private func scheduleVerifySoon() {
        guard !verifyScheduled, !finished, state == .waitWriteAck else { return }
        verifyScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(800)) { [weak self] in
            self?.verifyAfterWriteSafely()
        }
    }

    private func verifyAfterWriteSafely() {
        guard !finished, state == .waitWriteAck else { return }
        do {
            state = .waitAfterProfile
            try requestProfileVerification()
        } catch {
            fail("写入后验证失败：\(message(of: error))")
        }
    }

    private func retryProfileVerificationSafely() {
        profileRetryPending = false
        guard !finished, state == .waitAfterProfile else { return }
        do { try requestProfileVerification() }
        catch { fail("写入后再次回读失败：\(message(of: error))") }
    }

    private func requestProfileVerification() throws {
        profileRetryPending = false
        profileVerifyAttempts += 1
        if profileVerifyAttempts > 1 { result.verificationRetried = true }
        status(String(format: "写入已发送；正在回读 Profile（%d/%d）…",
                      profileVerifyAttempts, Self.maxProfileVerifyAttempts))
        try sendSn(Self.readProfile)
        scheduleTimeout(.waitAfterProfile, 4500, "写入后Profile回读无回复")
    }

    private func requestCapacityVerification() throws {
        capacityVerifyAttempts += 1
        if capacityVerifyAttempts > 1 { result.verificationRetried = true }
        try sendSn(Self.readCapacity)
        scheduleTimeout(.waitAfterCapacity, 4500, "写入后读取容量参数无回复")
    }

    private func handlePostWriteConnectionLoss(_ reason: String) -> Bool {
        if operation == .writeDisVoltage && result.writeCommandSent {
            if result.disConfigReadbackVerified {
                finish("仪表配置已回读确认；随后连接中断。断电保持仍需验证。")
            } else {
                fail("仪表写入指令已发送，但连接中断，结果尚未确认；请重新连接读取当前配置。")
            }
            return true
        }
        guard operation == .writeProfile, result.writeCommandSent else { return false }
        if result.profileReadbackVerified || result.afterProfile == targetProfile {
            result.profileReadbackVerified = true
            finish("Profile已回读为目标档位；随后连接中断，按已确认写入成功处理。" + reason)
        } else {
            fail("写入指令已发送，但" + reason + "，暂时无法完成回读确认；这不代表写入失败，请重新连接读取当前参数。")
        }
        return true
    }

    private func message(of error: Error) -> String {
        if let bfg = error as? BfgError, let text = bfg.errorDescription { return text }
        let text = error.localizedDescription
        return text.isEmpty ? String(describing: error) : text
    }
}
