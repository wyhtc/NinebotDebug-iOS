import SwiftUI
import UIKit

/// 上游 2.9.1 开屏「故障风」动画（GlitchSplashView.java）的 SwiftUI 复刻。
/// 2100 ms 时间轴：静帧 → 两次强故障 + 一次弱故障 → 标语与进度条渐显。
/// 上游底部那行署名没有搬过来。
struct GlitchSplashView: View {
    let onFinish: () -> Void
    @State private var start = Date()

    private static let durationMS: Double = 2100

    // 上游时间轴常量
    private static let glitchTimes: [Double] = [0, 660, 720, 790, 850, 920, 1000, 1040, 1110, 1200, 1300, 2100]
    private static let glitchIntensities: [Double] = [0, 0, 0.76, 0, 0, 1, 0, 0, 0.48, 0, 0, 0]
    private static let glitchDirections: [Double] = [0, 0, 1, 0, 0, -1, 0, 0, 0.7, 0, 0, 0]

    private static let recoveryStart: Double = 1280
    private static let recoveryEnd: Double = 1530

    // 与上游一致的 7 条撕裂片（起始、高度、位移，单位均为图标边长比例）
    private static let tearStrips: [(Double, Double, Double)] = [
        (0, 0.11, -0.13), (0.14, 0.12, 0.19), (0.29, 0.09, -0.21),
        (0.41, 0.13, 0.12), (0.57, 0.08, -0.16), (0.69, 0.14, 0.20),
        (0.86, 0.08, -0.11),
    ]
    // 4 个黑色缺失块（x、y、宽、高，比例）
    private static let logoDropouts: [(Double, Double, Double, Double)] = [
        (0.04, 0.20, 0.29, 0.05), (0.62, 0.36, 0.28, 0.043),
        (0.18, 0.62, 0.30, 0.075), (0.72, 0.83, 0.21, 0.034),
    ]

    private static let glyphs: [String] = ["九", "号", "调", "试"]
    private static let slogan = "连接 · 调试 · 自定义"

    // 配色（取自上游 AppUi）
    private static let bg = Color(red: 16 / 255, green: 18 / 255, blue: 22 / 255)
    private static let halo = Color(red: 29 / 255, green: 33 / 255, blue: 40 / 255)
    private static let muted = Color(red: 146 / 255, green: 155 / 255, blue: 170 / 255)
    private static let accent = Color(red: 238 / 255, green: 75 / 255, blue: 88 / 255)
    private static let ink = Color(red: 244 / 255, green: 246 / 255, blue: 250 / 255)
    private static let border = Color(red: 44 / 255, green: 49 / 255, blue: 58 / 255)
    private static let cyan = Color(red: 103 / 255, green: 164 / 255, blue: 183 / 255)

    var body: some View {
        TimelineView(.animation) { timeline in
            let ms = timeline.date.timeIntervalSince(start) * 1000
            Canvas { context, size in
                draw(&context, size: size, time: ms)
            }
        }
        .background(Self.bg)
        .ignoresSafeArea()
        .onAppear { start = Date() }
        .task {
            try? await Task.sleep(nanoseconds: UInt64(Self.durationMS * 1_000_000))
            onFinish()
        }
    }

    // MARK: - 时间函数

    private static func smoothStep(_ x: Double) -> Double {
        let v = max(0, min(1, x))
        return v * v * (3 - 2 * v)
    }

    private static func keyframe(_ time: Double, _ values: [Double]) -> Double {
        for i in 1..<glitchTimes.count where time <= glitchTimes[i] {
            let span = glitchTimes[i] - glitchTimes[i - 1]
            let blend = span > 0 ? smoothStep((time - glitchTimes[i - 1]) / span) : 1
            return values[i - 1] + (values[i] - values[i - 1]) * blend
        }
        return values[values.count - 1]
    }

    // MARK: - 布局

    private struct Layout {
        let short: CGFloat
        let cx: CGFloat
        let cy: CGFloat
        let hair: CGFloat
        let logoRect: CGRect
        let stage: CGRect
        let fontSize: CGFloat
        let glyphWidths: [CGFloat]
        let positions: [CGFloat]
        let titleLeft: CGFloat
        let titleTop: CGFloat
        let titleWidth: CGFloat
        let titleHeight: CGFloat
    }

