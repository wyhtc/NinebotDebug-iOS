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
    static let disBoardId = 1
    static let tftBoardId = 0x23
    static let protocolBtId = 0x3E
    static let cmdIapBegin = 7
    static let cmdIapWrite = 8
    static let cmdIapCrc = 9
    static let cmdIapReset = 10
    static let cmdWriteNoResponse = 3
    static let disHandleRgb1Index = 142
    static let disHandleRgb2Index = 157
    static let disIapLength = 128
    static let tftIapLength = 128
    static let tftPacketInterval: UInt64 = 10_000_000
    static let resetSettle: UInt64 = 1_500_000_000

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
    var central: CBCentralManager!
    var peripheral: CBPeripheral?
    var txCharacteristic: CBCharacteristic?
    var rxCharacteristic: CBCharacteristic?
    var encryption: NinebotEncryption2?
    var deviceName = ""
    var identity: VehicleIdentity?
    var authenticated = false
    var connected = false
    var busy = false

    var counter = 2
    var highestReceived = -1
    var receiveBuffer = Data()
    var writeQueue: [Data] = []
    struct WriteWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }
    var writeWaiters: [WriteWaiter] = []
    var writeInFlight = false
    var hasWrittenOnce = false
    var scanTimer: DispatchWorkItem?

    var scanHits: [UUID: ScanHit] = [:]
    var scanning = false
    var scanUnfiltered = false

    struct PendingRequest {
        let id: UUID
        let predicate: (Data) -> Bool
        let initial: Bool
        var interim: ((Data) -> Void)?
        let continuation: CheckedContinuation<Data, Error>
        var timeout: DispatchWorkItem?
    }

    var pending: PendingRequest?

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
}
