import Foundation
import SwiftUI
import UIKit
import WebKit

/// Screen state pushed into the bundled prototype. Mirrors MainActivity's bridge.
final class BFGAppModel: NSObject, ObservableObject {
    struct RiskPrompt: Identifiable {
        let id = UUID()
        let seconds: Int
        let title: String
        let message: String
        let confirmTitle: String
        let onConfirm: () -> Void
    }

    struct Notice: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    @Published var riskPrompt: RiskPrompt?
    @Published var shareItems: [Any] = []
    @Published var notice: Notice?
    @Published var showLicense = false

    weak var webView: WKWebView?

    var client: BfgBleClient?
    /// 从仪表调试打开时传入的已认证会话
    var bridge: VehicleBLEClient?
    /// 从 No.9调试 里以弹层方式打开时，用来关闭自己
    var onRequestClose: (() -> Void)?
    var scanner: BfgScanner?
    var activeOperation: BfgOperation?
    var selectedIndex = -1
    var lastRead: BfgResult?
    var currentScreen = "home"
    var scanningCandidates: [BfgScanner.Candidate] = []
    var pairCandidateSerials: [String] = []
    var pendingRepairSerial: String?

    // Write orchestration
    struct WriteRequest {
        var type: String
        var voltage: Int
        var capacity: Double
    }
    var pendingPrewrite: WriteRequest?
    var pendingPrewriteProfileIndex = -1
    var precheckExpectedDisRaw = -1
    var pendingRetryWrite: WriteRequest?
    var pendingUnverifiedVoltage = 0
    var allowUnverifiedDisWrite = false
    var restoringBackup = false
    var suppressNextFailure = false
    var pendingWriteAfterRead = false
    var lastAttemptedWrite: WriteRequest?
    var lastReadProfile = -1
    var lastReadDisConfigRaw = -1
    var lastReadWriteSupported = false
    var preferredWriteType = "meter"
    var advancedWriteEnabled = false

    // Post-write verification
    var pendingPostWriteVerification = false
    var postWriteCheckAttempts = 0
    var postWriteExpectedProfile = -1
    var postWriteExpectedDisRaw = -1

    let store = VehicleStore.shared

    var selectedVehicle: Vehicle? {
        store.vehicle(at: selectedIndex)
    }

    // MARK: - Bridge entry

    func handle(action: String, value: String) {
        switch action {
        case "screen":
            currentScreen = value
        case "modal-state":
            break
        case "vehicles":
            go("vehicles")
        case "settings":
            go("settings")
        case "delete-vehicle":
            if let index = Int(value) { confirmDeleteVehicle(at: index) }
        case "select-vehicle":
            if let index = Int(value), store.vehicle(at: index) != nil {
                selectedIndex = index
                lastRead = nil
                pushSnapshot()
            }
        case "refresh-vehicles":
            startVehicleDiscovery()
        case "set-root", "set-fallback", "import-root", "refresh-root", "select-apk", "launch-ninebot":
            // Android-only virtual environment features; iOS reads vehicles over BLE instead.
            push(["errorMessage": "iOS 版本通过蓝牙直接扫描车辆，不需要导入 APK 或 Root。"])
        case "export-diag":
            exportDiagnostics()
        case "export-history":
            exportWriteHistory()
        case "set-advanced":
            setAdvancedWrite(value == "true")
        case "show-license":
            showLicense = true
        case "switch-tool":
            onRequestClose?()
        case "clear-data":
            confirmClearData()
        case "scan-dis", "scan-bfg":
            guard selectedVehicle != nil else {
                push(["modal": "scan-unavailable", "errorMessage": "请先在车辆管理中选择自己的车辆。"])
                return
            }
            startRegisterScan(module: action == "scan-dis" ? 0x01 : 0x10)
        case "restore-first":
            restoreFromBackup(store.firstBackup(selectedVehicle?.serial ?? ""), label: "首次原参数")
        case "restore-prewrite":
            restoreFromBackup(store.prewriteBackup(selectedVehicle?.serial ?? ""), label: "最近写入前参数")
        case "pair-scan":
            startPairingScan()
        case "pair-select":
            if let index = Int(value), index >= 0, index < scanningCandidates.count {
                pendingRepairSerial = scanningCandidates[index].serial
            }
        case "begin-pair":
            beginPair(index: Int(value) ?? -1)
        case "begin-connect", "refresh-read":
            pendingWriteAfterRead = true
            startRead(operation: .compareRead, screen: "connect-progress")
        case "retry-connect":
            startRead(operation: .compareRead, screen: "connect-progress")
        case "start-repair":
            if let vehicle = selectedVehicle {
                pendingRepairSerial = vehicle.serial
            }
            startPairingScan()
            go("pair-list")
        case "missing-vehicle":
            push(["modal": "missing-vehicle"])
        case "open-bluetooth-settings":
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        case "post-write-reread":
            beginPostWriteCheck()
        case "retry-write":
            guard let request = decodeWriteRequest(value) else {
                writeFailure("目标参数无效，请重新选择电压和容量。")
                return
            }
            pendingRetryWrite = request
            startRead(operation: .compareRead, screen: "connect-progress")
        case "confirm-unverified-dis":
            allowUnverifiedDisWrite = true
            beginPrecheck(WriteRequest(type: "dashboard", voltage: pendingUnverifiedVoltage, capacity: 0))
        case "do-write":
            guard let request = decodeWriteRequest(value) else {
                writeFailure("目标参数无效，请重新选择电压和容量。")
                return
            }
            requestWrite(request)
        case "cancel":
            cancelActiveWork()
        default:
            break
        }
    }

