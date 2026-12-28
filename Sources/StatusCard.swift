// StatusCard.swift — 菜单顶部的状态卡片（大字结论 + 链路拓扑 + 关键指标 + 近 1 小时延迟折线）
//
// 用到的小部件在 CardWidgets.swift。
//
// 作为 NSMenuItem.view 嵌进菜单。菜单展开期间探测结果仍会持续推送过来，
// 卡片原地刷新内容（不重建菜单，不会打断用户正在看的菜单）。
// 行数固定、宽度固定，避免内容变化时菜单尺寸跳动。
import AppKit

final class StatusCardView: NSView {
    static let width: CGFloat = 380

    private let dot = DotView()
    private let headline = StatusCardView.label(size: 16, weight: .semibold)
    private let duration = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    // 拓扑：本机 → 前置 → 末端 → 目标站
    private let chainHead = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    private let frontName = NodeLabel()
    private let frontArrow = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    private let nodeName = NodeLabel()
    private let chainTail = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    private let metricLatency = MetricView(title: "整段延迟", font: .monospacedDigitSystemFont(ofSize: 18, weight: .semibold))
    private let metricFront = MetricView(title: "本机 → 前置", font: .monospacedDigitSystemFont(ofSize: 14, weight: .medium))
    private let metricExit = MetricView(title: "出口 IP · 点击复制", font: .monospacedSystemFont(ofSize: 12, weight: .medium))
    private let sparkline = SparklineView()
    private let stats = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    private let historyTitle = StatusCardView.label(size: 11, weight: .medium, color: .hopBarDetailColor)
    private let footer = StatusCardView.label(size: 11, color: .hopBarDetailColor)
    private let note = StatusCardView.label(size: 12, color: .hopBarDetailColor)

