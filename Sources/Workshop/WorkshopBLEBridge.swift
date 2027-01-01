import Foundation
import CoreBluetooth

/// 网页工坊（ninebot-web）原生桥。
///
/// 网页内的 `Native BLE bridge`（index.html 内嵌脚本）在检测到
/// `window.webkit.messageHandlers.nb` 后，会用一套简化的 Web Bluetooth
/// polyfill 接管 `navigator.bluetooth`，并把调用转发到这里：
///
///   scan/connect → getPrimaryService → getCharacteristic → startNotifications / write / read
///
/// 我们只负责把它映射到 CoreBluetooth，协议解析全部留在网页 JS 里执行。
@MainActor
final class WorkshopBLEBridge: NSObject, ObservableObject {
    enum BridgeError: LocalizedError {
        case bluetoothOff
        case notFound
        case notConnected
        case timeout
        case unsupported(String)

        var errorDescription: String? {
            switch self {
            case .bluetoothOff: return "蓝牙未开启或未授权"
            case .notFound: return "没有扫描到设备"
            case .notConnected: return "设备尚未连接"
            case .timeout: return "操作超时"
            case .unsupported(let s): return s
            }
        }
    }

    @Published private(set) var lastError: String?
    @Published private(set) var statusText = "未连接"
    @Published private(set) var connectedName: String?

    private var central: CBCentralManager!
    private var discovered: [CBPeripheral] = []
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var notifyCharacteristics: [String: CBCharacteristic] = [:]

    /// 把 JS 的 {id, method, args} 交回来的回调，由 WorkshopView 注入
    var onResolve: ((String, String?, String?) -> Void)?
    /// 通知数据回传：uuid + base64
    var onNotification: ((String, String) -> Void)?
    var onDisconnect: (() -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - 入口

    func handle(id: String, method: String, args: [String: Any]) {
        Task {
            do {
                let result = try await perform(method: method, args: args)
                onResolve?(id, Self.json(result), nil)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                lastError = message
                statusText = "错误：\(message)"
                onResolve?(id, nil, message)
            }
        }
    }

    private func perform(method: String, args: [String: Any]) async throws -> Any? {
        switch method {
        case "requestDevice":
            return try await requestDevice(args: args)
        case "getDevices":
            return peripherals.values.map { ["id": $0.identifier.uuidString, "name": $0.name ?? "设备"] }
        case "connect":
            guard let id = args["id"] as? String, let uuid = UUID(uuidString: id),
                  let peripheral = peripherals[uuid] ?? knownPeripherals[uuid] else {
                throw BridgeError.notFound
            }
            try await connect(peripheral)
            return ["id": peripheral.identifier.uuidString, "name": peripheral.name ?? ""]
        case "disconnect":
            disconnectActive()
            return nil
        case "getPrimaryService":
            guard let uuid = args["uuid"] as? String else { throw BridgeError.unsupported("缺少服务 UUID") }
            _ = try requireService(uuid)
            return ["uuid": uuid]
        case "getCharacteristic":
            let service = try requireService(args["service"] as? String)
            let uuid = try requireCBUUID(args["uuid"] as? String)
            let characteristic = try requireCharacteristic(service: service, uuid: uuid)
            return ["properties": [
                "write": characteristic.properties.contains(.write),
                "writeWithoutResponse": characteristic.properties.contains(.writeWithoutResponse),
                "notify": characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate),
                "read": characteristic.properties.contains(.read)
            ]]
        case "startNotifications":
            let service = try requireService(args["service"] as? String)
            let uuid = try requireCBUUID(args["uuid"] as? String)
            let characteristic = try requireCharacteristic(service: service, uuid: uuid)
            guard let peripheral = active else { throw BridgeError.notConnected }
            peripheral.setNotifyValue(true, for: characteristic)
            notifyCharacteristics[uuid.uuidString.uppercased()] = characteristic
            return ["uuid": uuid.uuidString]
        case "write":
            let service = try requireService(args["service"] as? String)
            let uuid = try requireCBUUID(args["uuid"] as? String)
            let characteristic = try requireCharacteristic(service: service, uuid: uuid)
            guard let peripheral = active else { throw BridgeError.notConnected }
            guard let data = Data(base64Encoded: (args["data"] as? String) ?? "") else {
                throw BridgeError.unsupported("写入数据不是合法 base64")
            }
            let withoutResponse = (args["withoutResponse"] as? Bool) ?? false
            let type: CBCharacteristicWriteType = withoutResponse ? .withoutResponse : .withResponse
            peripheral.writeValue(data, for: characteristic, type: type)
            return nil
        case "read":
            let service = try requireService(args["service"] as? String)
            let uuid = try requireCBUUID(args["uuid"] as? String)
            let characteristic = try requireCharacteristic(service: service, uuid: uuid)
            guard let peripheral = active else { throw BridgeError.notConnected }
            peripheral.readValue(for: characteristic)
            return ["data": characteristic.value?.base64EncodedString() ?? ""]
        default:
            throw BridgeError.unsupported("未实现的方法 \(method)")
        }
    }

