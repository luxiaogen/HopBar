// CardWidgets.swift — 状态卡片用到的小部件：指标块、胶囊标签、延迟折线、快捷操作栏
//
// 全部是 AppKit 自绘，嵌在 NSMenuItem.view 里使用。颜色一律用系统语义色，
// 浅色 / 深色菜单下自动适配。
import AppKit

// MARK: - 状态圆点

final class DotView: NSView {
    var color: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }
}

// MARK: - 胶囊标签

/// 圆角底色 + 小字。tint 为 nil 时是中性灰底，否则是该颜色的浅底 + 同色字。
final class PillLabel: NSView {
    private let label = NSTextField(labelWithString: "")
    private var tint: NSColor?

    init() {
        super.init(frame: .zero)
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        label.lineBreakMode = .byTruncatingMiddle   // 节点名很长时截中间，首尾都还认得出
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
    }

    /// 允许被压缩（截中间）——给可能很长的节点名用；默认胶囊保持完整。
    func allowCompression() {
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ text: String, tint: NSColor? = nil) {
        label.stringValue = text
        label.textColor = tint ?? .secondaryLabelColor
        self.tint = tint
        isHidden = text.isEmpty
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill = tint?.withAlphaComponent(0.15) ?? NSColor.labelColor.withAlphaComponent(0.07)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}

// MARK: - 指标块

/// 三行：标题（小灰字）/ 数值 / 补充行（灰字或胶囊）。
/// 补充行始终占位，保证三个指标块等高、内容变化时菜单不跳。
final class MetricView: NSStackView {
    private let value = NSTextField(labelWithString: "—")
    private let subText = NSTextField(labelWithString: " ")
    private let subPill = PillLabel()
    /// 设置后整个指标块可点击（用于点击复制出口 IP）。
    /// 菜单里的视图不一定按常规响应链收到 mouseUp，用手势识别器更可靠。
    var onClick: (() -> Void)? {
        didSet {
            guard onClick != nil, gestureRecognizers.isEmpty else { return }
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
        }
    }

    init(title: String, monospaced: Bool = false) {
        super.init(frame: .zero)
        let caption = NSTextField(labelWithString: title)
        caption.font = .systemFont(ofSize: 10)
        caption.textColor = .secondaryLabelColor
        value.font = monospaced
            ? .monospacedSystemFont(ofSize: 12, weight: .medium)
            : .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        value.lineBreakMode = .byTruncatingTail
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subText.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        subText.textColor = .secondaryLabelColor
        subText.lineBreakMode = .byTruncatingTail
        subText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subPill.isHidden = true
        // 两种补充行叠在一起，同一时刻只显示一种；高度按文字行固定。
        let sub = NSStackView(views: [subText, subPill])
        sub.orientation = .horizontal
        sub.spacing = 0
        sub.heightAnchor.constraint(equalToConstant: 15).isActive = true
        orientation = .vertical
        alignment = .leading
        spacing = 1
        addArrangedSubview(caption)
        addArrangedSubview(value)
        addArrangedSubview(sub)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ text: String, color: NSColor = .labelColor) {
        value.stringValue = text
        value.textColor = color
    }

    /// 补充行显示灰字。
    func setSub(_ text: String) {
        subText.stringValue = text.isEmpty ? " " : text
        subText.isHidden = false
        subPill.isHidden = true
    }

    /// 补充行显示胶囊徽章。
    func setSubPill(_ text: String, tint: NSColor?) {
        subPill.set(text, tint: tint)
        subText.isHidden = !text.isEmpty
        subText.stringValue = " "
    }

    @objc private func clicked() { onClick?() }
}

// MARK: - 延迟折线

/// 延迟折线：横轴是时间（最近 1 小时，不足则按已有跨度），纵轴是毫秒。
/// 失败的探测画成贯穿全高的浅红色背景带，一眼能看出什么时候断过。
/// 折线保持直线段，不做平滑——平滑会削掉真实尖刺、凭空画出不存在的起伏。
final class SparklineView: NSView {
    var samples: [ProbeSample] = [] { didSet { needsDisplay = true } }
    var slowMs: Int = 0

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0, dy: 2)
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        bg.fill()
        NSColor.labelColor.withAlphaComponent(0.08).setStroke()
        bg.lineWidth = 0.5
        bg.stroke()

        guard samples.count >= 2, let first = samples.first?.at else {
            let hint = NSAttributedString(string: "采样中…", attributes: [
                .font: NSFont.systemFont(ofSize: 10),
                .foregroundColor: NSColor.tertiaryLabelColor])
            hint.draw(at: NSPoint(x: box.midX - hint.size().width / 2,
                                  y: box.midY - hint.size().height / 2))
            return
        }
        NSGraphicsContext.saveGraphicsState()
        bg.addClip()   // 背景带与渐变都不超出圆角
        defer { NSGraphicsContext.restoreGraphicsState() }

