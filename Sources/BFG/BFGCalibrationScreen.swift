import SwiftUI

/// 把 BFG 校准作为 No.9调试 内的一个功能页打开。
struct BFGCalibrationScreen: View {
    var bridge: VehicleBLEClient? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topLeading) {
            BFGContentView(onClose: { dismiss() }, bridge: bridge)
                .ignoresSafeArea()
        }
    }
}