    // MARK: - 扫描

    private var knownPeripherals: [UUID: CBPeripheral] = [:]

    private func requestDevice(args: [String: Any]) async throws -> Any? {
        guard central.state == .poweredOn else { throw BridgeError.bluetoothOff }
        let services = (args["services"] as? [String])?.compactMap { CBUUID(string: $0) } ?? []
        discovered = []
        central.scanForPeripherals(withServices: services.isEmpty ? nil : services,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        statusText = "正在扫描设备…"
        let list = await waitForScanWindow(seconds: 6)
        central.stopScan()
        guard let best = list.first else {
            statusText = "未扫描到设备"
            throw BridgeError.notFound
        }
        peripherals[best.identifier] = best
        statusText = "已发现 \(list.count) 台，选用 \(best.name ?? "设备")"
        return ["id": best.identifier.uuidString, "name": best.name ?? "设备"]
    }

    private func waitForScanWindow(seconds: Double) async -> [CBPeripheral] {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !discovered.isEmpty,
               discovered.contains(where: { ($0.name ?? "").uppercased().contains("NINE") }) {
                break
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        // Ninebot 设备优先，其次按信号强度近似（发现顺序）
        let ninebot = discovered.filter { ($0.name ?? "").uppercased().contains("NINE") }
        if !ninebot.isEmpty { return ninebot }
        return discovered
    }

    // MARK: - 连接

    private func connect(_ peripheral: CBPeripheral) async throws {
        if active?.identifier == peripheral.identifier, peripheral.state == .connected {
            return
        }
        disconnectActive()
        peripheral.delegate = self
        active = peripheral
        statusText = "正在连接 \(peripheral.name ?? "")…"
        central.connect(peripheral, options: nil)
        try await waitUntil(timeout: 15) { peripheral.state == .connected }
        statusText = "已连接，正在发现服务…"
        peripheral.discoverServices(nil)
        try await waitUntil(timeout: 15) {
            (peripheral.services?.isEmpty == false)
        }
        statusText = "已连接 \(peripheral.name ?? "")"
        connectedName = peripheral.name
    }

    private func disconnectActive() {
        if let active {
            central.cancelPeripheralConnection(active)
        }
        active = nil
        connectedName = nil
        notifyCharacteristics.removeAll()
        statusText = "未连接"
    }

    private func waitUntil(timeout seconds: Double, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        throw BridgeError.timeout
    }

    // MARK: - 查找

    private func requireService(_ uuidString: String?) throws -> CBService {
        guard let peripheral = active, let services = peripheral.services else {
            throw BridgeError.notConnected
        }
        guard let uuidString, let uuid = UUID(uuidString: uuidString) else {
            throw BridgeError.unsupported("服务 UUID 无效")
        }
        let target = CBUUID(nsuuid: uuid)
        if let match = services.first(where: { $0.uuid == target }) {
            if match.characteristics == nil {
                peripheral.discoverCharacteristics(nil, for: match)
            }
            return match
        }
        // 兼容 16 位短 UUID
        if let short = services.first(where: { $0.uuid.uuidString.uppercased().hasSuffix(uuidString.uppercased()) }) {
            return short
        }
        throw BridgeError.unsupported("服务 \(uuidString) 不存在")
    }

    private func requireCBUUID(_ string: String?) throws -> CBUUID {
        guard let string, !string.isEmpty else { throw BridgeError.unsupported("特征 UUID 无效") }
        return CBUUID(string: string)
    }

    private func requireCharacteristic(service: CBService, uuid: CBUUID) throws -> CBCharacteristic {
        guard let characteristics = service.characteristics else {
            throw BridgeError.unsupported("特征尚未发现，请稍后重试")
        }
        if let match = characteristics.first(where: { $0.uuid == uuid }) { return match }
        if let match = characteristics.first(where: {
            $0.uuid.uuidString.uppercased().hasSuffix(uuid.uuidString.uppercased())
        }) { return match }
        throw BridgeError.unsupported("特征 \(uuid.uuidString) 不存在")
    }

    // MARK: - JSON

    private static func json(_ value: Any?) -> String? {
        guard let value else { return nil }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

extension WorkshopBLEBridge: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        Task { @MainActor in
            if state != .poweredOn { self.statusText = "蓝牙不可用" }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        Task { @MainActor in
            if !self.discovered.contains(where: { $0.identifier == peripheral.identifier }) {
                self.discovered.append(peripheral)
            }
            self.peripherals[peripheral.identifier] = peripheral
            self.knownPeripherals[peripheral.identifier] = peripheral
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.statusText = "已连接"
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            if self.active?.identifier == peripheral.identifier {
                self.active = nil
                self.connectedName = nil
                self.statusText = "连接已断开"
                self.onDisconnect?()
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        // services 已写入 peripheral，等待 waitUntil 轮询
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard let data = characteristic.value else { return }
        let uuid = characteristic.uuid.uuidString
        let b64 = data.base64EncodedString()
        Task { @MainActor in
            self.onNotification?(uuid, b64)
        }
    }
}