    // MARK: - Screens

    func go(_ screen: String) {
        currentScreen = screen
        guard let webView else { return }
        let quoted = "\"" + screen.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        webView.evaluateJavaScript("window.bfgNativeGo(\(quoted))")
    }

    func push(_ payload: [String: Any]) {
        guard let webView else { return }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.bfgNativeUpdate(\(json))")
    }

    // MARK: - Snapshot

    func pushSnapshot() {
        var data: [String: Any] = [:]
        let vehicle = selectedVehicle
        data["vehicleSn"] = vehicle?.serial ?? ""
        data["vehicleModel"] = vehicle?.detail ?? ""
        data["officialImported"] = false
        data["rootMode"] = false
        data["rootFallback"] = true
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "6.0.0"
        data["appVersion"] = version
        data["ios"] = true
        data["selectedVehicleIndex"] = vehicle == nil ? -1 : selectedIndex
        data["connected"] = lastRead != nil && vehicle != nil
        data["dark"] = UITraitCollection.current.userInterfaceStyle == .dark
        data["vehicles"] = store.allVehicles.map { ["sn": $0.serial, "detail": $0.detail] }

        let serial = vehicle?.serial ?? ""
        let first = store.firstBackup(serial)
        let recent = store.prewriteBackup(serial)
        data["firstBackup"] = first.valid ? backupDescription(first) : "尚未建立"
        data["recentBackup"] = recent.valid ? backupDescription(recent) : "尚无写入前快照"
        data["firstBackupValid"] = first.valid
        data["recentBackupValid"] = recent.valid
        data["backupAlternativesDiffer"] = first.valid && recent.valid
            && (first.profile != recent.profile || first.capacity != recent.capacity)
        let confirmed = serial.isEmpty ? -1 : store.lastConfirmedProfile(serial)
        data["lastConfirmedTarget"] = confirmed < 0
            ? "尚无已确认的写入"
            : voltageName(confirmed) + " · " + formatCapacityShort(BfgProfileCatalog.expectedCore(confirmed))

        if let read = lastRead {
            data["soc"] = read.displaySoc() < 0 ? "--" : read.displaySoc()
            data["batteryVoltage"] = formatBatteryVoltage(read.disVrlaVoltageRaw)
            data["remainingCapacity"] = read.disRemainingCapacityRaw < 0
                ? "--"
                : PostWriteCheckPolicy.capacityPending(soc: read.displaySoc(),
                                                       remainingCapacityRaw: read.disRemainingCapacityRaw)
                ? "暂未读到"
                : formatCapacityShort(read.disRemainingCapacityRaw)
            let shownProfile = read.operation == .writeProfile && read.afterProfile >= 0
                ? read.afterProfile : read.beforeProfile
            let shownCapacity = read.operation == .writeProfile
                ? read.displayAfterCapacity() : read.displayBeforeCapacity()
            let shownDashboardRaw = read.operation == .writeDisVoltage && read.disConfigReadbackVerified
                ? read.disConfigAfterRaw : read.disConfigRaw
            let dashboardNominal = read.operation == .writeDisVoltage && read.disConfigReadbackVerified
                ? DisVoltageConfig.nominalVoltage(shownDashboardRaw)
                : read.dashboardNominalVoltage()
            data["dashboardVoltage"] = formatNominalVoltage(dashboardNominal)
            data["dashboardCapacity"] = "未读取到"
            data["meterVoltage"] = shownProfile < 0 ? "--" : voltageName(shownProfile)
            data["meterCapacity"] = shownCapacity < 0 ? "--" : formatCapacityShort(shownCapacity)
            data["dashboardFirmware"] = formatFwVersion(read.disDashboardVersionRaw)
            data["colorDisplayFirmware"] = formatFwVersion(read.colorDisplayVersionRaw)
            data["centreFirmware"] = formatFwVersion(read.centreControllerVersionRaw)
            data["meterFirmware"] = formatFwVersion(read.disBfgVersionRaw)
        }

        let readOnly = WriteAccessPolicy.isReadOnlySerial(vehicle?.serial)
        data["readOnlyVehicle"] = readOnly
        data["writeSupported"] = lastReadWriteSupported && !readOnly
        data["dashboardWriteSupported"] = !readOnly
            && dashboardWriteAllowed(lastRead)
            && DisVoltageConfig.nominalVoltage(lastReadDisConfigRaw) > 0
        data["writeType"] = preferredWriteType
        data["advancedWriteEnabled"] = advancedWriteEnabled
        data["needsPairing"] = vehicle.map { store.password(for: $0.serial) == nil } ?? true
        data["writeHistoryCount"] = serial.isEmpty ? 0 : WriteHistoryStore.shared.count(for: serial)

        var capacities: [Double] = []
        for index in 0...0xF {
            let ah = Double(BfgProfileCatalog.expectedCore((index << 4) | BfgProfileCatalog.voltageCode(60))) / 1000.0
            if !capacities.contains(ah) { capacities.append(ah) }
        }
        data["availableCapacities"] = capacities.sorted()
        var byVoltage: [String: [Double]] = [:]
        for voltage in [48, 60, 72] {
            byVoltage[String(voltage)] = BfgProfileCatalog.capacities(forVoltage: voltage)
        }
        data["capacityByVoltage"] = byVoltage
        if lastReadProfile >= 0 {
            data["voltage"] = BfgProfileCatalog.nominalVoltage(lastReadProfile)
            data["capacity"] = Double(BfgProfileCatalog.expectedCore(lastReadProfile)) / 1000.0
        }
        push(data)
    }

