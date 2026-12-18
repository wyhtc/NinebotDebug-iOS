import Foundation
import CoreBluetooth

extension VehicleBLEClient {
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

    func encryptedBoardFrame(index: Int, data: Data) throws -> Data {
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

    func writeWithResponse(_ data: Data, label: String) async throws {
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

    static let mz3SpeedReg = 0xFE
    static let mz3UnlockMagic = 0x5A01
    static let mz3LockMagic = 0x5A00

    func mz3BoardFrame(command: Int, index: Int, payload: [UInt8]) -> Data {
        Data([0x5A, 0xA5, UInt8(payload.count & 0xFF), 0x3E, 0x01, UInt8(command), UInt8(index)] + payload)
    }

    func mz3ReadReply(_ value: Data) -> Bool {
        value.count >= 9
            && value.u8(0) == 0x5A && value.u8(1) == 0xA5
            && value.u8(3) == 0x01 && value.u8(4) == 0x3E
            && value.u8(5) == 0x04 && value.u8(6) == 0xFE
    }

    func mz3WriteAck(_ value: Data) -> Bool {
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

    func exchangeMz3SpeedUnlock(_ target: Bool?) async throws -> Mz3SpeedToggle {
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

}