    private var copiedUntil = Date.distantPast
    private var lastArgs: (Snapshot, Config, String, NSColor)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 10))
        note.maximumNumberOfLines = 2
        note.lineBreakMode = .byTruncatingTail
        note.preferredMaxLayoutWidth = Self.width - 32
        note.cell?.wraps = true
        chainHead.setContentCompressionResistancePriority(.required, for: .horizontal)
        frontArrow.setContentCompressionResistancePriority(.required, for: .horizontal)
        chainTail.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 两个长名称各保留可辨认的首尾，短名称按实际宽度显示。
        for name in [frontName, nodeName] {
            let readable = name.widthAnchor.constraint(greaterThanOrEqualToConstant: 100)
            readable.priority = .init(500)
            readable.isActive = true
        }
        headline.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        duration.lineBreakMode = .byTruncatingMiddle

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 12).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 12).isActive = true

        let top = NSStackView(views: [dot, headline, Self.spacer(), duration])
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 8
        top.alignment = .centerY

        let chain = NSStackView(views: [chainHead, frontName, frontArrow, nodeName, chainTail, Self.spacer()])
        chain.orientation = .horizontal
        chain.distribution = .fill
        chain.spacing = 4
        chain.alignment = .centerY

        let metrics = NSStackView(views: [metricLatency, metricFront, metricExit])
        metrics.orientation = .horizontal
        metrics.distribution = .fill
        metrics.alignment = .top
        metricLatency.widthAnchor.constraint(equalToConstant: 94).isActive = true
        metricFront.widthAnchor.constraint(equalToConstant: 104).isActive = true
        metrics.spacing = 8
        metricExit.onClick = { [weak self] in self?.copyExitIP() }

        sparkline.translatesAutoresizingMaskIntoConstraints = false
        sparkline.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let history = NSStackView(views: [historyTitle, Self.spacer(), footer])
        let divider = NSBox()
        divider.boxType = .separator
        let stack = NSStackView(views: [top, note, chain, divider, metrics, history, sparkline, stats])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: chain)
        stack.setCustomSpacing(10, after: divider)
        stack.setCustomSpacing(10, after: metrics)
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 8, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for v in [top, note, chain, divider, metrics, history, sparkline, stats] as [NSView] {
            v.widthAnchor.constraint(equalToConstant: Self.width - 32).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.width),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    /// 行内弹性占位：最先被拉伸、最先被压缩，保证两侧的文字按真实宽度显示。
    private static func spacer() -> NSView {
        let v = NSView()
        v.setContentHuggingPriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return v
    }

    private static func label(size: CGFloat, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(labelWithString: "")
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    private func copyExitIP() {
        guard let ip = lastArgs?.0.exitIP else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ip, forType: .string)
        copiedUntil = Date().addingTimeInterval(1.5)
        reapply()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.reapply() }
    }

    private func reapply() {
        guard let (snap, config, text, color) = lastArgs else { return }
        update(snapshot: snap, config: config, headline: text, color: color)
    }

    // MARK: 刷新

    func update(snapshot snap: Snapshot, config: Config, headline text: String, color: NSColor) {
        lastArgs = (snap, config, text, color)
        dot.color = color
        headline.stringValue = text
        headline.toolTip = text
        var since: [String] = []
        if let start = snap.stateSince, snap.state != .unknown {
            since.append("已持续 " + Text.duration(Date().timeIntervalSince(start)))
        }
        // 最近成功只在"此刻不通"时才是新信息；通的时候它永远是「几秒前」。
        if snap.latencyMs == nil, snap.lastOKAt != nil {
            since.append(Text.timeAgo(snap.lastOKAt) + "节点可达")
        }
        duration.stringValue = since.joined(separator: " · ")
        duration.toolTip = duration.stringValue

        updateChain(snap, config)
        updateMetrics(snap, config)

        // 历史统计与当前状态分开显示。
        sparkline.samples = snap.samples
        sparkline.slowMs = config.slowLatencyMs
        historyTitle.stringValue = snap.samples.count < 2 ? "近 1 小时" : "近 1 小时 · 图表上限 \(sparkline.scaleMax) ms"
        var summary: [String] = []
        if let a = snap.availability() {
            summary.append("节点成功率 " + String(format: a >= 0.999 ? "%.0f%%" : "%.1f%%", a * 100))
        }
        if let median = snap.medianLatency() { summary.append("中位 \(median) ms") }
        if !snap.samples.isEmpty {
            let fails = snap.samples.filter { $0.ms == nil }.count
            summary.append(fails > 0 ? "⚠︎ 失败 \(fails) 次" : "失败 0 次")
        }
        stats.stringValue = summary.isEmpty ? "暂无采样" : summary.joined(separator: "   ·   ")
        stats.toolTip = stats.stringValue

        // 备注：只放「此刻需要知道」的一句话；完整信息在「详情」子菜单与诊断摘要里。
        let route = snap.evidence.observation == .confirmed
            ? "\(snap.evidence.chained)/\(snap.evidence.total) 条连接经过前置" : snap.observationLabel
        note.stringValue = "节点\(snap.nodeLabel) · 出口\(snap.exitLabel) · \(route)"
            + (snap.lastError.map { "\n" + $0 } ?? "")
        note.toolTip = note.stringValue

        // 内核版本只在「详情」里看。
        footer.stringValue = snap.updatedAt.map { "上次探测 \(Text.clock($0))" } ?? "等待首次探测"

        layoutSubtreeIfNeeded()
        setFrameSize(fittingSize)
    }

    private func updateChain(_ snap: Snapshot, _ config: Config) {
        let front = snap.liveFrontNode.isEmpty ? config.frontNode : snap.liveFrontNode
        chainHead.stringValue = "本机 →"
        guard !config.chainNode.isEmpty else {
            chainHead.stringValue = "尚未指定被监控节点"
            for v in [frontName, nodeName] { v.set("") }
            frontArrow.isHidden = true
            chainTail.stringValue = ""
            return
        }
        nodeName.set(config.chainNode)
        if snap.chainConfigured, !front.isEmpty {
            frontName.set(front)
            frontArrow.isHidden = false
            frontArrow.stringValue = "→"
            chainTail.stringValue = "→ 目标站"
            chainTail.textColor = .hopBarDetailColor
        } else {
            frontName.set("")
            frontArrow.isHidden = true
            chainTail.stringValue = "⚠︎ 无前置，链式代理未建立"
            chainTail.textColor = .systemOrange
        }
    }

    private func updateMetrics(_ snap: Snapshot, _ config: Config) {
        if let ms = snap.latencyMs {
            let slow = config.slowLatencyMs > 0 && ms > config.slowLatencyMs
            metricLatency.set("\(ms) ms", color: slow ? .systemOrange : .labelColor)
            metricLatency.setSub(slow ? "偏高（>\(config.slowLatencyMs)）" : "")
        } else {
            metricLatency.set("—", color: .hopBarDetailColor)
            metricLatency.setSub("")
        }

        // 后段由整段减去前段估算。
        if snap.chainConfigured, let f = snap.frontLatencyMs {
            metricFront.set("\(f) ms")
            if let whole = snap.latencyMs {
                let rest = whole - f
                metricFront.setSub(rest < 0 ? "后段 ≈ 0 ms" : "后段 +\(rest) ms")
            } else {
                metricFront.setSub("")
            }
        } else {
            metricFront.set("—", color: .hopBarDetailColor)
            metricFront.setSub("")
        }

        metricExit.caption.stringValue = snap.exitIP == nil ? "出口 IP" : "出口 IP · 点击复制"
        metricExit.toolTip = snap.exitIP.map { "\($0) · 点击复制" }
        if let ip = snap.exitIP {
            metricExit.set(ip)
            if Date() < copiedUntil {
                metricExit.setSub("已复制")
            } else {
                // 程序只校验「与期望出口一致」，不判断 IP 纯净度，徽章措辞照实写。
                switch snap.exitIPMatches {
                case .some(true): metricExit.setSub("✓ 符合预期", mark: .systemGreen)
                case .some(false): metricExit.setSub("✗ 非期望出口", mark: .systemRed)
                case .none: metricExit.setSub("未核验")
                }
            }
        } else {
            metricExit.set(snap.exitLabel, color: .hopBarDetailColor)
            metricExit.setSub("")
        }
    }
}
