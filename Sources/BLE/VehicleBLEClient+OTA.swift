import Foundation
import CoreBluetooth

extension VehicleBLEClient {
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

}
