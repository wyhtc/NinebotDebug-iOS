import SwiftUI
import WebKit

/// 主题工坊：直接把 ninebot-web 的网页工坊装进 App。
///
/// 网页自带一套「原生 App 壳」适配层：检测到 `webkit.messageHandlers.nb`
/// 后会用 CoreBluetooth 桥接管 `navigator.bluetooth`，并把生成好的固件
/// 通过 `saveDownload` 交给原生保存。这里补上这两块，界面与算法全部沿用网页。
struct WorkshopView: View {
    @ObservedObject var model: AppModel
    @StateObject private var bridge = WorkshopBLEBridge()

    @State private var reloadID = UUID()
    @State private var loadError: String?
    @State private var savedFile: SavedPackage?

    private static let homeURL = URL(string: "https://xiaojian1020.github.io/ninebot-web/")!

    struct SavedPackage: Identifiable {
        let id = UUID()
        let name: String
        let url: URL
        let size: Int
    }

    var body: some View {
        ZStack(alignment: .top) {
            WorkshopWebView(
                url: Self.homeURL,
                reloadID: reloadID,
                bridge: bridge,
                onSaveDownload: { name, data in
                    handleSave(name: name, data: data)
                },
                onLoadError: { message in
                    loadError = message
                }
            )
            .ignoresSafeArea(edges: .bottom)

            statusBar
        }
        .navigationTitle("主题工坊")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    reloadID = UUID()
                    loadError = nil
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .alert("已生成固件", isPresented: Binding(
            get: { savedFile != nil },
            set: { if !$0 { savedFile = nil } }
        ), presenting: savedFile) { package in
            Button("载入为自定义 TFT") {
                loadAsCustomTFT(package)
            }
            Button("仅保存", role: .cancel) {}
        } message: { package in
            Text("\(package.name)\n\(package.size) 字节\n已存到 App 文稿目录，可直接载入后到「刷写」页写入。")
        }
    }

    private var statusBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(bridge.connectedName == nil ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
                Text(bridge.statusText)
                    .font(.caption2)
                    .lineLimit(1)
                Spacer()
                Text("实验")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial)

            if let loadError {
                Text("网页加载失败：\(loadError)")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.ultraThinMaterial)
            }
            Spacer()
        }
    }

    // MARK: - 保存

    private func handleSave(name: String, data: Data) {
        do {
            let dir = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
                .appendingPathComponent("Workshop", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name.isEmpty ? "workshop-tft.bin" : name)
            try data.write(to: url, options: .atomic)
            model.appendLog("[工坊] 已保存 \(url.lastPathComponent)（\(data.count) 字节）")
            savedFile = SavedPackage(name: url.lastPathComponent, url: url, size: data.count)
        } catch {
            model.appendLog("[工坊] 保存失败：\(error.localizedDescription)")
        }
    }

    private func loadAsCustomTFT(_ package: SavedPackage) {
        model.appendLog("[工坊] 载入 \(package.name) 为自定义 TFT")
        Task { @MainActor in
            do {
                let firmware = try await Task.detached(priority: .userInitiated) {
                    try FirmwareCatalog.loadExternal(url: package.url, isTFT: true)
                }.value
                model.customTFT = firmware
                model.appendLog("[工坊] 已载入 \(firmware.name)（\(firmware.size) 字节）SHA-256 \(firmware.sha256)")
            } catch {
                model.appendLog("[工坊] 载入失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - WKWebView 包装

private struct WorkshopWebView: UIViewRepresentable {
    let url: URL
    let reloadID: UUID
    let bridge: WorkshopBLEBridge
    let onSaveDownload: (String, Data) -> Void
    let onLoadError: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(bridge: bridge, onSaveDownload: onSaveDownload, onLoadError: onLoadError)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "nb")

        // 页面在 document start 之后自行检测 nb handler 并启用原生桥，
        // 这里只补一点：禁止长按弹菜单、禁止把整页拖拽成滚动卡顿。
        let css = """
        (function(){
          var s=document.createElement('style');
          s.textContent='*{-webkit-touch-callout:none;}';
          document.addEventListener('DOMContentLoaded',function(){document.head.appendChild(s);});
        })();
        """
        controller.addUserScript(WKUserScript(source: css, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.bounces = false
        context.coordinator.webView = webView
        bridge.onResolve = { [weak webView] id, result, error in
            guard let webView else { return }
            let resultJSON = result ?? "null"
            let errorJSON = error.map { Self.jsString($0) } ?? "null"
            let js = "window.__NB && window.__NB._resolve(\(Self.jsString(id)), \(resultJSON), \(errorJSON));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        bridge.onNotification = { [weak webView] uuid, data in
            guard let webView else { return }
            let js = "window.__NB && window.__NB._event('notification', {uuid: \(Self.jsString(uuid)), data: \(Self.jsString(data))});"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        bridge.onDisconnect = { [weak webView] in
            webView?.evaluateJavaScript("window.__NB && window.__NB._event('disconnected', {});", completionHandler: nil)
        }
        webView.load(URLRequest(url: url))
        context.coordinator.loadedReloadID = reloadID
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if context.coordinator.loadedReloadID != reloadID {
            context.coordinator.loadedReloadID = reloadID
            webView.load(URLRequest(url: url))
        }
    }

    static func jsString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let text = String(data: data, encoding: .utf8) {
            return String(text.dropFirst().dropLast())
        }
        return "\"\""
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        let bridge: WorkshopBLEBridge
        let onSaveDownload: (String, Data) -> Void
        let onLoadError: (String) -> Void
        weak var webView: WKWebView?
        var loadedReloadID: UUID?

        init(bridge: WorkshopBLEBridge,
             onSaveDownload: @escaping (String, Data) -> Void,
             onLoadError: @escaping (String) -> Void) {
            self.bridge = bridge
            self.onSaveDownload = onSaveDownload
            self.onLoadError = onLoadError
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard message.name == "nb" else { return }
            let payload: [String: Any]
            if let text = message.body as? String,
               let data = text.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                payload = parsed
            } else if let dict = message.body as? [String: Any] {
                payload = dict
            } else {
                return
            }
            guard let id = payload["id"] as? String,
                  let method = payload["method"] as? String else { return }
            let args = payload["args"] as? [String: Any] ?? [:]

            if method == "saveDownload" {
                let name = (args["name"] as? String) ?? "workshop-tft.bin"
                let data = Data(base64Encoded: (args["data"] as? String) ?? "") ?? Data()
                onSaveDownload(name, data)
                resolve(id: id, result: "true", error: nil)
                return
            }
            bridge.handle(id: id, method: method, args: args)
        }

        private func resolve(id: String, result: String?, error: String?) {
            guard let webView else { return }
            let errorJSON = error.map { WorkshopWebView.jsString($0) } ?? "null"
            let js = "window.__NB && window.__NB._resolve(\(WorkshopWebView.jsString(id)), \(result ?? "null"), \(errorJSON));"
            webView.evaluateJavaScript(js, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onLoadError(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onLoadError(error.localizedDescription)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
            webView.window?.rootViewController?.present(alert, animated: true)
            if webView.window == nil { completionHandler() }
        }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
            let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
            webView.window?.rootViewController?.present(alert, animated: true)
            if webView.window == nil { completionHandler(false) }
        }
    }
}
