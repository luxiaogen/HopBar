import AppKit

/// 子菜单只展示本轮快照。IP 和复制操作始终来自同一条记录。
enum AIExitMenu {
    private static let contentWidth = StatusCardView.width - 32
    private static let valueWidth = contentWidth - 92

    static func populate(_ menu: NSMenu, report: AIReport?, paused: Bool,
                         pasteboard: NSPasteboard = .general) {
        guard let report, !paused else {
            add([label(paused ? "已暂停，恢复自动探测后再检查" : "正在通过本机代理检测…")], to: menu)
            return
        }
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
                }
            } else if service.traceHost == nil {
                let status: NSView = report.network.direct(service) ? warning("检测到直连") : label("仅观察连接", color: .hopBarDetailColor)
                rows.append(line([name, status, NSView()]))
                rows.append(label("无法确认此服务的出口 IP，国家码仅代表 Codex。", size: 12, color: .hopBarDetailColor))
            } else {
                let direct = report.network.direct(service)
                rows.append(line([name, warning(direct ? "检测到直连" : "未测到出口"), NSView()]))
                rows.append(label(direct ? "已跳过网站检测，请检查代理规则。" : "请检查本机代理，稍后会自动重试。"))
            }
            let nodes = report.network.nodes[service]?.sorted().joined(separator: "\n")
            let fallback = report.network.canReadConnections ? "暂无活动连接" : "无法读取连接表"
            let value = wrapping(nodes ?? fallback, width: valueWidth)
            value.toolTip = nodes ?? name.toolTip
            rows.append(line([caption("观测到的节点"), value]))
            add(rows, to: menu)
            menu.addItem(.separator())
        }
        let tun = report.network.tun.map { $0 ? "已开启" : "未开启" } ?? "状态未知"
        let checked = label("上次检查 \(Text.clock(report.checkedAt))  ·  每分钟更新", size: 12, color: .hopBarDetailColor)
        let tunnel = label("TUN \(tun)", size: 12, color: .hopBarDetailColor)
        let note = label("网站检测结果可能与应用的实际出口不同。", size: 12, color: .hopBarDetailColor)
        add([line([checked, NSView(), tunnel]), note], to: menu)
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
