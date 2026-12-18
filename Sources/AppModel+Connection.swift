import Foundation
import SwiftUI
import CoreBluetooth

extension AppModel {
    // MARK: - 扫描与连接

    func acceptDisclaimer() {
        UserDefaults.standard.set(true, forKey: disclaimerKey)
        showDisclaimer = false
    }

    func startScan(unfiltered: Bool = false) {
        guard !scanning else { return }
        scanning = true
        hits = []
        status = unfiltered ? "无过滤扫描中…" : "扫描中，请让车辆仪表保持通电…"
        client.startScan(unfiltered: unfiltered)
    }

    func showScanner() {
        showScanSheet = true
    }

    func reconnectLast() {
        guard let id = lastDeviceID, !lastDeviceName.isEmpty else {
            alert = AlertState(title: "没有可重连的设备", message: "先扫描连接一次，之后就可以绕过扫描直连。")
            return
        }
        showScanSheet = false
        connectedDeviceID = id
        deviceTitle = VehicleModelCatalog.displayName(lastDeviceName) ?? lastDeviceName
        deviceMeta = "\(lastDeviceName) · 正在直连"
        status = "正在直连上次的设备…"
        appendLog("[BLE] 直连 \(lastDeviceName) (\(id.uuidString.prefix(8)))")
        client.connectKnown(id: id, name: lastDeviceName)
    }

    func connect(_ hit: ScanHit) {
        showScanSheet = false
        connectedDeviceID = hit.id
        let override = nameOverride.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let target = override.isEmpty ? hit : ScanHit(
            id: hit.id,
            peripheral: hit.peripheral,
            name: override,
            rssi: hit.rssi,
            manufacturerIds: hit.manufacturerIds
        )
        lastDeviceID = hit.id
        lastDeviceName = hit.name
        UserDefaults.standard.set(hit.id.uuidString, forKey: "ninebot.lastDeviceID")
        UserDefaults.standard.set(hit.name, forKey: "ninebot.lastDeviceName")
        deviceTitle = VehicleModelCatalog.displayName(target.name) ?? (target.name.isEmpty ? "Ninebot 车辆" : target.name)
        deviceMeta = "\(target.name) · 正在连接"
        status = "正在连接…"
        appendLog("[BLE] 连接 \(target.name) (\(target.shortIdentifier))")
        client.connect(target)
    }

    /// 离开仪表调试页时调用：停掉扫描，避免后台继续占着 BLE
    func stopScanIfNeeded() {
        if scanning {
            client.stopScan()
            scanning = false
        }
        showScanSheet = false
    }

    func disconnect() {
        stopKeepAlive()
        client.disconnect()
        connected = false
        authenticated = false
        lightingFirmwareReady = nil
        identity = nil
        hasSavedKey = false
        deviceTitle = "未连接"
        deviceMeta = "点击「扫描车辆」查找附近的九号仪表"
        status = "已断开"
    }

    func handleIdentity(_ identity: VehicleIdentity) {
        self.identity = identity
        connected = true
        hasSavedKey = connectedDeviceID.flatMap { keyStore.load(for: $0) } != nil
        deviceMeta = "\(identity.serial) · \(identity.savedKey ? "车辆已保存密钥" : "车辆未保存密钥")"
        if let model = VehicleModelCatalog.displayName(identity.serial) {
            deviceTitle = model
        }
        autoSelectProfile(for: identity.serial)
        appendLog("[ID] SN=\(identity.serial) savedKey=\(identity.savedKey) auth=\(Hex.string(Data(identity.authParameter)))")
        status = identity.savedKey ? "已读取车辆身份，可使用已保存密钥登录" : "已读取车辆身份，需要临时配对"
        // 不自动登录：车端可能已换密钥，自动发 0x5D 会占住请求槽，
        // 还会把连接拖到车端主动断开，导致来不及配对。
    }

    /// 手动切换车型方案（安卓风界面使用）
    func selectProfile(_ value: FirmwareProfile) {
        guard value != profile else { return }
        profile = value
        persistProfile()
        verifyProfile()
        appendLog("[MODEL] 手动切换方案：\(value.rawValue)")
    }