    private func layout(size: CGSize) -> Layout {
        let w = size.width, h = size.height
        let short = min(w, h)
        let cx = w * 0.5
        let cy = h * (w > h ? 0.61 : 0.55)
        let hair = max(1, short * 0.001)
        let logoSize = short * 0.42
        let logoBottom = cy - short * 0.125
        let logoRect = CGRect(x: cx - logoSize / 2, y: logoBottom - logoSize,
                              width: logoSize, height: logoSize)
        let stage = CGRect(x: cx - short * 0.44, y: cy - short * 0.15,
                           width: short * 0.88, height: short * 0.30)

        // 与上游一致：用 100pt 基准量宽后整体缩放，使整词宽度 = 屏宽 0.64
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 100, weight: .medium)
        ]
        var widths: [CGFloat] = []
        for g in Self.glyphs {
            widths.append((g as NSString).size(withAttributes: baseAttrs).width)
        }
        let reference = 6 * CGFloat(Self.glyphs.count - 1) + widths.reduce(0, +)
        let scale = reference > 0 ? short * 0.64 / reference : 1
        let fontSize = 100 * scale
        let gap = 6 * scale

        var positions: [CGFloat] = []
        var x: CGFloat = 0
        for (i, w0) in widths.enumerated() {
            positions.append(x)
            x += w0 * scale
            if i < widths.count - 1 { x += gap }
        }
        let titleWidth = x
        let titleHeight = ("九号调试" as NSString).size(withAttributes: [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .medium)
        ]).height
        let titleLeft = cx - titleWidth / 2
        let titleTop = cy - titleHeight / 2

        return Layout(short: short, cx: cx, cy: cy, hair: hair,
                      logoRect: logoRect, stage: stage,
                      fontSize: fontSize,
                      glyphWidths: widths.map { $0 * scale },
                      positions: positions,
                      titleLeft: titleLeft, titleTop: titleTop,
                      titleWidth: titleWidth, titleHeight: titleHeight)
    }

    // MARK: - 绘制

    private func draw(_ ctx: inout GraphicsContext, size: CGSize, time ms: Double) {
        let short = min(size.width, size.height)
        guard short > 0 else { return }
        let L = layout(size: size)

        let time = min(max(ms, 0), Self.durationMS)
        let intensity = Self.keyframe(time, Self.glitchIntensities)
        let direction = Self.keyframe(time, Self.glitchDirections)

        // 背景 + 径向光晕
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Self.bg))
        let haloCenter = CGPoint(x: L.cx, y: (L.cy + L.logoRect.midY) * 0.5)
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
            Gradient(colors: [Self.halo, Self.bg]),
            center: haloCenter, startRadius: 0, endRadius: short * 0.74
        ))

        // 扫描线
        let spacing = short / 86
        var yLine = spacing * 0.5
        while yLine < size.height {
            ctx.fill(Path(CGRect(x: 0, y: yLine, width: size.width, height: L.hair * 0.6)),
                     with: .color(Self.ink.opacity(0.03)))
            yLine += spacing
        }

        // 取景框
        drawStage(&ctx, L: L, intensity: intensity)

        // 图标
        drawLogo(&ctx, L: L, intensity: intensity, direction: direction)

        // 标题
        let jitterX = short * 0.0021 * direction
        let jitterY = short * 0.0008 * intensity
        if intensity > 0.001 {
            let split = short * 0.009 * intensity
            drawWordmark(&ctx, L: L, color: Self.accent, alpha: 110 * intensity,
                         dx: -split, dy: L.hair * direction)
            drawWordmark(&ctx, L: L, color: Self.cyan, alpha: 100 * intensity,
                         dx: split, dy: -L.hair * direction)
        }
        drawWordmark(&ctx, L: L, color: Self.ink, alpha: 255, dx: jitterX, dy: jitterY)

        // 信号层
        if intensity > 0.001 {
            drawSignal(&ctx, L: L, intensity: intensity, direction: direction)
        }

        // 恢复层
        drawRecovery(&ctx, L: L, time: time)
    }

    private func drawStage(_ ctx: inout GraphicsContext, L: Layout, intensity: Double) {
        let c = L.short * 0.056
        let s = L.stage
        var p = Path()
        // 四角括号
        p.move(to: CGPoint(x: s.minX, y: s.minY + c)); p.addLine(to: CGPoint(x: s.minX, y: s.minY)); p.addLine(to: CGPoint(x: s.minX + c, y: s.minY))
        p.move(to: CGPoint(x: s.maxX - c, y: s.minY)); p.addLine(to: CGPoint(x: s.maxX, y: s.minY)); p.addLine(to: CGPoint(x: s.maxX, y: s.minY + c))
        p.move(to: CGPoint(x: s.minX, y: s.maxY - c)); p.addLine(to: CGPoint(x: s.minX, y: s.maxY)); p.addLine(to: CGPoint(x: s.minX + c, y: s.maxY))
        p.move(to: CGPoint(x: s.maxX - c, y: s.maxY)); p.addLine(to: CGPoint(x: s.maxX, y: s.maxY)); p.addLine(to: CGPoint(x: s.maxX, y: s.maxY - c))
        ctx.stroke(p, with: .color(Self.muted.opacity(56.0 / 255)), lineWidth: L.hair)

        // 左上 / 右下 两小段强调色
        var a = Path()
        a.move(to: CGPoint(x: s.minX, y: s.minY))
        a.addLine(to: CGPoint(x: s.minX + c * 0.43, y: s.minY))
        a.move(to: CGPoint(x: s.maxX - c * 0.43, y: s.maxY))
        a.addLine(to: CGPoint(x: s.maxX, y: s.maxY))
        let alpha = max(0, 140 - 65 * intensity) / 255
        ctx.stroke(a, with: .color(Self.accent.opacity(alpha)), lineWidth: L.hair)
    }

    private func logoImage() -> UIImage? {
        UIImage(named: "splash-logo")
    }

    private func drawLogo(_ ctx: inout GraphicsContext, L: Layout, intensity: Double, direction: Double) {
        guard let ui = logoImage() else { return }
        let img = Image(uiImage: ui)
        let dx = L.short * 0.009 * direction
        let dy = -L.short * 0.003 * intensity

        var layer = ctx
        layer.translateBy(x: dx, y: dy)

        // 外框
        layer.stroke(Path(L.logoRect), with: .color(Self.border.opacity(145.0 / 255)), lineWidth: L.hair)

        if intensity <= 0.001 {
            layer.draw(img, in: L.logoRect)
            ctx = layer
            return
        }

        // RGB 通道分离
        let shift = L.short * 0.035 * intensity
        let rect = L.logoRect

        var base = layer
        base.opacity = 1
        base.draw(img, in: rect)

        // 红色通道（左移）
        var redLayer = layer
        redLayer.clip(to: Path(rect.insetBy(dx: -shift - 2, dy: 0)))
        redLayer.opacity = 220.0 / 255 * intensity
        redLayer.blendMode = .plusLighter
        redLayer.addFilter(.colorMultiply(Color(red: 1.7, green: 0, blue: 0)))
        redLayer.draw(img, in: rect.offsetBy(dx: -shift, dy: 0))

        // 青色通道（右移）
        var cyanLayer = layer
        cyanLayer.clip(to: Path(rect.insetBy(dx: -shift - 2, dy: 0)))
        cyanLayer.opacity = 220.0 / 255 * intensity
        cyanLayer.blendMode = .plusLighter
        cyanLayer.addFilter(.colorMultiply(Color(red: 0, green: 1.35, blue: 1.55)))
        cyanLayer.draw(img, in: rect.offsetBy(dx: shift, dy: 0))

        // 撕裂片
        let size = rect.width
        let sign: Double = direction < 0 ? -1 : 1
        for strip in Self.tearStrips {
            let top = rect.minY + size * CGFloat(strip.0)
            let band = CGRect(x: rect.minX, y: top, width: rect.width, height: size * CGFloat(strip.1))
            let off = size * CGFloat(strip.2 * intensity * sign)

            layer.fill(Path(band), with: .color(.black.opacity(225.0 / 255 * intensity)))

            var tearLayer = layer
            tearLayer.clip(to: Path(band))
            tearLayer.translateBy(x: off, y: 0)
            tearLayer.draw(img, in: rect)

            layer.fill(Path(CGRect(x: band.minX, y: band.maxY - L.hair,
                                   width: band.width, height: L.hair)),
                       with: .color((strip.2 < 0 ? Self.accent : Self.cyan).opacity(150.0 / 255 * intensity)))
        }

        // 缺失块
        for (i, d) in Self.logoDropouts.enumerated() {
            let left = rect.minX + rect.width * CGFloat(d.0)
            let top = rect.minY + rect.height * CGFloat(d.1)
            let right = left + rect.width * CGFloat(d.2)
            let bottom = top + rect.height * CGFloat(d.3)
            layer.fill(Path(CGRect(x: left, y: top, width: right - left, height: bottom - top)),
                       with: .color(.black.opacity(235.0 / 255 * intensity)))
            let underline = CGRect(x: left, y: bottom - L.hair * 2,
                                   width: (right - left) * 0.4, height: L.hair * 2)
            layer.fill(Path(underline),
                       with: .color((i % 2 == 0 ? Self.accent : Self.cyan).opacity(185.0 / 255 * intensity)))
        }

        ctx = layer
    }

    private func drawWordmark(_ ctx: inout GraphicsContext, L: Layout, color: Color,
                              alpha: Double, dx: CGFloat, dy: CGFloat) {
        let font = Font.system(size: L.fontSize, weight: .medium)
        let c = color.opacity(max(0, min(1, alpha / 255)))
        for (i, g) in Self.glyphs.enumerated() {
            let text = Text(g).font(font).foregroundColor(c)
            ctx.draw(text, at: CGPoint(x: L.titleLeft + L.positions[i] + dx,
                                       y: L.titleTop + dy),
                     anchor: .topLeading)
        }
    }

    private func drawTornSlice(_ ctx: inout GraphicsContext, L: Layout,
                               top: CGFloat, height: CGFloat,
                               displacement: CGFloat, intensity: Double) {
        let bottom = top + max(L.hair, height)
        let clipRect = CGRect(x: L.titleLeft - L.short * 0.025, y: top,
                              width: L.titleWidth + L.short * 0.05, height: bottom - top)
        var layer = ctx
        layer.clip(to: Path(clipRect))
        layer.fill(Path(CGRect(x: L.titleLeft, y: top, width: L.titleWidth, height: bottom - top)),
                   with: .color(Self.bg.opacity(105.0 / 255 * intensity)))
        drawWordmark(&layer, L: L, color: Self.ink, alpha: 134 * intensity, dx: displacement, dy: 0)
        ctx = layer
    }

    private func drawSignal(_ ctx: inout GraphicsContext, L: Layout, intensity: Double, direction: Double) {
        let textHeight = L.titleHeight
        let displacement = L.short * 0.012 * direction

        drawTornSlice(&ctx, L: L, top: L.titleTop + textHeight * 0.28,
                      height: textHeight * 0.055, displacement: displacement, intensity: intensity)
        drawTornSlice(&ctx, L: L, top: L.titleTop + textHeight * 0.69,
                      height: textHeight * 0.035, displacement: -displacement * 0.62,
                      intensity: intensity * 0.8)

        // 像素碎片
        let fragH = max(L.hair, L.short * 0.004)
        let b1x = L.titleLeft - L.short * 0.029
        let b1y = L.titleTop + textHeight * 0.3
        ctx.fill(Path(CGRect(x: b1x, y: b1y, width: L.short * 0.023, height: fragH)),
                 with: .color(Self.accent.opacity(120.0 / 255 * intensity)))

        let b2x = L.titleLeft + L.titleWidth + L.short * 0.006
        let b2y = L.titleTop + textHeight * 0.7
        ctx.fill(Path(CGRect(x: b2x, y: b2y, width: L.short * 0.027, height: fragH)),
                 with: .color(Self.cyan.opacity(100.0 / 255 * intensity)))

        // 两条扫描线
        let lineY = L.cy + L.short * 0.085
        let s = L.stage
        ctx.fill(Path(CGRect(x: s.minX + L.short * 0.09, y: lineY,
                             width: (L.cx - L.short * 0.11) - (s.minX + L.short * 0.09),
                             height: L.hair)),
                 with: .color(Self.muted.opacity(45.0 / 255 * intensity)))
        ctx.fill(Path(CGRect(x: L.cx + L.short * 0.16, y: lineY,
                             width: (s.maxX - L.short * 0.09) - (L.cx + L.short * 0.16),
                             height: L.hair)),
                 with: .color(Self.muted.opacity(45.0 / 255 * intensity)))
    }

    private func drawRecovery(_ ctx: inout GraphicsContext, L: Layout, time: Double) {
        let reveal = Self.smoothStep((time - Self.recoveryStart) / (Self.recoveryEnd - Self.recoveryStart))
        if reveal <= 0 { return }

        // 标语
        let sloganFont = Font.system(size: L.short * 0.033)
        ctx.draw(Text(Self.slogan).font(sloganFont)
                    .foregroundColor(Self.muted.opacity(reveal)),
                 at: CGPoint(x: L.cx, y: L.cy + L.short * 0.135),
                 anchor: .center)

        // 进度条
        let width = L.short * 0.27
        let left = L.cx - width / 2
        let right = L.cx + width / 2
        let y = L.cy + L.short * 0.19
        let height = max(2, L.short * 0.003)

        let track = CGRect(x: left, y: y, width: width, height: height)
        ctx.fill(Path(roundedRect: track, cornerRadius: height / 2),
                 with: .color(Self.border.opacity(210.0 / 255 * reveal)))

        let fill = Self.smoothStep((time - Self.recoveryStart) / (Self.durationMS - Self.recoveryStart))
        let endpoint = left + width * CGFloat(fill)
        if endpoint <= left { return }
        let bar = CGRect(x: left, y: y, width: endpoint - left, height: height)
        ctx.fill(Path(roundedRect: bar, cornerRadius: height / 2), with: .linearGradient(
            Gradient(colors: [
                Color(red: 0xB2 / 255, green: 0x35 / 255, blue: 0x43 / 255).opacity(reveal),
                Self.accent.opacity(reveal),
            ]),
            startPoint: CGPoint(x: left, y: y),
            endPoint: CGPoint(x: right, y: y)
        ))
    }
}
