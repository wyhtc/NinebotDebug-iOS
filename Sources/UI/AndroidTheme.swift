import SwiftUI
import UIKit

// MARK: - 恶世原版（EVWD1337/NinebotDebug）设计令牌
//
// 全部取自安卓端 app/src/main/java/com/reawork/tftpatcher/AppUi.java：
//   BG #101216 · SURFACE #191C22 · SURFACE_ALT #22262D · BORDER #2C313A
//   TEXT #F4F6FA · MUTED #929BAA · ACCENT #EE4B58 · INK #2A1014 · ERROR #FF9F9F
// 浅色档是同一套令牌在亮色下的对应值，保持层级关系不变。

enum Up {
    private static func dyn(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light)
        })
    }

    static let bg = dyn(0x101216, 0xF2F3F5)
    static let surface = dyn(0x191C22, 0xFFFFFF)
    static let surfaceAlt = dyn(0x22262D, 0xE9EBEF)
    static let border = dyn(0x2C313A, 0xD6DAE1)
    static let text = dyn(0xF4F6FA, 0x14161A)
    static let muted = dyn(0x929BAA, 0x5F6875)
    static let accent = dyn(0xEE4B58, 0xD3303E)
    static let ink = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? UIColor(hex: 0x2A1014) : .white
    })
    static let accentSoft = accent.opacity(0.15)
    static let disabledText = dyn(0x626B78, 0xA5ACB8)
    static let error = dyn(0xFF9F9F, 0xC62828)
    /// 选中导航项的 0x26EE4B58 / 0x40EE4B58
    static let navSelectedFill = accent.opacity(0.15)
    static let navSelectedStroke = accent.opacity(0.25)

    /// 卡片圆角 20、操作按钮 15、输入框 14、导航胶囊 18
    static let cardRadius: CGFloat = 20
    static let controlRadius: CGFloat = 15
    static let fieldRadius: CGFloat = 14
    static let navRadius: CGFloat = 18
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

// MARK: - 基础组件

/// AppUi.card：padding 20、圆角 20、1pt 描边
struct UpCard<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Up.cardRadius, style: .continuous).fill(Up.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Up.cardRadius, style: .continuous)
                    .stroke(Up.border, lineWidth: 1)
            )
    }
}

/// createSectionLabel：左侧 3×14 主色竖条 + 14pt 中等字重
struct UpSectionLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Up.accent)
                .frame(width: 3, height: 14)
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Up.text)
            Spacer(minLength: 0)
        }
        .padding(.top, 24)
        .padding(.bottom, 12)
    }
}

/// AppUi.divider
struct UpDivider: View {
    var inset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Up.border)
            .frame(height: 1)
            .padding(.horizontal, inset)
    }
}

/// AppUi.button：高 48、圆角 15、主色填充配 INK 字
struct UpButton: View {
    let title: String
    var subtitle: String? = nil
    var accent: Bool = false
    var height: CGFloat = 48
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(enabled ? (accent ? Up.ink : Up.text) : Up.disabledText)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(enabled ? (accent ? Up.ink.opacity(0.75) : Up.muted)
                                                  : Up.disabledText.opacity(0.8))
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: Up.controlRadius, style: .continuous)
                    .fill(enabled ? (accent ? Up.accent : Up.surfaceAlt) : Up.surfaceAlt)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// createOperationButton + addOperation：左侧图标、右侧箭头、行高 76、行间 1pt 分隔
struct UpOperationRow: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String = "square.grid.2x2"
    var tint: Color = Up.accent
    var enabled: Bool = true
    var minHeight: CGFloat = 76
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(enabled ? tint : Up.disabledText)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 14))
                        .foregroundStyle(enabled ? Up.text : Up.disabledText)
                        .multilineTextAlignment(.leading)
                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.8))
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(enabled ? Up.muted : Up.disabledText.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// addCollapsibleSection：15pt 粗标题 + 旋转箭头，展开时长 180ms
struct UpCollapsible<Content: View>: View {
    let title: String
    var initiallyOpen = false
    var onChange: ((Bool) -> Void)? = nil
    @ViewBuilder var content: Content

    @State private var open = false
    @State private var didSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { open.toggle() }
                onChange?(open)
            } label: {
                HStack {
                    Text(title)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Up.text)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Up.muted)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)

            if open { content.transition(.opacity) }
        }
        .onAppear {
            guard !didSetup else { return }
            didSetup = true
            open = initiallyOpen
        }
    }
}

/// renderConnectionPill：11pt、圆角 18、认证后主色字 + #402329 底
struct UpPill: View {
    let text: String
    var active: Bool = false
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(active ? Up.accent : Up.muted)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: Up.navRadius, style: .continuous)
                    .fill(active ? Up.accent.opacity(0.16) : Up.surfaceAlt)
            )
    }
}

/// createDropdown：26pt 主色图标 + 16pt 粗值 + 右侧箭头，整卡可点
struct UpDropdown: View {
    let symbol: String
    let value: String
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(enabled ? Up.accent : Up.disabledText)
                    .frame(width: 26)
                Text(value)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(enabled ? Up.text : Up.disabledText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Up.muted)
            }
            .padding(18)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Up.cardRadius, style: .continuous).fill(Up.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Up.cardRadius, style: .continuous)
                    .stroke(Up.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - 页面骨架

/// 安卓版页面：整页滚动、左右 24pt、垂距 4/24，深色底
struct UpForm<Content: View>: View {
    var spacing: CGFloat = 14
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                content
            }
            .padding(.horizontal, 24)
            .padding(.top, 4)
            .padding(.bottom, 28)
        }
        .background(Up.bg)
    }
}

