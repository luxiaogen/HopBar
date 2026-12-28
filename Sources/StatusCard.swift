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
    private let headline = StatusCardView.label(size: 14, weight: .semibold)
    private let duration = StatusCardView.label(size: 11, color: .secondaryLabelColor)
    // 拓扑：本机 → [前置] → [家宽节点] → 目标站，节点名做成胶囊
    private let chainHead = StatusCardView.label(size: 11, color: .secondaryLabelColor)
    private let frontPill = PillLabel()
    private let frontArrow = StatusCardView.label(size: 11, color: .secondaryLabelColor)
    private let nodePill = PillLabel()
    private let chainTail = StatusCardView.label(size: 11, color: .secondaryLabelColor)
    private let metricLatency = MetricView(title: "整段延迟")
    private let metricFront = MetricView(title: "本机→前置")
    private let metricExit = MetricView(title: "出口 IP · 点击复制", monospaced: true)
    private let sparkline = SparklineView()
    private let statAvailability = PillLabel()
    private let statMedian = PillLabel()
    private let statFailures = PillLabel()
    private let footer = StatusCardView.label(size: 10, color: .tertiaryLabelColor)
    private let note = StatusCardView.label(size: 11, color: .secondaryLabelColor)

    /// 点了复制之后，出口 IP 下方短暂显示「已复制」。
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
        chainTail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        frontPill.allowCompression()   // 前置节点名可能很长，只压它
        duration.setContentCompressionResistancePriority(.required, for: .horizontal)


        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 12).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 12).isActive = true

        let top = NSStackView(views: [dot, headline, Self.spacer(), duration])
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 8
        top.alignment = .centerY

        let chain = NSStackView(views: [chainHead, frontPill, frontArrow, nodePill, chainTail, Self.spacer()])
        chain.orientation = .horizontal
        chain.distribution = .fill
        chain.spacing = 4
        chain.alignment = .centerY

        let metrics = NSStackView(views: [metricLatency, metricFront, metricExit])
        metrics.orientation = .horizontal
        metrics.distribution = .fillEqually
        metrics.spacing = 8
        metricExit.toolTip = "点击复制出口 IP"
        metricExit.onClick = { [weak self] in self?.copyExitIP() }

        sparkline.translatesAutoresizingMaskIntoConstraints = false
        sparkline.heightAnchor.constraint(equalToConstant: 46).isActive = true

        let statsCaption = StatusCardView.label(size: 10, color: .secondaryLabelColor)
        statsCaption.stringValue = "近 1 小时"
        let stats = NSStackView(views: [statsCaption, statAvailability, statMedian, statFailures, Self.spacer()])
        stats.orientation = .horizontal
        stats.distribution = .fill
        stats.spacing = 6
        stats.alignment = .centerY

        let stack = NSStackView(views: [top, chain, metrics, sparkline, stats, note, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: chain)
        stack.setCustomSpacing(8, after: metrics)
        stack.setCustomSpacing(5, after: sparkline)
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 6, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for v in [top, chain, metrics, sparkline, stats, note] as [NSView] {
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

    /// 行内弹性占位：最先被拉伸、最先被压缩，保证两侧的文字与胶囊按真实宽度显示。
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
        var since: [String] = []
        if let start = snap.stateSince, snap.state != .unknown {
            since.append("已持续 " + Text.duration(Date().timeIntervalSince(start)))
        }
        // 最近成功只在"此刻不通"时才是新信息；通的时候它永远是「几秒前」。
        if snap.latencyMs == nil, snap.lastOKAt != nil {
            since.append(Text.timeAgo(snap.lastOKAt) + "节点可达")
        }
        duration.stringValue = since.joined(separator: " · ")

        updateChain(snap, config)
        updateMetrics(snap, config)

        // 折线 + 统计胶囊
        sparkline.samples = snap.samples
        sparkline.slowMs = config.slowLatencyMs
        if snap.samples.isEmpty {
            statAvailability.set("暂无采样")
            statMedian.set("")
            statFailures.set("")
        } else {
            if let a = snap.availability() {
                statAvailability.set("节点成功率 " + String(format: a >= 0.999 ? "%.0f%%" : "%.1f%%", a * 100))
            } else {
                statAvailability.set("")
            }
            statMedian.set(snap.medianLatency().map { "中位 \($0) ms" } ?? "")
            let fails = snap.samples.filter { $0.ms == nil }.count
            statFailures.set("失败 \(fails) 次", tint: fails > 0 ? .systemRed : nil)
        }

        // 备注：只放「此刻需要知道」的一句话；完整信息在「详情」子菜单与诊断摘要里。
        note.stringValue = "节点\(snap.nodeLabel) · 出口\(snap.exitLabel) · \(snap.observationLabel)"
            + (snap.lastError.map { "\n" + $0 } ?? "")
        note.isHidden = note.stringValue.isEmpty

        // 内核版本只在「详情」里看，卡片底部只留探测时间。
        footer.stringValue = "上次探测 \(Text.clock(snap.updatedAt))"

        layoutSubtreeIfNeeded()
        setFrameSize(fittingSize)
    }

    private func updateChain(_ snap: Snapshot, _ config: Config) {
        let front = snap.liveFrontNode.isEmpty ? config.frontNode : snap.liveFrontNode
        chainHead.stringValue = "本机 →"
        guard !config.chainNode.isEmpty else {
            chainHead.stringValue = "尚未指定被监控节点"
            for v in [frontPill, nodePill] { v.set("") }
            frontArrow.isHidden = true
            chainTail.stringValue = ""
            return
        }
        nodePill.set(config.chainNode)
        if snap.chainConfigured, !front.isEmpty {
            frontPill.set(front)
            frontArrow.isHidden = false
            frontArrow.stringValue = "→"
            chainTail.stringValue = "→ 目标站"
            chainTail.textColor = .secondaryLabelColor
        } else {
            frontPill.set("")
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
            metricLatency.set("—", color: .secondaryLabelColor)
            metricLatency.setSub("")
        }

        // 主数字只放前段；「整段 − 前段」作为次级灰字，焦点留给两个核心数字。
        if snap.chainConfigured, let f = snap.frontLatencyMs {
            metricFront.set("\(f) ms")
            if let whole = snap.latencyMs {
                let rest = whole - f
                metricFront.setSub(rest < 0 ? "后段 ≈ 0 ms" : "后段 +\(rest) ms")
            } else {
                metricFront.setSub("")
            }
        } else {
            metricFront.set("—", color: .secondaryLabelColor)
            metricFront.setSub("")
        }

        if let ip = snap.exitIP {
            metricExit.set(ip)
            if Date() < copiedUntil {
                metricExit.setSubPill("已复制", tint: .controlAccentColor)
            } else {
                // 程序只校验「与期望出口一致」，不判断 IP 纯净度，徽章措辞照实写。
                switch snap.exitIPMatches {
                case .some(true): metricExit.setSubPill("✓ 符合预期", tint: .systemGreen)
                case .some(false): metricExit.setSubPill("✗ 非期望出口", tint: .systemRed)
                case .none: metricExit.setSub("未核验")
                }
            }
        } else {
            metricExit.set(snap.exitLabel, color: .secondaryLabelColor)
            metricExit.setSub("")
        }
    }
}
