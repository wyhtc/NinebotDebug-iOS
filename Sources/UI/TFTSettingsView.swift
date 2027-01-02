import SwiftUI
import PhotosUI
import ImageIO

/// Both panel types advertise the same service. The picker is a reminder
/// for the owner and never selects a firmware or changes a vehicle profile.
struct TFTSettingsView: View {
    @ObservedObject var model: AppModel
    @State private var screen = "D3X（五寸半彩）"
    @State private var tool: Tool?
    private enum Tool: String, Identifiable { case wallpaper = "TFT 蓝牙换图", debug = "调试日志"; var id: String { rawValue } }

    var body: some View {
        CompatNavigationHiddenStack {
            UpForm {
                UpSection {
                    Picker("屏幕型号", selection: $screen) {
                        ForEach(["D3X（五寸半彩）", "D2X（五寸全彩）"], id: \.self) { Text($0) }
                    }
                } footer: {
                    Text("两种屏幕共用蓝牙服务。选择型号不会更改刷机方案。")
                }
                UpSection {
                    Button { tool = .wallpaper } label: { Label(Tool.wallpaper.rawValue, systemImage: "photo") }
                    Button { tool = .debug } label: { Label(Tool.debug.rawValue, systemImage: "waveform.path.ecg") }
                } footer: {
                    Text("请停车后操作。仪表需支持对应功能并手动开启服务。使用系统配对时，请核对仪表信息。")
                }.disabled(!model.isOperationIdle || model.scanning)
            }
            .sheet(item: $tool) { selection in
                TFTServiceView(model: model, title: selection.rawValue, screen: screen, debug: selection == .debug)
            }
        }
    }
}

private struct TFTServiceView: View {
    @ObservedObject var model: AppModel
    let title: String
    let screen: String
    let debug: Bool
    @StateObject private var link = TFTServiceClient()
    @Environment(\.dismiss) private var dismiss
    @State private var watching = false
    @State private var stopping = false
    @State private var snapshot: TFTDebugSnapshot?
    @State private var message = ""
    @State private var events = [String]()