    // MARK: - Read

    func startRead(operation: BfgOperation, screen: String) {
        guard let vehicle = selectedVehicle else {
            push(["modal": "missing-vehicle"])
            return
        }
        guard !isBusy else { return }
        go(screen)
        start(vehicle: vehicle, operation: operation, target: 0,
              expectedDisConfig: -1, allowUnverified: false)
    }

    func startRegisterScan(module: Int) {
        guard let vehicle = selectedVehicle else {
            push(["modal": "scan-unavailable", "errorMessage": "请先在车辆管理中选择自己的车辆。"])
            return
        }
        guard !isBusy else { return }
        push(["scanModule": module == 0x01 ? "仪表盘" : "计量模块",
              "scanReplies": 0,
              "scanTimeouts": 0,
              "errorMessage": ""])
        go("scan-progress")
        start(vehicle: vehicle, operation: .registerScan, target: module,
              expectedDisConfig: -1, allowUnverified: false)
    }

    func start(vehicle: Vehicle,
                       operation: BfgOperation,
                       target: Int,
                       expectedDisConfig: Int,
                       allowUnverified: Bool) {
        guard !isBusy else { return }
        activeOperation = operation
        DiagnosticRecorder.shared.start(serial: vehicle.serial, operation: operation.rawValue, target: target)
        let client = BfgBleClient(serial: vehicle.serial,
                                  operation: operation,
                                  targetProfile: target,
                                  expectedDisConfigRaw: expectedDisConfig,
                                  allowUnverifiedDis: allowUnverified,
                                  password16: store.password(for: vehicle.serial),
                                  bridge: bridge,
                                  delegate: self)
        client.onPairingEstablished = { [weak self] serial, password in
            self?.store.store(password32: password, for: serial)
        }
        self.client = client
        client.start()
    }

    var isBusy: Bool { activeOperation != nil }

    func cancelActiveWork() {
        scanner?.stop()
        scanner = nil
        if let client {
            // A user-initiated cancel must not surface as a connection failure.
            suppressNextFailure = true
            client.cancel()
        }
        client = nil
        activeOperation = nil
        pendingPrewrite = nil
        pendingRetryWrite = nil
        pendingPostWriteVerification = false
        push(["busyMessage": ""])
    }