    func autoSelectProfile(for serial: String) {
        let code = String(serial.prefix(4)).uppercased()
        let target: FirmwareProfile?
        switch code {
        case "0WDA": target = .mzmix2024
        case "4LDA", "4LDB": target = .mz3_30
        case "36DC": target = .fz330
        case "0MDA": target = .cz90
        case "36DB": target = .fz3_110
        case "2VDA": target = .mmax110mk2
        case "2PDE": target = .mzmix25
        case "1RDA", "1RDF": target = .mmax2
        case "0KDK": target = .f2z110
        default: target = nil
        }
        if let target, target != profile {
            profile = target
            persistProfile()
            appendLog("[MODEL] 根据 SN 前缀 \(code) 自动切换方案：\(target.rawValue)")
        }
    }

    // MARK: - 认证

    func loginWithSavedKey() {
        guard let identity, let device = connectedDeviceID else { return }
        guard connected else {
            alert = AlertState(title: "连接已断开", message: "请重新连接车辆后再认证。")
            return
        }
        client.cancelPendingRequest()
        guard let key = keyStore.load(for: device) else {
            alert = AlertState(title: "没有本机密钥", message: "这台手机没有保存该车辆的 BLE 密钥，请先执行临时配对。")
            return
        }
        status = "正在使用本机保存的密钥认证…"
        Task {
            do {
                try await client.login(key: key)
                if let device = connectedDeviceID { keyStore.touch(for: device) }
                refreshSavedKeys()
                authenticated = true
                status = "认证成功，可以执行固件操作"
                appendLog("[AUTH] 使用本机密钥完成认证")
                probeLightingFirmware()
            } catch {
                authenticated = false
                status = error.localizedDescription
                appendLog("[AUTH] 失败：\(error.localizedDescription)")
                alert = AlertState(
                    title: "认证失败",
                    message: error.localizedDescription + "\n\n如果反复失败：点「删除本机密钥」，再点「临时配对」，60 秒内按车上的按键。"
                )
            }
        }
    }

    func pair() {
        guard identity != nil, !busy else { return }
        confirm = ConfirmState(
            title: "确认临时配对",
            message: "配对会更新车辆保存的 BLE 密钥，需要在 60 秒内按下车辆按键确认。成功后密钥保存在本机 Keychain。",
            confirmLabel: "开始配对",
            destructive: false,
            onConfirm: { [weak self] in self?.executePairing() }
        )
    }

    func executePairing() {
        guard let device = connectedDeviceID, let identity else { return }
        busy = true
        status = "正在准备临时配对…"
        Task {
            UIApplication.shared.isIdleTimerDisabled = true
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            defer {
                busy = false
                UIApplication.shared.isIdleTimerDisabled = false
            }
            do {
                let key = try await client.pair()
                keyStore.save(key, name: deviceTitle, serial: identity.serial, for: device)
                refreshSavedKeys()
                hasSavedKey = true
                authenticated = true
                status = "配对成功，密钥已保存到 Keychain"
                appendLog("[PAIR] 临时配对成功，密钥已写入 Keychain")
                alert = AlertState(title: "配对成功", message: "车辆密钥已保存。下次连接会自动使用本机密钥认证。")
            } catch {
                status = error.localizedDescription
                appendLog("[PAIR] 失败：\(error.localizedDescription)")
                alert = AlertState(title: "配对失败", message: error.localizedDescription)
            }
        }
    }

    func forgetKey() {
        guard let device = connectedDeviceID else { return }
        keyStore.delete(for: device)
        hasSavedKey = false
        refreshSavedKeys()
        appendLog("[KEY] 已删除本机保存的配对密钥")
    }

    func refreshSavedKeys() {
        savedKeys = keyStore.all()
    }

    func deleteSavedKey(_ key: SavedKey) {
        keyStore.delete(for: key.id)
        if key.id == connectedDeviceID { hasSavedKey = false }
        refreshSavedKeys()
    }

    func deleteAllSavedKeys() {
        keyStore.deleteAll()
        hasSavedKey = false
        refreshSavedKeys()
    }

}