    var body: some View {
        CompatNavigationStack {
            List {
                UpSection {
                    Text(link.status).foregroundStyle(.secondary)
                    if link.connectedID == nil {
                        Button(link.scanning ? "扫描中…" : "扫描仪表") { link.scan() }.disabled(link.scanning)
                        ForEach(link.devices) { item in
                            Button { link.connect(item) } label: {
                                HStack { Text(item.name); Spacer(); Text("\(item.rssi) dBm").foregroundStyle(.secondary) }
                            }
                        }
                    } else {
                        Button("断开仪表", role: .destructive) { link.disconnect() }
                    }
                } header: { Text(screen) } footer: {
                    Text(debug ? "在仪表端开启调试服务后扫描。仅采集本次会话的仪表状态。" : "请在仪表「设置 → 蓝牙换图」打开接收。")
                }
                .disabled(!model.isOperationIdle)
                if debug {
                    UpSection {
                        Button(watching ? (stopping ? "正在停止…" : "停止调试") : "开始调试") {
                            if watching { stopping = true } else { start() }
                        }.disabled(stopping || (!watching && (link.connectedID == nil || !model.isOperationIdle)))
                        if !message.isEmpty { Text(message) }
                        if let s = snapshot {
                            Text("页面 \(s.page) · 原生页 \(s.nativePage) · 选中 \(s.selection) · 队列 \(s.queued)")
                            Text("\(s.speed) km/h　\(s.power) W\n\(s.voltage) V　\(s.current) A")
                            Text("tick \(s.tick) · 序号 \(s.sequence)").foregroundStyle(.secondary)
                        }
                    }
                    if !events.isEmpty {
                        UpSection("最近事件") {
                            Text(events.suffix(20).joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                            Button("复制日志") { UIPasteboard.general.string = events.joined(separator: "\n") }
                        }
                    }
                } else {
                    TFTWallpaperEditor(model: model, link: link, direct: true)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.disabled(!model.isOperationIdle)
                }
            }
        }
        .interactiveDismissDisabled(!model.isOperationIdle)
        .onDisappear { link.disconnect() }
    }

    private func start() {
        guard let id = link.connectedID, model.isOperationIdle, !watching else { return }
        model.extraBusy = true
        watching = true
        stopping = false
        message = "等待仪表确认"
        snapshot = nil
        events.removeAll()
        Task { @MainActor in
            defer { watching = false; stopping = false; model.extraBusy = false }
            let token = UInt32.random(in: .min ... .max)
            @MainActor func send(_ enable: Bool?) async throws -> Data {
                guard link.connectedID == id else { throw BLEError.message("仪表已断开") }
                let r = TFTServiceRequest.debug(enable)
                return try await link.exchange(r.direct(token: token), expectedIndex: r.replyIndex, length: r.responseLength)
            }
            let ok = Data("DBG1OK".utf8)
            do {
                guard try await send(true) == ok else { throw BLEError.message("仪表未允许调试") }
                message = "正在读取"
                while !stopping {
                    try await Task.sleep(nanoseconds: 350_000_000)
                    if stopping { break }
                    let s = try await TFTDebugSnapshot(send(nil))
                    if snapshot?.sequence != s.sequence {
                        let codes = s.events.map { String(format: "%04X", $0) }.joined(separator: " ")
                        events.append("#\(s.sequence) \(s.tick) · \(s.page)/\(s.nativePage) · \(s.speed) km/h · \(s.power) W · \(s.voltage) V · \(s.current) A　\(codes)")
                        if events.count > 200 { events.removeFirst() }
                    }
                    snapshot = s
                }
                guard try await send(false) == ok else { throw BLEError.message("仪表未确认停止调试") }
                message = "调试已停止"
            } catch {
                message = error.localizedDescription
                link.disconnect()
            }
        }
    }
}

struct TFTWallpaperView: View {
    @ObservedObject var model: AppModel
    let link: TFTServiceClient?
    @StateObject private var fallback = TFTServiceClient()
    var body: some View {
        List {
            UpSection { Text("仅适用于已认证的 MZMIX2024 和配套 DIS、TFT 背景版固件。") }
            TFTWallpaperEditor(model: model, link: link ?? fallback, direct: false)
        }
        .navigationBarBackButtonHidden(!model.isOperationIdle)
    }
}

private struct TFTWallpaperEditor: View {
    @ObservedObject var model: AppModel
    @ObservedObject var link: TFTServiceClient
    let direct: Bool
    @State private var picker = false
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @State private var position = CGSize.zero
    @GestureState private var delta = CGSize.zero
    @State private var confirmation = false
    @State private var selectedID: UUID?
    @State private var selectedVehicle: VehicleSession?
    @State private var sending = false
    @State private var interrupted = false
    @State private var percent = 0
    @State private var status = ""
    private var available: Bool { direct ? link.connectedID != nil : model.canUseMzMixControls && model.authenticated }
    private func layout(_ photo: UIImage, _ width: CGFloat, drag: CGSize = .zero) -> CGRect {
        let height = width * 145 / 120
        let scale = max(width / photo.size.width, height / photo.size.height) * zoom
        let w = photo.size.width * scale, h = photo.size.height * scale
        func clamp(_ v: CGFloat, _ size: CGFloat) -> CGFloat { min(0, max(-size, v - size/2)) }
        return CGRect(x: clamp((position.width + drag.width) * width / 240, w - width),
                      y: clamp((position.height + drag.height) * width / 240, h - height), width: w, height: h)
    }

