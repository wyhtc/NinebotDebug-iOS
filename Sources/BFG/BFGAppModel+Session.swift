import Foundation
import SwiftUI

extension BFGAppModel: BfgSessionDelegate {
    func sessionStatus(_ text: String) {
        DiagnosticRecorder.shared.record("STATUS", text)
        let short = text.count > 90 ? String(text.prefix(90)) : text
        push(["busyMessage": short])
    }

    func sessionLog(_ text: String) {
        DiagnosticRecorder.shared.record("BLE", text)
    }

    func sessionFailed(_ message: String) {
        DiagnosticRecorder.shared.record("ERROR", message)
        let finishedOperation = activeOperation
        activeOperation = nil
        client = nil
        if suppressNextFailure {
            suppressNextFailure = false
            return
        }

        if pendingPrewrite != nil && finishedOperation == .compareRead {
            pendingPrewrite = nil
            writeFailure("写入前读取或备份失败，本次没有发送写入指令。请检查车辆连接后重试。")
            return
        }
        if finishedOperation == .registerScan {
            push(["modal": "scan-unavailable",
                  "errorMessage": "只读扫描中断。已收到的寄存器数据仍可导出诊断文件。",
                  "screen": "scan-result"])
            return
        }
        let postWriteCheckFailed = pendingPostWriteVerification && finishedOperation == .compareRead
        if postWriteCheckFailed { pendingPostWriteVerification = false }
        let retryReadFailed = pendingRetryWrite != nil && finishedOperation == .compareRead
        if retryReadFailed { pendingRetryWrite = nil }

        let uncertain = message.contains("暂时无法完成回读确认")
            || message.contains("这不代表写入失败")
            || message.contains("仪表写入指令已发送")
        let disWrite = finishedOperation == .writeDisVoltage
        let writeOperation = finishedOperation == .writeProfile || disWrite
        let writeWasSent = writeOperation && uncertain

        var advice: String
        if writeWasSent {
            advice = disWrite
                ? "仪表写入已发送，但未能确认结果。请重新连接读取仪表电压配置；确认前不要重复写入。"
                : "写入指令已经发送，但本次未能完成回读确认。\n\n请重新连接并读取当前参数：\n• 显示目标容量：写入已经生效\n• 仍显示原容量：可再次尝试写入\n\n确认当前参数前，请勿连续重复写入。"
        } else if writeOperation {
            advice = disWrite ? "仪表配置写入未确认。请重新连接读取当前配置。"
                : "本次临时写入没有完成，请保持车辆开启并靠近手机后重试。"
        } else {
            advice = "车辆数据读取未完成，请保持车辆开启并靠近手机后重新连接。"
        }

        if postWriteCheckFailed {
            push(["modal": "verification-incomplete",
                  "errorMessage": "写入后的第一次回读已确认，但等待后的二次核对未完成。请保持车辆开机，重新读取当前参数；确认前不要重复写入。",
                  "screen": "review"])
        } else if retryReadFailed {
            writeFailure("再次写入前重新读取车辆失败。请保持车辆开机并靠近手机，然后重试；本次没有发送新的写入指令。")
        } else if writeOperation {
            recordBlocked(advice, request: lastAttemptedWrite, kind: "write")
            writeFailure(advice, record: false)
        } else {
            push(["errorMessage": advice,
                  "busyMessage": "连接未完成",
                  "screen": "connect-ready"])
        }
    }

