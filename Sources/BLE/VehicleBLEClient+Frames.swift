import Foundation
import CoreBluetooth

extension VehicleBLEClient {
    // MARK: - 帧

    func sendBoardIapAndWait(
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

    static func isMatchingIapAck(_ frame: Data, minimumAckIndex: Int) -> Bool {
        if minimumAckIndex < 0 || frame.u8(6) != 0 { return true }
        if frame.count < 11 { return true }
        return frame.u32le(7) >= UInt32(minimumAckIndex)
    }

    static func requireIapSuccess(_ response: Data, stage: String) throws {
        guard response.count >= 7 else { throw BLEError.message("\(stage) 应答过短") }
        let status = response.u8(6)
        guard status == 0 else { throw BLEError.message("\(stage) 被设备拒绝，status=\(status)") }
    }

    static func iapPayload(_ response: Data) -> Data {
        response.count <= 7 ? Data() : response.slice(7, response.count)
    }

    static func buildBoardPlainFrame(board: Int, command: Int, index: Int, data: Data) -> Data {
        Data([0x5A, 0xA5, UInt8(data.count & 0xFF), UInt8(protocolBtId),
              UInt8(board & 0xFF), UInt8(command & 0xFF), UInt8(index & 0xFF)]) + data
    }

    func sendInitial(_ plain: Data) throws {
        guard let encryption else { throw BLEError.message("Encryption2 尚未初始化") }
        enqueueWrite(try encryption.encryptInitial(plain))
    }

    func sendEncryptedNoWait(_ plain: Data) throws {
        let value = try nextCounter()
        try sendEncrypted(counter: value, plain: plain)
    }

    func sendEncryptedRequest(_ plain: Data) throws {
        let value = try nextCounter()
        try sendEncrypted(counter: value, plain: plain)
    }

    func sendEncrypted(counter value: Int, plain: Data) throws {
        guard let encryption else { throw BLEError.message("Encryption2 会话尚未建立") }
        enqueueWrite(try encryption.encryptFrame(counter: value, plain: plain))
    }

    func nextCounter() throws -> Int {
        guard counter <= 0xFFFF else {
            throw BLEError.message("Encryption2 counter exhausted")
        }
        let value = counter
        counter += 1
        return value
    }

    func performRequest(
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

    func completePending(with result: Result<Data, Error>) {
        guard let request = pending else { return }
        pending = nil
        request.timeout?.cancel()
        request.continuation.resume(with: result)
    }

    func runOnQueue<T>(_ block: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try block()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }

    func enqueueWrite(_ data: Data) {
        if data.count <= 24 { emitLog("TX \(Hex.spaced(data))") }
        writeQueue.append(data)
        pumpWrites()
    }

    func pumpWrites() {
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

    func drainWrites(limit: Int = 6) async {
        while queue.sync(execute: { writeQueue.count }) > limit {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - 回调派发

    func emitStatus(_ text: String) {
        DispatchQueue.main.async { self.onStatus?(text) }
    }

    func emitLog(_ text: String) {
        DispatchQueue.main.async { self.onLog?(text) }
    }

    func fail(_ message: String) {
        emitStatus(message)
        teardown(reason: message)
    }
}