    var body: some View {
        UpSection {
            Button(image == nil ? "选择照片" : "重新选图") { picker = true }
                .disabled(!model.isOperationIdle)
            if let image {
                let rect = layout(image, 240, drag: delta)
                ZStack(alignment: .topLeading) {
                    Color.black
                    Image(uiImage: image).resizable().frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                }
                .frame(width: 240, height: 290).clipped().contentShape(Rectangle())
                .gesture(DragGesture().updating($delta) { value, state, _ in state = value.translation }
                    .onEnded { value in
                        let end = layout(image, 240, drag: value.translation)
                        position = CGSize(width: end.midX - 120, height: end.midY - 145)
                    })
                .frame(maxWidth: .infinity)
                .allowsHitTesting(!sending)
                Slider(value: $zoom, in: 1...5).disabled(sending).accessibilityLabel("照片缩放")
                Button("重置取景") { position = .zero; zoom = 1 }.disabled(sending)
                Button("发送到仪表") {
                    selectedVehicle = model.vehicleSession
                    selectedID = link.connectedID
                    confirmation = true
                }.disabled(!available || !model.isOperationIdle || model.scanning)
            }
            if sending { ProgressView(value: Double(percent), total: 100) }
            if !status.isEmpty { Text(status).font(.footnote) }
        } header: { Text("自定义背景") } footer: {
            Text("拖动图片调整取景。发送将替换随心小窗的自定义图，最终尺寸为 120 × 145 像素。")
        }
        .sheet(isPresented: $picker) {
            TFTPhotoPicker { photo in
                picker = false
                guard let photo else { status = "未能读取图片，请重新选择。"; return }
                image = photo; position = .zero; zoom = 1; status = ""
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            guard sending else { return }
            interrupted = true
            if !direct, let vehicle = selectedVehicle { model.client.stopWallpaperOnBackground(vehicle) }
        }
        .alert("确认替换仪表背景？", isPresented: $confirmation) {
            Button("取消", role: .cancel) { }
            Button("发送") { upload() }
        } message: { Text("请确认目标仪表正确，保持车辆静止，并将应用留在前台。") }
    }

    private func upload() {
        guard let image, model.isOperationIdle, available, !model.scanning,
              (direct ? selectedID == link.connectedID : selectedVehicle == model.vehicleSession)
        else { status = "连接已改变，请重新确认"; return }
        let crop = layout(image, 120)
        let protection = model.batteryProtection
        let owner = selectedVehicle
        let device = selectedID
        model.stopPowerPolling()
        model.extraBusy = true
        interrupted = false
        sending = true
        percent = 0
        status = "检查仪表"
        Task { @MainActor in
            let awake = ScreenAwake()
            defer { awake.release(); sending = false; model.extraBusy = false }
            do {
                let wallpaper = try TFTWallpaper(photo: image, crop: crop)
                if !direct {
                    guard let vehicle = owner else { throw BLEError.message("请先认证车辆") }
                    let reading = try await model.client.readVehicleBattery(for: vehicle.deviceID, expectedConnection: vehicle.generation)
                    _ = try FirmwareWriteBattery.checkedPercentage(reading.percentage, protection: protection)
                }
                let token = UInt32.random(in: .min ... .max)
                try await wallpaper.upload(exchange: { request in
                    guard !interrupted, UIApplication.shared.applicationState != .background else {
                        throw BLEError.message("应用已进入后台，请重新确认后发送")
                    }
                    if direct {
                        guard device != nil && link.connectedID == device else { throw BLEError.message("仪表已断开") }
                        return try await link.exchange(request.direct(token: token), expectedIndex: request.replyIndex, length: max(0, request.responseLength))
                    }
                    guard let vehicle = owner, model.vehicleSession == vehicle, model.canUseMzMixControls,
                          model.batteryProtection == protection else { throw BLEError.message("车辆或认证状态已改变") }
                    return try await model.client.sendWallpaper(request, session: vehicle)
                }, progress: { p in percent = p; status = p == 100 ? "仪表已确认保存背景" : "正在换图 \(p)%" })
            } catch { status = "换图中止　\(error.localizedDescription)" }
        }
    }
}

private extension TFTWallpaper {
    init(photo: UIImage, crop: CGRect) throws {
        let w = Self.width, h = Self.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        try rgba.withUnsafeMutableBytes { pixels in
            guard let c = CGContext(data: pixels.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw BLEError.message("无法创建背景画布") }
            c.translateBy(x: 0, y: CGFloat(h))
            c.scaleBy(x: 1, y: -1)
            c.interpolationQuality = .medium
            UIGraphicsPushContext(c)
            photo.draw(in: crop)
            UIGraphicsPopContext()
        }
        try self.init(rgba: rgba)
    }
}

private struct TFTPhotoPicker: UIViewControllerRepresentable {
    let receive: (UIImage?) -> Void
    @Environment(\.dismiss) var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ ui: PHPickerViewController, context: Context) {}
    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: TFTPhotoPicker
        init(_ parent: TFTPhotoPicker) { self.parent = parent }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else { parent.dismiss(); return }
            provider.loadFileRepresentation(forTypeIdentifier: "public.image") { url, _ in
                var photo: UIImage?
                if let url, let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                    let opts = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                kCGImageSourceCreateThumbnailWithTransform: true,
                                kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
                    if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) { photo = UIImage(cgImage: cg) }
                }
                DispatchQueue.main.async { self.parent.receive(photo) }
            }
        }
    }
}