/// 用 Form 的 Section 语义，但画成安卓卡片：20pt 内边距 + 圆角 20 + 1pt 描边。
/// header/footer 用小字注释色，header 走 UpSectionLabel 风格。
struct UpSection: View {
    private let title: String?
    private let header: AnyView?
    private let footer: AnyView?
    private let content: AnyView

    private init(title: String?, header: AnyView?, footer: AnyView?, content: AnyView) {
        self.title = title
        self.header = header
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = title {
                UpSectionLabel(text: title)
            } else if let header = header {
                header.padding(.top, 18).padding(.bottom, 8)
            }
            UpCard {
                VStack(alignment: .leading, spacing: 12) { content }
            }
            if let footer = footer {
                footer
                    .font(.system(size: 11))
                    .foregroundStyle(Up.muted)
                    .padding(.top, 8)
                    .padding(.horizontal, 2)
            }
        }
        .padding(.top, title == nil && header == nil ? 10 : 0)
    }
}

extension UpSection {
    init<C: View>(@ViewBuilder content: () -> C) {
        self.init(title: nil, header: nil, footer: nil, content: AnyView(content()))
    }

    init<C: View>(_ title: String, @ViewBuilder content: () -> C) {
        self.init(title: title, header: nil, footer: nil, content: AnyView(content()))
    }

    init<C: View, H: View>(@ViewBuilder content: () -> C, @ViewBuilder header: () -> H) {
        self.init(title: nil, header: AnyView(header()), footer: nil, content: AnyView(content()))
    }

    init<C: View, F: View>(@ViewBuilder content: () -> C, @ViewBuilder footer: () -> F) {
        self.init(title: nil, header: nil, footer: AnyView(footer()), content: AnyView(content()))
    }

    init<C: View, H: View, F: View>(@ViewBuilder content: () -> C,
                                    @ViewBuilder header: () -> H,
                                    @ViewBuilder footer: () -> F) {
        self.init(title: nil, header: AnyView(header()), footer: AnyView(footer()),
                  content: AnyView(content()))
    }
}

/// 页头：品牌小字 + 28pt 粗标题 + 右侧动作与版本胶囊
struct UpPageHeader<Actions: View>: View {
    let eyebrow: String
    let title: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(eyebrow)
                    .font(.system(size: 10, weight: .medium))
                    .tracking(1.8)
                    .foregroundStyle(Up.muted)
                Text(title)
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Up.text)
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { actions }
            Text(RootView.shortVersion)
                .font(.system(size: 12))
                .foregroundStyle(Up.muted)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: Up.navRadius, style: .continuous).fill(Up.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Up.navRadius, style: .continuous)
                        .stroke(Up.border, lineWidth: 1)
                )
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(Up.bg)
    }
}

extension UpPageHeader where Actions == EmptyView {
    init(eyebrow: String, title: String) {
        self.eyebrow = eyebrow
        self.title = title
        self.actions = EmptyView()
    }
}

/// buildStatusPanel：顶部 1pt 分隔 + 圆点 + 12pt 状态文字
struct UpStatusPanel<Progress: View>: View {
    let text: String
    var connected: Bool
    @ViewBuilder var progress: Progress

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            UpDivider()
            HStack(alignment: .top, spacing: 9) {
                Text("●")
                    .font(.system(size: 8))
                    .foregroundStyle(connected ? Up.accent : Up.muted)
                    .padding(.top, 3)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Up.muted)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
            progress
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(Up.bg)
    }
}

extension UpStatusPanel where Progress == EmptyView {
    init(text: String, connected: Bool) {
        self.text = text
        self.connected = connected
        self.progress = EmptyView()
    }
}

// MARK: - 底部导航

struct UpNavEntry: Identifiable {
    let id: Int
    let symbol: String
    let label: String
}

/// createBottomNavigation：60pt 高、图标 23 + 10pt 文字、选中主色胶囊
struct UpBottomNav: View {
    let entries: [UpNavEntry]
    let selected: Int
    let onSelect: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            UpDivider()
            HStack(spacing: 0) {
                ForEach(entries) { entry in
                    Button {
                        onSelect(entry.id)
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: entry.symbol)
                                .font(.system(size: 21, weight: .regular))
                                .foregroundStyle(entry.id == selected ? Up.accent : Up.muted)
                            Text(entry.label)
                                .font(.system(size: 10))
                                .foregroundStyle(entry.id == selected ? Up.accent : Up.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 60)
                        .background(
                            RoundedRectangle(cornerRadius: Up.navRadius, style: .continuous)
                                .fill(entry.id == selected ? Up.navSelectedFill : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: Up.navRadius, style: .continuous)
                                .stroke(entry.id == selected ? Up.navSelectedStroke : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entry.label)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 7)
            .padding(.bottom, 9)
        }
        .background(Up.bg)
    }
}
