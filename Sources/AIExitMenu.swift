import AppKit

/// IP 和复制操作始终来自同一条记录。
enum AIExitMenu {
    private static let contentWidth = StatusCardView.width - 32
    private static let valueWidth = contentWidth - 92

    static func populate(_ menu: NSMenu, report: AIReport?, paused: Bool,
                         pasteboard: NSPasteboard = .general) {
        guard let report, !paused else {
            add([label(paused ? "已暂停，恢复自动探测后再检查" : "正在通过本机代理检测…")], to: menu)
            return
        }
        let risk = report.services.contains {
            report.network.direct($0) || report.mismatch($0) || report.baselineChange($0) != nil
        }
        let title: NSView = risk || report.unavailable != nil
            ? warning(report.headline) : label(report.headline, size: 14, weight: .semibold)
        var header = [title]
        if let advisory = report.network.advisory, report.unavailable == nil && !report.network.directMode {
            header.append(label(advisory, size: 12, color: .hopBarDetailColor))
        }
        add(header, to: menu)
        menu.addItem(.separator())
        for service in report.services {
            let name = label(service.rawValue, size: 15, weight: .semibold)
            name.toolTip = service.hosts.joined(separator: "\n")
            name.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
            var rows: [NSView] = []
            if let trace = report[service] {
                let time = label("\(trace.ms) ms", color: .hopBarDetailColor)
                time.toolTip = "网站请求耗时"
                let country = label("\(trace.name)  \(trace.code)", size: 14, weight: .medium)
                country.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                country.toolTip = country.stringValue
                rows.append(line([name, country, NSView(), time]))
                // 只在显示时提供 IPv6 分组间的换行机会，复制仍使用原始地址。
                let address = wrapping(trace.ip.replacingOccurrences(of: ":", with: ":\u{200B}"), width: valueWidth - 56)
                address.setAccessibilityLabel(trace.ip)
                address.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
                let copy = CopyIPButton(trace.ip, service: service, pasteboard: pasteboard)
                address.addGestureRecognizer(NSClickGestureRecognizer(target: copy, action: #selector(CopyIPButton.copyIP)))
                address.toolTip = copy.toolTip
                rows.append(line([caption("出口 IP"), address, copy]))
                if report.mismatch(service) {
                    rows.append(warning("与链路期望 IP 不同，请核对分流规则"))
                } else if let change = report.baselineChange(service) {
                    rows.append(warning(change))
                }
            } else if service.traceHost == nil {
                let status: NSView = report.network.direct(service) ? warning("检测到直连") : label("仅观察连接", color: .hopBarDetailColor)
                rows.append(line([name, status, NSView()]))
                rows.append(label("无法确认此服务的出口 IP，国家码仅代表 Codex。", size: 12, color: .hopBarDetailColor))
            } else if report.network.direct(service) {
                rows.append(line([name, warning("检测到直连"), NSView()]))
            } else if report.unavailable != nil || report.checkedAt == .distantPast {
                rows.append(line([name, label("等待检测", color: .hopBarDetailColor), NSView()]))
            } else {
                rows.append(line([name, warning("未测到出口，稍后自动重试"), NSView()]))
            }
            let nodes = report.network.nodes[service]?.sorted().joined(separator: "\n")
            let count = report.network.counts[service] ?? 0
            let fallback = report.network.canReadConnections ? (count == 0 ? "空闲" : "节点未知") : "无法读取连接表"
            let value = wrapping(nodes ?? fallback, width: valueWidth)
            value.toolTip = nodes ?? name.toolTip
            rows.append(line([caption(count > 0 ? "\(count) 条连接" : "当前状态"), value]))
            if let normal = report.baseline[service] {
                let saved = normal.code + (normal.ip == nil ? " · 只看国家" : " · 同时核对 IP")
                rows.append(line([caption("已记住"), label(saved, size: 12, color: .hopBarDetailColor)]))
            }
            add(rows, to: menu)
            menu.addItem(.separator())
        }
        let tun = report.network.tun.map { $0 ? "已开启" : "未开启" } ?? "状态未知"
        let checked = report.checkedAt == .distantPast ? "等待检测" : Text.clock(report.checkedAt)
        let timing = label("连接每 2 秒更新  ·  出口检测 \(checked)", size: 12, color: .hopBarDetailColor)
        timing.toolTip = "每分钟检测一次网站出口。仅统计相关域名，应用的实际出口可能不同。"
        add([line([timing, NSView(), label("TUN \(tun)", size: 12, color: .hopBarDetailColor)])], to: menu)
    }

    private static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                              color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    private static func caption(_ text: String) -> NSTextField {
        let field = label(text, size: 12, color: .hopBarDetailColor)
        field.widthAnchor.constraint(equalToConstant: 84).isActive = true
        return field
    }

    private static func wrapping(_ text: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byWordWrapping
        field.preferredMaxLayoutWidth = width
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        return field
    }

    private static func warning(_ text: String) -> NSStackView {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "注意")
        icon.contentTintColor = .systemOrange
        return line([icon, label(text, weight: .medium)])
    }

    private static func line(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }

    private static func add(_ rows: [NSView], to menu: NSMenu) {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        stack.spacing = 8
        for row in rows { row.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true }
        stack.setFrameSize(stack.fittingSize)
        let item = NSMenuItem()
        item.view = stack
        menu.addItem(item)
    }
}

private final class CopyIPButton: NSButton {
    private let ip: String
    private let pasteboard: NSPasteboard

    init(_ ip: String, service: AIService, pasteboard: NSPasteboard) {
        self.ip = ip
        self.pasteboard = pasteboard
        super.init(frame: .zero)
        title = "复制"
        bezelStyle = .rounded
        controlSize = .small
        widthAnchor.constraint(equalToConstant: 48).isActive = true
        toolTip = "复制 \(service.rawValue) 出口 IP"
        setAccessibilityLabel(toolTip)
        target = self
        action = #selector(copyIP)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    @objc func copyIP() {
        pasteboard.clearContents()
        title = pasteboard.setString(ip, forType: .string) ? "已复制" : "失败"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.title = "复制" }
    }
}
