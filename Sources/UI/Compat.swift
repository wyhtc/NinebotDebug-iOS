import SwiftUI
import UIKit

/// iOS 15 兼容：iOS 16 起用 NavigationStack，15 用 NavigationView(.stack)。
struct CompatNavigationStack<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack {
                content()
            }
        } else {
            NavigationView {
                content()
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// iOS 15 兼容：替代 iOS 16 的 LabeledContent（Form 里的「左标题 右内容」行）。
struct LabeledRow<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    init(_ title: String, value: String) where Content == Text {
        self.title = title
        self.content = Text(value)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            content
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// 系统分享面板（替代 iOS 16 的 ShareLink）。
struct ActivityShareView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// 承载 NavigationLink 但隐藏系统导航栏（安卓版没有导航栏，标题由页头画）。
struct CompatNavigationHiddenStack<Content: View>: View {
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { content() }
                .navigationBarHidden(true)
        } else {
            NavigationView { content() }
                .navigationViewStyle(.stack)
                .navigationBarHidden(true)
        }
    }
}

/// push 出去的子页：自带返回按钮 + 24pt 粗标题，深色底
struct UpPushedPage<Content: View>: View {
    let title: String
    @Environment(\.presentationMode) private var presentationMode
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Up.text)
                        .frame(width: 44, height: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Up.surface)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
                Text(title)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Up.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 8)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Up.bg.ignoresSafeArea())
        .navigationBarHidden(true)
    }
}
