import Foundation
import CoreBluetooth

/// Passive 12-second discovery used by "临时密钥配对" and by vehicle refresh.
/// iOS hides BLE MAC addresses, so vehicles are identified by the 14-character
/// serial number the firmware advertises as its local name.
final class BfgScanner: NSObject {
    struct Candidate {
        let serial: String
        let peripheral: CBPeripheral
        let rssi: Int
    }

    private var central: CBCentralManager?
    private var candidates: [String: Candidate] = [:]
    private var timer: Timer?
    private var remaining: Int = 0
    private var finished = false

    var onCandidatesChanged: (([Candidate]) -> Void)?
    var onTick: ((Int) -> Void)?
    var onFinished: (([Candidate]) -> Void)?
    var onFailure: ((String) -> Void)?

    var isScanning: Bool { central != nil && !finished }

    func start(seconds: Int) {
        remaining = seconds
        finished = false
        candidates.removeAll()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func stop() {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        central?.stopScan()
        central = nil
        // Keep the same ordering as the UI list, otherwise a row tap would map
        // to a different vehicle after the scan ends.
        onFinished?(candidates.values.sorted { $0.serial < $1.serial })
    }

    private func beginScanning() {
        guard let central, central.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        onTick?(remaining)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.remaining -= 1
            if self.remaining <= 0 {
                self.stop()
            } else {
                self.onTick?(self.remaining)
            }
        }
    }
}

extension BfgScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            beginScanning()
        case .poweredOff:
            abort("系统蓝牙尚未开启。请打开蓝牙后返回重新扫描。")
        case .unauthorized:
            abort("需要蓝牙权限才能扫描车辆。请在系统设置中允许本应用使用蓝牙。")
        case .unsupported:
            abort("此设备不支持蓝牙低功耗。")
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        guard !finished else { return }
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (advertised?.isEmpty == false ? advertised : peripheral.name) ?? ""
        let serial = name.trimmingCharacters(in: .whitespaces).uppercased()
        guard serial.range(of: "^[A-Z0-9]{14}$", options: .regularExpression) != nil else { return }
        guard candidates[serial] == nil else { return }
        candidates[serial] = Candidate(serial: serial, peripheral: peripheral, rssi: RSSI.intValue)
        onCandidatesChanged?(Array(candidates.values).sorted { $0.serial < $1.serial })
    }

    private func abort(_ message: String) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        timer = nil
        central?.stopScan()
        central = nil
        onFailure?(message)
    }
}