    // MARK: - Pairing

    func startPairingScan() {
        startScan(seconds: 12, forPairing: true)
    }

    func startVehicleDiscovery() {
        go("vehicles")
        guard !isBusy else {
            push(["errorMessage": "正在与车辆通信，请先等待当前操作结束再扫描。"])
            return
        }
        startScan(seconds: 8, forPairing: false)
    }

    func startScan(seconds: Int, forPairing: Bool) {
        scanner?.stop()
        scanningCandidates.removeAll()
        let scanner = BfgScanner()
        self.scanner = scanner
        push(["pairScanning": true,
              "pairScanSeconds": seconds,
              "errorMessage": "",
              "busyMessage": "正在扫描附近车辆…"])
        if forPairing { go("pair-list") }

        scanner.onCandidatesChanged = { [weak self] candidates in
            guard let self else { return }
            self.scanningCandidates = candidates
            let list = candidates.map { ["sn": $0.serial, "detail": "核对序列号，确认是自己的车辆"] }
            if forPairing {
                self.push(["vehicles": list, "pairScanning": true, "screen": "pair-list"])
            } else {
                var indexOfSelected = -1
                for candidate in candidates {
                    self.store.remember(serial: candidate.serial, detail: "附近车辆 · 需临时密钥配对")
                }
                if let selected = self.selectedVehicle {
                    indexOfSelected = self.store.index(of: selected.serial) ?? -1
                }
                if indexOfSelected >= 0 { self.selectedIndex = indexOfSelected }
                self.pushSnapshot()
            }
        }
        scanner.onTick = { [weak self] remaining in
            self?.push(["pairScanning": true, "pairScanSeconds": remaining])
        }
        scanner.onFinished = { [weak self] candidates in
            guard let self else { return }
            self.scanningCandidates = candidates
            self.push(["pairScanning": false, "pairScanSeconds": 0])
            if candidates.isEmpty {
                self.push(["errorMessage": forPairing
                    ? "未搜索到车辆。请唤醒车辆、靠近手机后重新扫描。"
                    : "附近没有搜索到车辆。请确认车辆已开机、靠近手机，并检查系统设置里的蓝牙权限。"])
            }
            self.scanner = nil
        }
        scanner.onFailure = { [weak self] message in
            guard let self else { return }
            self.push(["pairScanning": false, "pairScanSeconds": 0, "modal": "bluetooth-off", "errorMessage": message])
            self.scanner = nil
        }
        scanner.start(seconds: seconds)
    }

    func beginPair(index: Int) {
        var serial: String?
        if index >= 0, index < scanningCandidates.count {
            serial = scanningCandidates[index].serial
        } else {
            // Single-button flow: pairing the vehicle that is already selected.
            serial = selectedVehicle?.serial ?? pendingRepairSerial
        }
        guard let serial, let vehicle = vehicleForPairing(serial: serial) else {
            push(["screen": "pair-list", "errorMessage": "请重新扫描并选择车辆。"])
            return
        }
        scanner?.stop()
        scanner = nil
        go("pair-progress")
        start(vehicle: vehicle, operation: .pairAndRead, target: 0,
              expectedDisConfig: -1, allowUnverified: false)
    }

    func confirmDeleteVehicle(at index: Int) {
        guard let vehicle = store.vehicle(at: index) else { return }
        riskPrompt = RiskPrompt(
            seconds: 0,
            title: "删除车辆",
            message: "将把 \(vehicle.serial) 从车辆列表移除，并清除本次运行的配对凭据。参数备份会保留。",
            confirmTitle: "删除",
            onConfirm: { [weak self] in
                guard let self else { return }
                let wasSelected = self.selectedVehicle?.serial == vehicle.serial
                self.store.remove(serial: vehicle.serial)
                if wasSelected {
                    self.selectedIndex = -1
                    self.lastRead = nil
                } else if self.selectedIndex > index {
                    self.selectedIndex -= 1
                }
                self.pushSnapshot()
                self.go("vehicles")
            })
    }

    func vehicleForPairing(serial: String) -> Vehicle? {
        if let index = store.index(of: serial), let existing = store.vehicle(at: index) {
            selectedIndex = index
            return existing
        }
        store.remember(serial: serial, detail: "附近车辆 · 待配对")
        if let index = store.index(of: serial) {
            selectedIndex = index
            return store.vehicle(at: index)
        }
        return nil
    }

    // MARK: - Writes

