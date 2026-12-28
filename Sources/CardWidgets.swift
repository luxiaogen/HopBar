// CardWidgets.swift — 状态卡片用到的小部件：指标块、节点标签、延迟折线、快捷操作栏
//
// 全部是 AppKit 自绘，嵌在 NSMenuItem.view 里使用。颜色一律用系统语义色，
// 浅色 / 深色菜单下自动适配。
import AppKit

extension NSColor {
    // 在绘制时解析外观，避免打开菜单或切换主题后沿用旧的前景色。
    static let hopBarDetailColor = NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return NSColor(white: dark ? 1 : 0, alpha: 0.62)
    }
}

// MARK: - 状态圆点

final class DotView: NSView {
    var color: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)).fill()
    }
}

// MARK: - 节点标签

final class NodeLabel: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        font = .systemFont(ofSize: 11, weight: .medium)
        textColor = .labelColor
        lineBreakMode = .byTruncatingMiddle
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ text: String) {
        stringValue = text
        toolTip = text
        isHidden = text.isEmpty
    }
}

// MARK: - 指标块

/// 三行：标题 / 数值 / 补充行。
/// 补充行始终占位，保证三个指标块等高、内容变化时菜单不跳。
final class MetricView: NSStackView {
    let caption = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "—")
    private let subText = NSTextField(labelWithString: " ")
    /// 设置后整个指标块可点击（用于点击复制出口 IP）。
    /// 菜单里的视图不一定按常规响应链收到 mouseUp，用手势识别器更可靠。
    var onClick: (() -> Void)? {
        didSet {
            guard onClick != nil, gestureRecognizers.isEmpty else { return }
            addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
        }
    }

    init(title: String, font: NSFont) {
        super.init(frame: .zero)
        caption.stringValue = title
        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .hopBarDetailColor
        value.font = font
        value.lineBreakMode = .byTruncatingMiddle
        value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let numberLine = NSView()
        numberLine.addSubview(value)
        value.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            numberLine.heightAnchor.constraint(equalToConstant: 23),
            value.leadingAnchor.constraint(equalTo: numberLine.leadingAnchor),
            value.trailingAnchor.constraint(equalTo: numberLine.trailingAnchor),
            value.firstBaselineAnchor.constraint(equalTo: numberLine.topAnchor, constant: 18),
        ])
        subText.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        subText.textColor = .hopBarDetailColor
        subText.lineBreakMode = .byTruncatingTail
        subText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subText.heightAnchor.constraint(equalToConstant: 16).isActive = true
        orientation = .vertical
        alignment = .leading
        spacing = 1
        addArrangedSubview(caption)
        addArrangedSubview(numberLine)
        numberLine.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        addArrangedSubview(subText)
        for label in [caption, subText] {
            label.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func set(_ text: String, color: NSColor = .labelColor) {
        value.stringValue = text
        value.textColor = color
    }

    func setSub(_ text: String, mark: NSColor? = nil) {
        let line = NSMutableAttributedString(string: text.isEmpty ? " " : text, attributes: [
            .font: subText.font!, .foregroundColor: NSColor.hopBarDetailColor
        ])
        if let mark, let first = text.first {
            line.addAttribute(.foregroundColor, value: mark, range: NSRange(location: 0, length: String(first).utf16.count))
        }
        subText.attributedStringValue = line
    }

    @objc private func clicked() { onClick?() }
}

// MARK: - 延迟折线

/// 延迟折线：横轴是时间（最近 1 小时，不足则按已有跨度），纵轴是毫秒。
/// 失败的探测画成贯穿全高的浅红色背景带，一眼能看出什么时候断过。
/// 折线保持直线段，不做平滑——平滑会削掉真实尖刺、凭空画出不存在的起伏。
final class SparklineView: NSView {
    private(set) var scaleMax = 100
    var samples: [ProbeSample] = [] {
        didSet {
            // 纵轴上限用 95 分位，避免单个尖刺压平整条曲线。
            let values = samples.compactMap(\.ms).sorted()
            let p95 = values.isEmpty ? 1 : values[min(values.count - 1, Int(Double(values.count) * 0.95))]
            scaleMax = max(100, Int(Double(p95) * 1.25))
            needsDisplay = true
        }
    }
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
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.hopBarDetailColor])
            hint.draw(at: NSPoint(x: box.midX - hint.size().width / 2,
                                  y: box.midY - hint.size().height / 2))
            return
        }
        NSGraphicsContext.saveGraphicsState()
        bg.addClip()   // 背景带与折线都不超出圆角
        defer { NSGraphicsContext.restoreGraphicsState() }

        let now = Date()
        let span = max(300, now.timeIntervalSince(first))   // 至少按 5 分钟铺开，避免刚启动时拉得很稀
        let start = now.addingTimeInterval(-span)
        func x(_ d: Date) -> CGFloat {
            box.minX + 4 + CGFloat(d.timeIntervalSince(start) / span) * (box.width - 8)
        }

        let top = Double(scaleMax)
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

        // 按失败点切成若干连续段，保留断点。
        var segments: [[NSPoint]] = [[]]
        for s in samples {
            if let ms = s.ms {
                segments[segments.count - 1].append(NSPoint(x: x(s.at), y: y(ms)))
            } else if !(segments.last?.isEmpty ?? true) {
                segments.append([])
            }
        }
        let accent = NSColor.controlAccentColor
        let path = NSBezierPath()
        path.lineWidth = 1.4
        path.lineJoinStyle = .round
        for pts in segments where !pts.isEmpty {
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.line(to: p) }
        }
        accent.setStroke()
        path.stroke()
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
            b.font = .systemFont(ofSize: 12)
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
