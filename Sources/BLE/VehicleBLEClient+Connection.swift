import Foundation
import CoreBluetooth

extension VehicleBLEClient {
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

    func stopScan() {
        queue.async { self.finishScan() }
    }

    func finishScan() {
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
    func isConnectionActive(for id: UUID) -> Bool {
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

    func teardown(reason: String?) {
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

    func authenticate(_ identity: VehicleIdentity) async throws {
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

}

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

    func startHandshake() {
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

    func dispatch(_ wire: Data) {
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