    func decodeWriteRequest(_ json: String) -> WriteRequest? {
        guard let data = json.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any],
              let type = object["type"] as? String,
              let voltageNumber = object["voltage"] as? NSNumber,
              let capacityNumber = object["capacity"] as? NSNumber else { return nil }
        guard type == "dashboard" || type == "meter" else { return nil }
        return WriteRequest(type: type,
                            voltage: voltageNumber.intValue,
                            capacity: capacityNumber.doubleValue)
    }

    func setAdvancedWrite(_ enabled: Bool) {
        guard enabled else {
            advancedWriteEnabled = false
            pushSnapshot()
            return
        }
        guard !advancedWriteEnabled else { return }
        riskPrompt = RiskPrompt(
            seconds: 3,
            title: "开启参数写入",
            message: "开启后工具可以向仪表盘和计量模块写入参数。每次写入前仍会重新读取、保存原参数并做实测电压交叉校验；备份不保证能够恢复。",
            confirmTitle: "理解并开启",
            onConfirm: { [weak self] in
                guard let self else { return }
                self.advancedWriteEnabled = true
                self.pushSnapshot()
            })
    }

    func requestWrite(_ request: WriteRequest) {
        guard let vehicle = selectedVehicle, lastRead != nil, !isBusy else {
            writeFailure("车辆数据尚未读取完成，请重新连接后再试。")
            return
        }
        guard advancedWriteEnabled else {
            writeFailure("写入功能默认关闭。请到「设置 → 写入安全」打开开关后再操作。")
            return
        }
        if let reason = WriteSessionGuard.shared.blockReason() {
            writeFailure(reason)
            return
        }
        lastAttemptedWrite = request
        preferredWriteType = request.type

        if request.type == "dashboard" {
            guard dashboardWriteAllowed(lastRead) else {
                writeFailure(DashboardWritePolicy.blockedMessage)
                return
            }
            guard DisVoltageConfig.nominalVoltage(lastReadDisConfigRaw) > 0 else {
                writeFailure("仪表电压配置没有读取到，请重新连接车辆。")
                return
            }
            let target: Int
            do {
                target = try DisVoltageConfig.target(currentRaw: lastReadDisConfigRaw,
                                                     voltage: request.voltage)
            } catch {
                writeFailure(error.localizedDescription)
                return
            }
            if target == lastReadDisConfigRaw {
                writeFailure("仪表已经是所选电压档位，本次没有发送写入。")
                return
            }
            if DisVoltageConfig.requiresExtraWarning(currentRaw: lastReadDisConfigRaw,
                                                     targetRaw: target) {
                pendingUnverifiedVoltage = request.voltage
                riskPrompt = RiskPrompt(
                    seconds: 3,
                    title: "这组仪表电压编码尚无实车验证",
                    message: "写入可能失败，也可能导致车辆数据显示异常。请确认可恢复原配置后再继续。",
                    confirmTitle: "仍要尝试写入",
                    onConfirm: { [weak self] in
                        guard let self else { return }
                        self.allowUnverifiedDisWrite = true
                        self.beginPrecheck(request)
                    })
                return
            }
            beginPrecheck(request)
            return
        }

        let requestedMilliAh = Int((request.capacity * 1000).rounded())
        let currentIndex = lastReadProfile < 0 ? -1 : (lastReadProfile >> 4) & 0xF
        var index = -1
        if currentIndex >= 0,
           BfgProfileCatalog.expectedCore((currentIndex << 4) | BfgProfileCatalog.voltageCode(request.voltage)) == requestedMilliAh {
            index = currentIndex
        }
        for candidate in 0...0xF where index < 0 {
            if BfgProfileCatalog.expectedCore((candidate << 4) | BfgProfileCatalog.voltageCode(request.voltage)) == requestedMilliAh {
                index = candidate
                break
            }
        }
        guard index >= 0, lastReadWriteSupported else {
            writeFailure("所选容量未适配或原参数备份未完成，请重新读取车辆数据。")
            return
        }
        beginPrecheck(request, profileIndex: index)
    }

    /// Re-reads and validates the vehicle before any write is allowed, exactly
    /// like the reference implementation's "precheck" stage.
    func beginPrecheck(_ request: WriteRequest, profileIndex: Int = -1) {
        guard let vehicle = selectedVehicle else { return }
        pendingPrewrite = request
        pendingPrewriteProfileIndex = profileIndex
        precheckExpectedDisRaw = lastReadDisConfigRaw
        go("write-progress")
        push(["writeStage": "precheck",
              "writeType": request.type,
              "voltage": request.voltage,
              "capacity": request.capacity])
        start(vehicle: vehicle, operation: .compareRead, target: 0,
              expectedDisConfig: -1, allowUnverified: false)
    }

    func proceedToWrite(request: WriteRequest, after result: BfgResult) {
        guard let vehicle = selectedVehicle else {
            writeFailure("车辆信息已丢失，请重新选择车辆。")
            return
        }
        guard !result.degradedReadback else {
            writeFailure("本次读取有关键数据超时（仪表配置/能量参数），数据不完整、链路也不稳定，已取消写入。请靠近车辆、关闭其他蓝牙应用后重新读取。")
            return
        }
        let configuredDashboard = DisVoltageConfig.nominalVoltage(result.disConfigRaw)
        let verdict = PackVoltageGuard.evaluate(
            targetVoltage: request.voltage,
            measuredMilliVolts: result.disVrlaVoltageRaw,
            derivedNominal: result.dashboardVoltageReading.nominalVoltage,
            dashboardNominal: configuredDashboard > 0 ? configuredDashboard : result.dashboardVoltageReading.nominalVoltage,
            meterNominal: BfgProfileCatalog.nominalVoltage(result.beforeProfile))
        guard verdict.allowed else {
            writeFailure(verdict.reason)
            return
        }
        if FirmwareFingerprint.changed(result, serial: vehicle.serial) {
            FirmwareFingerprint.store(result, serial: vehicle.serial)
            writeFailure("检测到四项固件组合与上次读取不同（可能更换过仪表、计量模块或升级过固件）。已取消本次写入，请重新读取核对当前参数后再决定。")
            return
        }
        if request.type == "dashboard" {
            guard precheckExpectedDisRaw < 0 || result.disConfigRaw == precheckExpectedDisRaw else {
                writeFailure("写入前发现仪表配置已变化，本次没有发送写入指令。请重新核对当前参数后再试。")
                return
            }
            guard result.disConfigRaw >= 0,
                  DisVoltageConfig.nominalVoltage(result.disConfigRaw) > 0,
                  dashboardWriteAllowed(result) else {
                writeFailure("写入前未能完整读取并保存原参数，本次没有发送写入指令。请保持车辆开机后重试。")
                return
            }
            store.saveDisConfigBackup(serial: vehicle.serial, raw: result.disConfigRaw)
            lastRead = result
            lastReadProfile = result.beforeProfile
            lastReadDisConfigRaw = result.disConfigRaw
            lastReadWriteSupported = result.writeSupported
            pushSnapshot()
            promptDashboardRisk(vehicle: vehicle, result: result, request: request)
            return
        }

        let index = pendingPrewriteProfileIndex
        guard index >= 0,
              result.beforeProfile >= 0,
              result.displayBeforeCapacity() > 0,
              result.writeSupported else {
            writeFailure("写入前未能完整读取并保存原参数，本次没有发送写入指令。请保持车辆开机后重试。")
            return
        }
        store.savePrewriteBackup(serial: vehicle.serial,
                                 profile: result.beforeProfile,
                                 capacity: result.displayBeforeCapacity())
        lastRead = result
        lastReadProfile = result.beforeProfile
        lastReadDisConfigRaw = result.disConfigRaw
        lastReadWriteSupported = result.writeSupported
        pushSnapshot()
        promptMeterRisk(vehicle: vehicle, request: request, profileIndex: index,
                        changesVoltage: verdict.changesVoltage)
    }

    func promptDashboardRisk(vehicle: Vehicle, result: BfgResult, request: WriteRequest) {
        riskPrompt = RiskPrompt(
            seconds: TimedRiskGate.dashboardSeconds,
            title: "仪表盘写入 · 持久配置 · 高风险",
            message: "仪表盘电压配置可能在断电后持续生效，已有计量模块损坏案例。原参数已重新读取并备份，写入后会自动回读确认。备份不保证能够恢复。",
            confirmTitle: "我已阅读并理解，继续写入",
            onConfirm: { [weak self] in
                guard let self else { return }
                self.push(["writeStage": "writing"])
                self.start(vehicle: vehicle,
                           operation: .writeDisVoltage,
                           target: request.voltage,
                           expectedDisConfig: result.disConfigRaw,
                           allowUnverified: self.allowUnverifiedDisWrite)
            })
    }

    func promptMeterRisk(vehicle: Vehicle, request: WriteRequest, profileIndex: Int,
                         changesVoltage: Bool) {
        let profile = (profileIndex << 4) | BfgProfileCatalog.voltageCode(request.voltage)
        riskPrompt = RiskPrompt(
            seconds: changesVoltage ? TimedRiskGate.dashboardSeconds : TimedRiskGate.meterSeconds,
            title: changesVoltage ? "跨电压等级写入 · 高风险" : "计量模块临时写入",
            message: changesVoltage
                ? "本次会同时改变电压档位（不是只改容量）。电压与电池实际配置不符会导致电量与保护逻辑全部失准。原参数已重新读取并备份，写入后会自动回读确认；备份不保证能够恢复。"
                : "计量模块电压与容量为临时生效，断电重启后可能恢复。原参数已重新读取并备份，写入后会自动回读确认。",
            confirmTitle: changesVoltage ? "我已核对电池标签，仍要写入" : "确认写入",
            onConfirm: { [weak self] in
                guard let self else { return }
                self.push(["writeStage": "writing"])
                self.start(vehicle: vehicle,
                           operation: .writeProfile,
                           target: profile,
                           expectedDisConfig: -1,
                           allowUnverified: false)
            })
    }

    func restoreFromBackup(_ backup: BackupSnapshot, label: String) {
        guard let vehicle = selectedVehicle else { return }
        guard backup.valid else {
            push(["modal": "restore-unavailable", "errorMessage": "没有可用的\(label)备份。"])
            return
        }
        guard !WriteAccessPolicy.isReadOnlySerial(vehicle.serial) else {
            push(["modal": "restore-unavailable", "errorMessage": "该车辆仅支持读取，不会发送写入指令。"])
            return
        }
        riskPrompt = RiskPrompt(
            seconds: 3,
            title: "恢复\(label)",
            message: "将写入 \(voltageName(backup.profile)) · \(formatCapacityShort(backup.capacity))。写入前会重新读取并核对当前车辆，恢复后自动回读确认。",
            confirmTitle: "确认恢复",
            onConfirm: { [weak self] in
                guard let self else { return }
                self.restoringBackup = true
                let voltage = BfgProfileCatalog.nominalVoltage(backup.profile)
                self.beginPrecheck(WriteRequest(type: "meter",
                                                voltage: voltage > 0 ? voltage : 60,
                                                capacity: Double(backup.capacity) / 1000.0),
                                   profileIndex: (backup.profile >> 4) & 0xF)
            })
    }

    func beginPostWriteCheck() {
        guard let vehicle = selectedVehicle else { return }
        pendingPostWriteVerification = true
        postWriteCheckAttempts = 0
        go("post-write-check")
        start(vehicle: vehicle, operation: .compareRead, target: 0,
              expectedDisConfig: -1, allowUnverified: false)
    }

    func writeFailure(_ message: String, record: Bool = true) {
        if record, lastAttemptedWrite != nil {
            recordBlocked(message, request: lastAttemptedWrite)
        }
        var payload: [String: Any] = ["result": "failure",
                                      "errorMessage": message,
                                      "screen": "review",
                                      "modal": "write-failure"]
        if let request = lastAttemptedWrite {
            payload["writeType"] = request.type
            payload["voltage"] = request.voltage
            if request.capacity > 0 { payload["capacity"] = request.capacity }
        }
        push(payload)
    }

    // MARK: - Diagnostics and maintenance

    func exportWriteHistory() {
        guard let serial = selectedVehicle?.serial, !serial.isEmpty else {
            notice = Notice(title: "没有可导出的记录", message: "请先在车辆管理中选择一台车辆。")
            return
        }
        let urls = WriteHistoryStore.shared.export(serial: serial)
        guard !urls.isEmpty else {
            notice = Notice(title: "暂无写入历史", message: "这台车还没有写入或被拦截的记录。")
            return
        }
        shareItems = urls
    }

    /// Refusals are recorded too: "why can't I write" is the question people ask later.
    func recordBlocked(_ reason: String, request: WriteRequest? = nil, kind: String = "blocked") {
        let read = lastRead
        let serial = selectedVehicle?.serial ?? ""
        let record = WriteRecord(
            time: Date().timeIntervalSince1970,
            serial: serial,
            kind: kind,
            targetType: request?.type ?? "-",
            targetVoltage: request?.voltage ?? 0,
            targetCapacityAh: request?.capacity ?? 0,
            beforeProfile: read?.beforeProfile ?? -1,
            beforeCapacityMah: read?.displayBeforeCapacity() ?? -1,
            afterProfile: -1,
            afterCapacityMah: -1,
            disConfigBefore: lastReadDisConfigRaw,
            disConfigAfter: -1,
            measuredMilliVolts: read?.disVrlaVoltageRaw ?? -1,
            firmware: read.map { FirmwareFingerprint.signature($0) } ?? "----",
            verified: false,
            note: reason)
        WriteHistoryStore.shared.append(record)
    }

    func recordWriteAttempt(_ result: BfgResult, message: String) {
        let verified: Bool
        if result.operation == .writeDisVoltage {
            verified = result.writeCommandSent && result.disConfigReadbackVerified
        } else {
            verified = result.profileReadbackVerified || result.afterProfile == result.requestedProfile
        }
        let record = WriteRecord(
            time: Date().timeIntervalSince1970,
            serial: selectedVehicle?.serial ?? "",
            kind: "write",
            targetType: result.operation == .writeDisVoltage ? "dashboard" : "meter",
            targetVoltage: result.operation == .writeDisVoltage
                ? result.requestedDashboardVoltage
                : BfgProfileCatalog.nominalVoltage(result.requestedProfile),
            targetCapacityAh: Double(BfgProfileCatalog.expectedCore(result.requestedProfile)) / 1000.0,
            beforeProfile: result.beforeProfile,
            beforeCapacityMah: result.displayBeforeCapacity(),
            afterProfile: result.afterProfile,
            afterCapacityMah: result.displayAfterCapacity(),
            disConfigBefore: result.disConfigRaw,
            disConfigAfter: result.disConfigAfterRaw,
            measuredMilliVolts: result.disVrlaVoltageRaw,
            firmware: FirmwareFingerprint.signature(result),
            verified: verified,
            note: message)
        WriteHistoryStore.shared.append(record)
    }

    func exportDiagnostics() {
        guard let url = DiagnosticRecorder.shared.flush() else {
            notice = Notice(title: "导出失败", message: "诊断文件写入失败，请稍后重试。")
            return
        }
        shareItems = [url]
    }

    func confirmClearData() {
        riskPrompt = RiskPrompt(seconds: 0,
                                title: "清除配对与备份数据",
                                message: "将清除本机保存的车辆列表和参数备份。当前配对凭据本来就只在本次运行期间有效。",
                                confirmTitle: "清除",
                                onConfirm: { [weak self] in
            guard let self else { return }
            self.store.clearAll()
            self.selectedIndex = -1
            self.lastRead = nil
            self.pushSnapshot()
            self.go("home")
        })
    }

    // MARK: - Formatting

    func backupDescription(_ backup: BackupSnapshot) -> String {
        guard backup.valid else { return "未保存" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return voltageName(backup.profile) + " · " + formatCapacityShort(backup.capacity)
            + "（" + formatter.string(from: backup.time) + "）"
    }

    func formatNominalVoltage(_ value: Int) -> String { value > 0 ? "\(value)V" : "--V" }

    func formatBatteryVoltage(_ raw: Int) -> String {
        guard raw >= 0 else { return "--V" }
        let volts = Double(raw) / 100.0
        if raw % 100 == 0 { return String(format: "%.0fV", volts) }
        if raw % 10 == 0 { return String(format: "%.1fV", volts) }
        return String(format: "%.2fV", volts)
    }

    func formatCapacityShort(_ capacityMah: Int) -> String {
        guard capacityMah >= 0 else { return "未知" }
        let ah = Double(capacityMah) / 1000.0
        return capacityMah % 1000 == 0 ? String(format: "%.0fAh", ah) : String(format: "%.1fAh", ah)
    }

    func formatFwVersion(_ raw: Int) -> String {
        guard raw >= 0 else { return "未读取到" }
        return "\((raw >> 8) & 0x0F).\((raw >> 4) & 0x0F).\(raw & 0x0F)"
    }

    func voltageName(_ profile: Int) -> String {
        switch profile & 0x0F {
        case 0: return "72V"
        case 1: return "60V"
        case 2: return "48V"
        default: return "Unknown"
        }
    }

    func dashboardWriteAllowed(_ read: BfgResult?) -> Bool {
        guard let read else { return false }
        return DashboardWritePolicy.allows(dashboard: read.disDashboardVersionRaw,
                                           colorDisplay: read.colorDisplayVersionRaw,
                                           centre: read.centreControllerVersionRaw,
                                           meter: read.disBfgVersionRaw)
    }
}