    func sessionFinished(_ result: BfgResult, message: String) {
        DiagnosticRecorder.shared.appendResult(result)
        let finishedOperation = activeOperation
        activeOperation = nil
        client = nil

        if result.operation == .registerScan {
            push(["screen": "scan-result",
                  "scanModule": result.registerScanModule == 0x01 ? "仪表盘" : "计量模块",
                  "scanReplies": result.registerScanReplies,
                  "scanTimeouts": result.registerScanTimeouts,
                  "errorMessage": ""])
            return
        }

        // 1. Pre-write read: verify and back up, then send the write.
        if let request = pendingPrewrite,
           result.operation == .readOnly || result.operation == .compareRead {
            pendingPrewrite = nil
            proceedToWrite(request: request, after: result)
            return
        }

        // 2. Post-write二次核对.
        if pendingPostWriteVerification && result.operation == .compareRead {
            handlePostWriteCheck(result)
            return
        }

        // 3. Retry: re-read succeeded, re-open the confirm dialog.
        if let retry = pendingRetryWrite, result.operation == .compareRead {
            pendingRetryWrite = nil
            lastRead = result
            lastReadProfile = result.beforeProfile
            lastReadDisConfigRaw = result.disConfigRaw
            lastReadWriteSupported = result.writeSupported
            pushSnapshot()
            push(["screen": "write",
                  "modal": "write-confirm",
                  "result": NSNull(),
                  "errorMessage": "",
                  "writeType": retry.type,
                  "voltage": retry.voltage,
                  "capacity": retry.capacity])
            _ = message
            return
        }

        // 4. Normal result.
        lastRead = result
        lastReadProfile = result.operation == .writeProfile ? result.afterProfile : result.beforeProfile
        lastReadDisConfigRaw = result.operation == .writeDisVoltage && result.disConfigReadbackVerified
            ? result.disConfigAfterRaw : result.disConfigRaw
        if result.operation == .readOnly || result.operation == .compareRead {
            lastReadWriteSupported = result.writeSupported
            preferredWriteType = (result.writeSupported || !dashboardWriteAllowed(result)) ? "meter" : "dashboard"
        }

        if (result.operation == .writeProfile || result.operation == .writeDisVoltage)
            && result.writeCommandSent {
            recordWriteAttempt(result, message: message)
        }

        if let vehicle = selectedVehicle {
            store.saveDisConfigBackup(serial: vehicle.serial, raw: result.disConfigRaw)
            if !store.firstBackup(vehicle.serial).valid {
                store.saveSafetyBackup(serial: vehicle.serial,
                                       profile: result.beforeProfile,
                                       capacity: result.displayBeforeCapacity())
            }
            FirmwareFingerprint.store(result, serial: vehicle.serial)
        }

        pushSnapshot()

        switch result.operation {
        case .readOnly, .compareRead:
            go("review")
            let advisory = WriteAccessPolicy.isReadOnlySerial(selectedVehicle?.serial)
                ? "该车辆序列号以 N 开头，本工具仅提供只读数据。读取结果仅供参考，请以车辆和官方检测结果为准。"
                : "车辆数据读取完成。电压、容量和固件识别结果仅供参考；请核对车辆实际配置，不能仅凭本页读数判断电池或车辆状态。"
            push(["modal": "read-advisory", "errorMessage": advisory, "screen": "review"])
            pendingWriteAfterRead = false

        case .writeDisVoltage:
            if result.writeCommandSent { WriteSessionGuard.shared.recordWrite() }
            let confirmed = result.writeCommandSent && result.disConfigReadbackVerified
            if confirmed {
                pendingPostWriteVerification = true
                postWriteExpectedProfile = -1
                postWriteExpectedDisRaw = result.disConfigTargetRaw
                postWriteCheckAttempts = 0
                go("post-write-check")
                schedulePostWriteRead(vehicle: selectedVehicle, delay: 5)
            } else if result.disConfigReadbackVerified {
                // Already at the requested level; nothing was written.
                push(["result": "success",
                      "screen": "review",
                      "modal": "write-success",
                      "errorMessage": "仪表已是所选电压档位，无需写入。"])
            } else {
                writeFailure("仪表写入结果没有得到确认。请先重新读取车辆数据，再决定是否尝试写入。", record: false)
            }

        case .writeProfile:
            if result.writeCommandSent { WriteSessionGuard.shared.recordWrite() }
            let verified = result.profileReadbackVerified || result.afterProfile == result.requestedProfile
            if verified {
                if let vehicle = selectedVehicle {
                    store.saveLastConfirmed(serial: vehicle.serial, profile: result.requestedProfile)
                }
                pendingPostWriteVerification = true
                postWriteExpectedProfile = result.requestedProfile
                postWriteExpectedDisRaw = -1
                postWriteCheckAttempts = 0
                go("post-write-check")
                schedulePostWriteRead(vehicle: selectedVehicle, delay: 5)
            } else {
                writeFailure("写入结果没有得到确认。请先重新读取车辆数据，再决定是否尝试写入。", record: false)
            }

        case .pairAndRead:
            go("review")
            push(["modal": "read-advisory",
                  "errorMessage": "配对已完成，凭据仅在本次运行期间有效；彻底结束应用后需要重新配对。",
                  "screen": "review"])

        case .registerScan:
            break
        }
        restoringBackup = false
    }

    // MARK: - Post-write verification

    func schedulePostWriteRead(vehicle: Vehicle?, delay: TimeInterval) {
        guard let vehicle else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.pendingPostWriteVerification, !self.isBusy else { return }
            self.start(vehicle: vehicle, operation: .compareRead, target: 0,
                       expectedDisConfig: -1, allowUnverified: false)
        }
    }

    func handlePostWriteCheck(_ result: BfgResult) {
        lastRead = result
        lastReadProfile = result.beforeProfile
        lastReadDisConfigRaw = result.disConfigRaw
        lastReadWriteSupported = result.writeSupported
        pushSnapshot()

        postWriteCheckAttempts += 1
        let matches = PostWriteCheckPolicy.targetMatches(actualProfile: result.beforeProfile,
                                                         expectedProfile: postWriteExpectedProfile,
                                                         actualDisRaw: result.disConfigRaw,
                                                         expectedDisRaw: postWriteExpectedDisRaw)
        let capacityPending = PostWriteCheckPolicy.capacityPending(soc: result.displaySoc(),
                                                                   remainingCapacityRaw: result.disRemainingCapacityRaw)
        if PostWriteCheckPolicy.shouldRetry(readsCompleted: postWriteCheckAttempts,
                                            targetMatches: matches,
                                            capacityPending: capacityPending) {
            go("post-write-check")
            schedulePostWriteRead(vehicle: selectedVehicle, delay: 3)
            return
        }

        pendingPostWriteVerification = false
        if !matches {
            writeFailure("二次核对后，车辆返回的档位仍与目标不一致。本次写入未确认成功；请核对当前参数后再尝试。")
            return
        }
        if let vehicle = selectedVehicle, postWriteExpectedProfile >= 0 {
            store.saveLastConfirmed(serial: vehicle.serial, profile: postWriteExpectedProfile)
        }
        pushSnapshot()
        push(["result": "success",
              "screen": "review",
              "modal": "write-success",
              "errorMessage": capacityPending
                ? "目标档位已回读确认。剩余容量暂未更新，请稍后重新读取。恢复原参数请到“设置 → 参数备份与恢复”。"
                : "二次核对完成，车辆已返回目标档位和最新剩余容量。恢复原参数请到“设置 → 参数备份与恢复”。"])
    }
}