        let now = Date()
        let span = max(300, now.timeIntervalSince(first))   // 至少按 5 分钟铺开，避免刚启动时拉得很稀
        let start = now.addingTimeInterval(-span)
        func x(_ d: Date) -> CGFloat {
            box.minX + 4 + CGFloat(d.timeIntervalSince(start) / span) * (box.width - 8)
        }

        let values = samples.compactMap(\.ms).sorted()
        // 纵轴上限用 95 分位而不是最大值：一个 3000ms 的尖刺会把其余曲线压成一条直线。
        let p95 = values.isEmpty ? 1 : values[min(values.count - 1, Int(Double(values.count) * 0.95))]
        let top = Double(max(100, Int(Double(p95) * 1.25)))
        func y(_ ms: Int) -> CGFloat {
            box.minY + 4 + CGFloat(min(Double(ms), top) / top) * (box.height - 8)
        }

        // 失败背景带：合成一条路径一次填充，相邻失败重叠处不会叠深。
        let bands = NSBezierPath()
        for s in samples where s.ms == nil {
            bands.appendRect(NSRect(x: x(s.at) - 2, y: bounds.minY, width: 4, height: bounds.height))
        }
        NSColor.systemRed.withAlphaComponent(0.18).setFill()
        bands.fill()

        // 偏高阈值线
        if slowMs > 0, Double(slowMs) < top {
            let line = NSBezierPath()
            line.move(to: NSPoint(x: box.minX + 4, y: y(slowMs)))
            line.line(to: NSPoint(x: box.maxX - 4, y: y(slowMs)))
            line.setLineDash([3, 3], count: 2, phase: 0)
            line.lineWidth = 0.8
            NSColor.systemOrange.withAlphaComponent(0.6).setStroke()
            line.stroke()
        }

        // 按失败点切成若干连续段，每段各自填渐变、描折线。
        var segments: [[NSPoint]] = [[]]
        for s in samples {
            if let ms = s.ms {
                segments[segments.count - 1].append(NSPoint(x: x(s.at), y: y(ms)))
            } else if !(segments.last?.isEmpty ?? true) {
                segments.append([])
            }
        }
        let accent = NSColor.controlAccentColor
        let gradient = NSGradient(starting: accent.withAlphaComponent(0.28),
                                  ending: accent.withAlphaComponent(0.0))
        for pts in segments where pts.count >= 2 {
            let area = NSBezierPath()
            area.move(to: NSPoint(x: pts[0].x, y: bounds.minY))
            for p in pts { area.line(to: p) }
            area.line(to: NSPoint(x: pts[pts.count - 1].x, y: bounds.minY))
            area.close()
            gradient?.draw(in: area, angle: -90)   // 上深下浅
        }
        let path = NSBezierPath()
        path.lineWidth = 1.4
        path.lineJoinStyle = .round
        for pts in segments where !pts.isEmpty {
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.line(to: p) }
        }
        accent.setStroke()
        path.stroke()

        // 右上角标纵轴上限（不是峰值，是 95 分位 × 1.25）
        let scale = NSAttributedString(string: "上限 \(Int(top)) ms", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor])
        let origin = NSPoint(x: box.maxX - scale.size().width - 6, y: box.maxY - scale.size().height - 1)
        NSColor.windowBackgroundColor.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: NSRect(origin: origin, size: scale.size()).insetBy(dx: -3, dy: 0),
                     xRadius: 3, yRadius: 3).fill()
        scale.draw(at: origin)
    }
}

// MARK: - 快捷操作栏

/// 卡片下方一排三等分按钮。按钮在 NSMenuItem.view 里点击不会自动关菜单，
/// 所以先 cancelTracking 再执行动作。
final class QuickActionBar: NSView {
    struct Action {
        let title: String
        let symbol: String
        let shortcut: String
        let run: () -> Void
    }

    private var actions: [Action] = []

    init(width: CGFloat, actions: [Action]) {
        self.actions = actions
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 36))
        let buttons = actions.enumerated().map { i, a -> NSButton in
            let b = NSButton(title: a.title, target: self, action: #selector(tap(_:)))
            b.tag = i
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.font = .systemFont(ofSize: 11)
            b.image = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
            b.toolTip = a.shortcut.isEmpty ? a.title : "\(a.title)（\(a.shortcut)）"
            return b
        }
        let row = NSStackView(views: buttons)
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            widthAnchor.constraint(equalToConstant: width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc private func tap(_ sender: NSButton) {
        enclosingMenuItem?.menu?.cancelTracking()
        let action = actions[sender.tag]
        // 等菜单收起后再执行，避免打开网页 / 写剪贴板时菜单还挂着。
        DispatchQueue.main.async { action.run() }
    }
}
