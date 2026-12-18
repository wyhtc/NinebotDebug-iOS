import SwiftUI

/// 上游界面复刻的宿主：复用同一个 AppModel
struct UpstreamReplicaHost: View {
    @StateObject private var model = AppModel()

    var body: some View {
        UpstreamReplicaView(model: model)
            .onAppear {
                model.verifyProfile()
                model.checkForUpdate()
            }
            .fullScreenCover(isPresented: $model.showDisclaimer) {
                DisclaimerView(
                    onAccept: { model.acceptDisclaimer() },
                    onCancel: { model.showDisclaimer = false },
                    colorScheme: model.appearance.colorScheme
                )
            }
            .sheet(isPresented: $model.showScanSheet) {
                ScanSheet(model: model)
            }
            .alert(item: $model.alert) { state in
                Alert(title: Text(state.title), message: Text(state.message), dismissButton: .default(Text("好")))
            }
            .alert(item: $model.confirm) { state in
                Alert(
                    title: Text(state.title),
                    message: Text(state.message),
                    primaryButton: state.destructive
                        ? .destructive(Text(state.confirmLabel)) { state.onConfirm() }
                        : .default(Text(state.confirmLabel)) { state.onConfirm() },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
    }
}
