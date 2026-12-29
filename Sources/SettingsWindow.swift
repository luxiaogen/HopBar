// SettingsWindow.swift — 图形化设置窗口
//
// - 侧栏导航：连接设置 / 监控对象 / 探测 / 提醒 / 自动干预（与 settings.conf 的分节一一对应）；
// - 即改即生效：每次改动先用 Settings.Field.set 校验，通过才写入，错误就地标红、不写盘；
// - 输入框空着时显示灰色示例；每项右侧信息按钮悬停/点击看完整说明与示例；
// - 路径项：「自动」勾选 + 输入框 + 「浏览…」，旁边实时显示检测结果；
// - 被监控节点 / 前置节点 / 代理组：从内核读出列表做下拉，内核连不上时照样可手填。
//
// 所有项都由 Settings.fields 驱动生成，新增设置项无需改这里。
// 设置文件仍是唯一的存储：窗口改的是它，外部用文本编辑器改了也会同步回窗口。
import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate,
    NSTextFieldDelegate, NSComboBoxDelegate {

    enum Kind {
        case text, number, flag, list, exitURLs, aiSelection
        case path(directory: Bool)
        case pathList
        case node, group
    }

    static func kind(for field: Settings.Field) -> Kind {
        switch field.key {
        case "内核socket", "内核程序": return .path(directory: false)
        case "Verge配置目录": return .path(directory: true)
        case "备用socket": return .pathList
        case "被监控节点", "前置节点", "降级备用节点": return .node
        case "代理组": return .group
        case "期望出口IP": return .list
        case "出口校验地址": return .exitURLs
        case "AI监控组合": return .aiSelection
        default: break
        }
        // 其余按默认值的形态推断：开关 / 数字 / 普通文本。
        let v = field.get(Config())
        if v == "是" || v == "否" { return .flag }
        if Double(v) != nil { return .number }
        return .text
    }

    private static let guide = "使用指南"
    private static let sections = Settings.sections.map(\.name) + [guide]
    private static let icons: [String: String] = [
        guide: "book",
        "检测路径": "network",
        "监控对象": "scope",
        "探测": "waveform.path.ecg",
        "提醒": "bell.badge",
        "自动干预": "wand.and.stars",
    ]

    /// 一行设置项的全部控件。
    private final class Row {
        let field: Settings.Field
        let kind: Kind
        let example: String
        var input: NSTextField?          // NSComboBox 也是 NSTextField 的子类
        var autoBox: NSButton?
        var toggle: NSSwitch?
        var aiSelection: NSPopUpButton?
        let status = NSTextField(wrappingLabelWithString: "")
        /// 校验错误（优先显示）与异步检测结果，分开存，免得互相覆盖。
        var error: String?
        var check: (text: String, color: NSColor)?
        /// 「自动」模式下程序实际找到的路径，显示在可复制的只读框里。
        var autoResolved: String?

        init(field: Settings.Field) {
            self.field = field
            self.kind = SettingsWindowController.kind(for: field)
            self.example = Settings.examples[field.key] ?? ""
        }
    }

    private let getConfig: () -> Config
    private let onApply: (Config) -> Void
    private let onOpenTextFile: () -> Void
    private var rows: [Row] = []
    private var applyTimer: Timer?
    private var checkTimer: Timer?
    private var checkGeneration = 0
    /// 最近一次从内核读到的节点信息；nil = 还没读到 / 内核连不上。
    private var kernel: KernelInfo?

    private struct KernelInfo {
        var nodes: [String] = []
        var fronts: [String: String] = [:]                 // 节点 → 它的 dialer-proxy
        var groups: [String: (now: String, all: [String])] = [:]
    }

    private static let pageSize = NSSize(width: 876, height: 666)
    private var pages: [NSScrollView] = []
    private var navigation: [NSButton] = []
    private var details: [NSButton: NSStackView] = [:]
    private let connection = SettingsWindowController.label("正在检查…", 13, .medium)
    private let repairFiles = SettingsWindowController.label("正在检查…", 13, .medium)
    private let backupNote = SettingsWindowController.label("", 12, .regular, .hopBarDetailColor)

    private static func pageTitle(_ section: String) -> String {
        section == "检测路径" ? "连接设置" : section
    }

    private var entries: [NSBox] = []
    private let saveNote = NSTextField(labelWithString: "通过校验后自动保存")

    init(getConfig: @escaping () -> Config,
         onApply: @escaping (Config) -> Void,
         onOpenTextFile: @escaping () -> Void) {
        self.getConfig = getConfig
        self.onApply = onApply
        self.onOpenTextFile = onOpenTextFile
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.pageSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        super.init(window: window)
        window.contentMinSize = NSSize(width: 744, height: 510)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.isMovableByWindowBackground = true
        let root = window.contentView!
        let sidebar = NSStackView()
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 4
        sidebar.edgeInsets = NSEdgeInsets(top: 46, left: 12, bottom: 20, right: 12)
        let logo = NSImageView(image: NSApp.applicationIconImage)
        logo.widthAnchor.constraint(equalToConstant: 38).isActive = true
        logo.heightAnchor.constraint(equalToConstant: 38).isActive = true
        let brand = NSStackView(views: [logo, Self.label("HopBar", 18, .bold)])
        brand.edgeInsets.left = 6
        sidebar.addArrangedSubview(brand)
        sidebar.setCustomSpacing(24, after: brand)
        for (index, section) in Self.sections.enumerated() {
            if section == Self.guide { sidebar.addArrangedSubview(NSView()) }
            let title = Self.pageTitle(section)
            let button = NSButton(title: "  " + title, target: self, action: #selector(selectPage(_:)))
            button.image = Self.sidebarIcon(Self.icons[section] ?? "gearshape")
            button.imagePosition = .imageLeading
            button.tag = index
            button.isBordered = false
            button.alignment = .left
            button.imageHugsTitle = true
            button.setAccessibilityLabel(title)
            button.keyEquivalent = String(index + 1)
            let entry = Self.panel(button, inset: 12, vertical: 0, radius: 8)
            entry.widthAnchor.constraint(equalToConstant: 154).isActive = true
            entry.heightAnchor.constraint(equalToConstant: 36).isActive = true
            sidebar.addArrangedSubview(entry)
            navigation.append(button)
            entries.append(entry)
            let page = buildPage(section)
            pages.append(page)
            root.addSubview(page)
        }
        let openText = NSButton(title: "  打开配置文件", target: self, action: #selector(openTextFile))
        openText.image = Self.sidebarIcon("doc.plaintext")
        openText.alignment = .left
        openText.imageHugsTitle = true
        openText.imagePosition = .imageLeading
        openText.isBordered = false
        openText.font = .systemFont(ofSize: 13)
        openText.toolTip = Config.fileURL.path
        let fileEntry = Self.panel(openText, inset: 12, vertical: 0, radius: 8)
        fileEntry.fillColor = .clear
        fileEntry.widthAnchor.constraint(equalToConstant: 154).isActive = true
        fileEntry.heightAnchor.constraint(equalToConstant: 36).isActive = true
        sidebar.addArrangedSubview(fileEntry)
        let divider = NSBox()
        divider.boxType = .separator
        saveNote.font = .systemFont(ofSize: 12)
        saveNote.textColor = .hopBarDetailColor
        let foot = NSStackView(views: [saveNote, NSView()])
        for v in [sidebar, divider, foot] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 178),
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            foot.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 30),
            foot.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -30),
            foot.heightAnchor.constraint(equalToConstant: 44),
            foot.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for page in pages {
            NSLayoutConstraint.activate([
                page.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
                page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                page.topAnchor.constraint(equalTo: root.topAnchor, constant: 26),
                page.bottomAnchor.constraint(equalTo: foot.topAnchor),
            ])
        }
        selectPage(navigation[0])
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    func prepareForDisplay(guide: Bool) {
        if guide {
            selectPage(navigation.last!)
        } else if !pages.last!.isHidden {
            selectPage(navigation[0])
        }
    }

    @objc private func selectPage(_ sender: NSButton) {
        window?.makeFirstResponder(nil)
        for (index, button) in navigation.enumerated() {
            let selected = index == sender.tag
            pages[index].isHidden = !selected
            button.setAccessibilitySelected(selected)
            button.contentTintColor = .labelColor
            button.font = .systemFont(ofSize: 14, weight: selected ? .semibold : .regular)
            entries[index].fillColor = selected
                ? NSColor.controlAccentColor.withAlphaComponent(0.18) : .clear
        }
        let section = Self.sections[sender.tag]
        saveNote.isHidden = section == Self.guide
        window?.title = "HopBar · " + Self.pageTitle(section)
        window?.recalculateKeyViewLoop()
    }

    // 给宽窄不同的 SF Symbols 留同一列，侧栏标题从同一位置开始。
    private static func sidebarIcon(_ name: String) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) else { return nil }
        let image = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
            symbol.draw(at: NSPoint(x: floor(rect.midX - symbol.size.width / 2),
                                   y: floor(rect.midY - symbol.size.height / 2)),
                        from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func label(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                              _ color: NSColor = .labelColor) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        return label
    }

    private static func panel(_ content: NSView, inset: CGFloat, vertical: CGFloat, radius: CGFloat) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.borderWidth = 0
        box.fillColor = .controlBackgroundColor
        box.cornerRadius = radius
        box.contentViewMargins = .zero
        let parent = box.contentView!
        parent.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            content.topAnchor.constraint(equalTo: parent.topAnchor, constant: vertical),
            content.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -vertical),
        ])
        return box
    }

    // 组标题以组内第一个字段为索引，配置文件保留原有节名与顺序。
    private static let groupTitles = [
        "本地代理端口": "出口 IP 校验", "内核socket": "连接路径", "Verge配置目录": "链路自愈所需文件",
        "被监控节点": "节点与代理组", "期望出口IP": "出口与连接校验",
        "探测间隔秒": "检查频率", "延迟超时毫秒": "延迟测试", "出口校验超时秒": "出口 IP 校验",
        "连续失败判定次数": "异常判定", "系统通知": "通知与菜单栏",
        "稳定提醒秒数": "恢复与提醒间隔", "自动降级": "遇到问题时",
        "降级备用节点": "切换备用节点", "前置关键字": "修复前置节点",
    ]

    private static let descriptions = [
        guide: "点屏幕顶部菜单栏的 H 图标，查看流量是否经过前置节点。",
        "检测路径": "HopBar 会自动连接 Clash Verge。连接正常时，无需手动设置。",
        "监控对象": "选择链路的最后一跳作为被监控节点，再核对前置节点和出口 IP。",
        "探测": "HopBar 会定时访问外部网站，检查连接延迟和出口 IP。通常无需调整。",
        "提醒": "选择如何接收提醒。免打扰期间，菜单栏仍会显示连接状态。",
        "自动干预": "如果只想监控连接，请保持这两个开关关闭。",
    ]

    private func buildPage(_ section: String) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let heading = Self.label(section == Self.guide ? "欢迎使用 HopBar" : Self.pageTitle(section), 23, .bold)
        let intro = Self.label(Self.descriptions[section] ?? "", 13, .regular, .hopBarDetailColor)
        if section == "自动干预" {
            intro.stringValue = "⚠︎ " + intro.stringValue
            intro.textColor = .labelColor
        }
        let stack = NSStackView(views: [heading, intro])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(4, after: heading)
        intro.cell?.usesSingleLineMode = false
        intro.maximumNumberOfLines = 0
        intro.lineBreakMode = .byWordWrapping
        intro.cell?.wraps = true
        intro.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -60).isActive = true
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 30, bottom: section == "提醒" ? 32 : 16, right: 30)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let fields = Settings.fields.filter { $0.section == section }
        if section == Self.guide {
            addGuide(to: stack)
        } else if section == "检测路径" {
            addConnectionSummary(to: stack)
            addFields(fields.filter { $0.key == "本地代理端口" }, to: stack)
            addDetails("高级路径设置", fields: fields.filter { $0.key != "本地代理端口" },
                       note: "可手动指定文件位置，或添加备用连接路径。", to: stack, status: backupNote)
        } else if let options = Self.basicOptions[section] {
            addFields(fields.filter { options.keys.contains($0.key) }, to: stack)
            addDetails(options.title, fields: fields.filter { !options.keys.contains($0.key) },
                       note: options.note, to: stack)
        } else {
            addFields(fields, to: stack)
        }
        doc.addSubview(stack)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        return scroll
    }

    private func groupBox(on stack: NSStackView, spacing: CGFloat) -> NSStackView {
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = spacing
        let box = Self.panel(content, inset: 16, vertical: 12, radius: 12)
        stack.addArrangedSubview(box)
        box.widthAnchor.constraint(equalTo: stack.widthAnchor,
                                   constant: -stack.edgeInsets.left - stack.edgeInsets.right).isActive = true
        return content
    }

    private func appendRow(_ line: NSStackView, to group: NSStackView) {
        if !group.arrangedSubviews.isEmpty {
            let divider = NSBox()
            divider.boxType = .separator
            group.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
        }
        group.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
    }

    private func addGuide(to stack: NSStackView) {
        stack.setCustomSpacing(22, after: stack.arrangedSubviews.last!)
        let route = NSStackView()
        route.distribution = .equalSpacing
        for (icon, title) in [("laptopcomputer", "本机"), ("arrow.triangle.branch", "前置节点"),
                              ("server.rack", "末端节点"), ("globe", "出口 IP")] {
            if !route.arrangedSubviews.isEmpty {
                route.addArrangedSubview(Self.label("→", 17, .medium, .hopBarDetailColor))
            }
            let image = NSImageView()
            image.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            image.contentTintColor = .controlAccentColor
            route.addArrangedSubview(NSStackView(views: [image, Self.label(title, 13, .medium)]))
        }
        let diagram = Self.panel(route, inset: 18, vertical: 15, radius: 12)
        stack.addArrangedSubview(diagram)
        diagram.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -60).isActive = true
        stack.setCustomSpacing(22, after: diagram)
        stack.addArrangedSubview(Self.label("第一次检测", 15, .semibold))
        let steps = groupBox(on: stack, spacing: 14)
        let instructions: [(title: String, body: String, section: String?)] = [
            ("启动 Clash Verge", "先在 Clash Verge 里选用一条已配置的代理链。打开连接设置，确认显示「已连接」，并核对本地代理端口。", "检测路径"),
            ("选择要监控的链路", "把最后一跳选为「被监控节点」，核对前置节点和代理组。将服务商提供的出口 IP 填入「期望出口 IP」。", "监控对象"),
            ("打开网页，检查结果", "用这条链路访问网页，加载时点菜单栏 H → 检测。看到「链路已验证」，说明出口匹配，观测到的连接都经过了前置。", nil)
        ]
        for (index, step) in instructions.enumerated() {
            let number = Self.label(String(index + 1), 18, .semibold, .controlAccentColor)
            number.alignment = .center
            number.widthAnchor.constraint(equalToConstant: 24).isActive = true
            let detail = NSTextField(wrappingLabelWithString: step.body)
            detail.textColor = .hopBarDetailColor
            detail.font = .systemFont(ofSize: 13)
            let text = NSStackView(views: [Self.label(step.title, 14, .semibold), detail])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 5
            detail.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
            let row = NSStackView(views: [number, text])
            row.spacing = 12
            if let section = step.section, let target = Self.sections.firstIndex(of: section) {
                let action = NSButton(title: Self.pageTitle(section), target: self, action: #selector(selectPage(_:)))
                action.tag = target
                action.setContentHuggingPriority(.required, for: .horizontal)
                action.setContentCompressionResistancePriority(.required, for: .horizontal)
                row.addArrangedSubview(action)
            }
            appendRow(row, to: steps)
        }
        stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(Self.label("显示「链路空闲」？用这条链路播放视频，再点「检测」。", 13, .medium))
        stack.addArrangedSubview(Self.label("探测会访问外部测速和 IP 查询服务。自动降级和链路自愈默认关闭。", 12, .regular, .hopBarDetailColor))
    }

    private func addConnectionSummary(to stack: NSStackView) {
        stack.setCustomSpacing(20, after: stack.arrangedSubviews.last!)
        stack.addArrangedSubview(Self.label("本机连接", 14, .semibold))
        let group = groupBox(on: stack, spacing: 14)
        for (icon, name, note, status) in [
            ("network", "Clash Verge", "读取代理节点和代理组", connection),
            ("wrench.and.screwdriver", "链路自愈文件", "仅自动修复时需要", repairFiles)
        ] {
            let image = NSImageView()
            image.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
            image.symbolConfiguration = .init(pointSize: 17, weight: .medium)
            image.contentTintColor = .secondaryLabelColor
            image.widthAnchor.constraint(equalToConstant: 26).isActive = true
            let text = NSStackView(views: [Self.label(name, 14, .medium),
                                          Self.label(note, 12, .regular, .hopBarDetailColor)])
            text.orientation = .vertical
            text.alignment = .leading
            text.spacing = 4
            status.cell?.usesSingleLineMode = false
            status.alignment = .right
            status.maximumNumberOfLines = 0
            status.lineBreakMode = .byWordWrapping
            status.cell?.wraps = true
            status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let line = NSStackView(views: [image, text, NSView(), status])
            line.spacing = 8
            appendRow(line, to: group)
        }
    }

    private static let basicOptions: [String: (keys: Set<String>, title: String, note: String)] = [
        "探测": (["探测间隔秒", "出口校验间隔秒"], "高级探测设置", "AI 出口监控、测试网址、超时和异常判定。"),
        "提醒": (["系统通知", "提示音", "菜单栏显示延迟", "免打扰时段"], "高级提醒设置", "恢复后多久提醒、重复提醒间隔和唤醒后的静默时间。"),
        "自动干预": (["自动降级", "允许链路自愈"], "切换与修复条件", "可先查看备用节点和触发条件，展开不会启用自动操作。"),
    ]

    private func addDetails(_ title: String, fields: [Settings.Field], note: String,
                            to stack: NSStackView, status: NSTextField? = nil) {
        stack.setCustomSpacing(20, after: stack.arrangedSubviews.last!)
        let disclosure = NSButton(title: title, target: self, action: #selector(toggleDetails(_:)))
        disclosure.setAccessibilityRole(.disclosureTriangle)
        disclosure.setAccessibilityLabel(title)
        disclosure.bezelStyle = .rounded
        disclosure.controlSize = .large
        disclosure.contentTintColor = .controlAccentColor
        disclosure.font = .systemFont(ofSize: 14, weight: .medium)
        disclosure.imagePosition = .imageLeading
        let line = NSStackView(views: [disclosure])
        if let status { line.addArrangedSubview(status) }
        stack.addArrangedSubview(line)
        stack.addArrangedSubview(Self.label(note, 12, .regular, .hopBarDetailColor))
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        stack.addArrangedSubview(content)
        content.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -60).isActive = true
        addFields(fields, to: content)
        details[disclosure] = content
        setExpanded(false, for: disclosure)
    }

    @objc private func toggleDetails(_ sender: NSButton) {
        window?.makeFirstResponder(nil)
        setExpanded(!sender.isAccessibilityExpanded(), for: sender)
        window?.recalculateKeyViewLoop()
    }

    private func setExpanded(_ expanded: Bool, for disclosure: NSButton) {
        details[disclosure]?.isHidden = !expanded
        disclosure.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right",
                                   accessibilityDescription: nil)
        disclosure.setAccessibilityExpanded(expanded)
    }

    private func addFields(_ fields: [Settings.Field], to stack: NSStackView) {
        var group: NSStackView?
        for field in fields {
            let title = Self.groupTitles[field.key]
            if title != nil || group == nil {
                let gap: CGFloat = field.section == "提醒" || field.section == "探测" ? 16 : 20
                if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(gap, after: last) }
                stack.addArrangedSubview(Self.label(title ?? field.section, 14, .semibold))
                group = groupBox(on: stack, spacing: fields.count <= 5 ? 12 : 8)
            }
            let row = Row(field: field)
            rows.append(row)
            let (name, control, help) = makeRow(row)
            let line = NSStackView(views: [name, control, help])
            line.alignment = .top
            line.spacing = 12
            name.widthAnchor.constraint(equalToConstant: 116).isActive = true
            help.trailingAnchor.constraint(equalTo: line.trailingAnchor).isActive = true
            control.trailingAnchor.constraint(equalTo: help.leadingAnchor, constant: -12).isActive = true
            appendRow(line, to: group!)
        }
    }

    // 仅解释含义容易混淆的阈值，详细规则仍由右侧说明按钮提供。
    private static let numberHints = [
        "连续失败判定次数": "达到此次数才判为超时",
        "延迟偏高毫秒": "超过此值时标记为延迟偏高",
        "稳定提醒秒数": "节点稳定后提醒你切回",
        "超时恢复观察秒": "超时恢复后先观察再判断",
        "稳定提醒冷却分钟": "两次切回提醒的最短间隔",
        "唤醒静默秒": "唤醒后暂不发送通知",
        "降级触发秒": "持续超时后切到备用节点",
        "恢复切回秒": "恢复并保持稳定后切回",
    ]

    private static let titles = [
        "探测间隔秒": "测量连接延迟", "出口校验间隔秒": "核对出口 IP",
        "系统通知": "异常时发通知", "提示音": "播放提示音",
        "自动降级": "自动切换节点", "允许链路自愈": "自动修复链路",
        "降级备用节点": "备用节点", "降级触发秒": "持续超时", "恢复切回秒": "恢复后等待",
        "稳定提醒秒数": "切回提醒", "稳定提醒冷却分钟": "提醒间隔", "唤醒静默秒": "唤醒后静默",
    ]

    private func makeRow(_ row: Row) -> (NSView, NSView, NSView) {
        let id = NSUserInterfaceItemIdentifier(row.field.key)
        let (defaultName, unit) = Settings.displayName(row.field.key)
        let name = Self.titles[row.field.key] ?? defaultName
        let placeholder = row.field.key == "备用socket" ? "可选，例如 ~/mihomo/mihomo.sock"
            : row.example.isEmpty ? "" : "例如 \(row.example)"

        // 左列：名称（与输入框首行对齐）
        let label = NSTextField(labelWithString: name)
        label.alignment = .left
        label.font = .systemFont(ofSize: 13, weight: .regular)
        let labelBox = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        labelBox.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: labelBox.topAnchor, constant: 3),
            label.trailingAnchor.constraint(lessThanOrEqualTo: labelBox.trailingAnchor),
            label.leadingAnchor.constraint(equalTo: labelBox.leadingAnchor),
            labelBox.bottomAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor),
        ])

        // 中列：控件
        var controls: [NSView] = []
        func textField(_ tf: NSTextField = NSTextField()) -> NSTextField {
            tf.placeholderString = placeholder
            tf.setAccessibilityLabel(name)
            tf.delegate = self
            tf.identifier = id
            tf.font = .systemFont(ofSize: 13)
            tf.lineBreakMode = .byTruncatingMiddle
            tf.cell?.usesSingleLineMode = true
            tf.toolTip = placeholder
            row.input = tf
            return tf
        }

        switch row.kind {
        case .flag:
            let sw = NSSwitch()
            sw.setAccessibilityLabel(name)
            sw.target = self
            sw.action = #selector(switchChanged(_:))
            sw.identifier = id
            row.toggle = sw
            controls = [sw]
            if row.field.key == "检查AI出口" {
                controls.append(Self.label("每分钟更新一次，在菜单栏显示国家码", 12, .regular, .hopBarDetailColor))
            }
            if row.field.key == "允许链路自愈" || row.field.key == "自动降级" {
                let effect = row.field.key == "自动降级" ? "持续超时后切到备用节点，恢复后切回" : "前置丢失时改写并重载 Clash Verge 配置"
                controls.append(Self.label(effect, 12, .regular, .hopBarDetailColor))
            }

        case .aiSelection:
            let popup = NSPopUpButton()
            popup.addItems(withTitles: AIService.allCases.map(\.selectionTitle))
            popup.setAccessibilityLabel(name)
            popup.identifier = id
            popup.target = self
            popup.action = #selector(switchChanged(_:))
            row.aiSelection = popup
            controls = [popup]

        case .number:
            let tf = textField()
            tf.alignment = .right
            tf.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            tf.widthAnchor.constraint(equalToConstant: 90).isActive = true
            let interval = row.field.key == "探测间隔秒" || row.field.key == "出口校验间隔秒"
            if interval { controls.append(Self.label("每", 13, .regular, .hopBarDetailColor)) }
            controls.append(tf)
            if let unit {
                let u = NSTextField(labelWithString: interval ? unit + "一次" : unit)
                u.textColor = .hopBarDetailColor
                controls.append(u)
            }
            if let hint = Self.numberHints[row.field.key] {
                controls.append(Self.label(hint, 12, .regular, .hopBarDetailColor))
            }

        case .path:
            let auto = NSButton(checkboxWithTitle: "自动", target: self, action: #selector(autoChanged(_:)))
            auto.identifier = id
            row.autoBox = auto
            let tf = textField()
            let browse = NSButton(title: "浏览…", target: self, action: #selector(browse(_:)))
            browse.identifier = id
            browse.bezelStyle = .rounded
            browse.controlSize = .small
            controls = [auto, tf, browse]

        case .pathList:
            let tf = textField()
            let browse = NSButton(title: "添加…", target: self, action: #selector(browse(_:)))
            browse.identifier = id
            browse.bezelStyle = .rounded
            browse.controlSize = .small
            controls = [tf, browse]

        case .node, .group:
            let cb = NSComboBox()
            cb.completes = true
            cb.numberOfVisibleItems = 14
            cb.usesDataSource = false
            _ = textField(cb)
            controls = [cb]

        case .exitURLs:
            let tf = textField(ExitURLField())
            tf.cell?.usesSingleLineMode = false
            tf.cell?.isScrollable = false
            tf.cell?.wraps = true
            tf.maximumNumberOfLines = 0
            tf.lineBreakMode = .byCharWrapping
            tf.placeholderString = "每行一个网址，按顺序尝试"
            tf.toolTip = tf.placeholderString
            controls = [tf]

        case .text, .list:
            controls = [textField()]
        }

        let line = NSStackView(views: controls)
        line.orientation = .horizontal
        line.spacing = 8
        line.alignment = .centerY
        if let tf = row.input, row.kind.stretches {
            tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
            tf.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        row.status.font = .systemFont(ofSize: 12)
        row.status.textColor = .hopBarDetailColor
        row.status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.status.isHidden = true
        row.status.isSelectable = true      // 路径之类的检测结果可以直接选中复制

        let column = NSStackView(views: [line, row.status])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.setContentHuggingPriority(.init(1), for: .horizontal)
        column.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        row.status.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        if row.kind.stretches {
            line.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }

        // 右列：信息按钮
        let help = NSButton(title: "", target: self, action: #selector(showHelp(_:)))
        help.isBordered = false
        help.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: name + "说明")
        help.contentTintColor = .secondaryLabelColor
        help.widthAnchor.constraint(equalToConstant: 24).isActive = true
        help.heightAnchor.constraint(equalToConstant: 23).isActive = true
        help.identifier = id
        help.toolTip = helpText(row)

        return (labelBox, column, help)
    }

    // MARK: - 取值 / 回填

    private func row(for sender: Any?) -> Row? {
        guard let id = (sender as? NSView)?.identifier?.rawValue else { return nil }
        return rows.first { $0.field.key == id }
    }

    /// 控件当前代表的设置值（与设置文件里写的形式一致）。
    private func value(of row: Row) -> String {
        switch row.kind {
        case .flag:
            return Settings.boolText(row.toggle?.state == .on)
        case .aiSelection:
            return row.aiSelection?.titleOfSelectedItem ?? ""
        case .path:
            if row.autoBox?.state == .on { return Settings.autoWord }
            return row.input?.stringValue ?? ""
        case .exitURLs:
            // 配置文件仍用单行逗号列表，换行仅用于窗口编辑。
            return (row.input?.stringValue ?? "").components(separatedBy: .newlines).joined(separator: ",")
        default:
            return row.input?.stringValue ?? ""
        }
    }

    /// 按配置回填所有控件。正在输入的那一项跳过，免得把用户敲了一半的内容冲掉。
    func refresh(from cfg: Config) {
        let editing = (window?.firstResponder as? NSTextView)?.delegate as? NSTextField
        for row in rows {
            if let editing, editing === row.input, editing.isEditable { continue }
            let v = row.field.get(cfg)
            switch row.kind {
            case .flag:
                row.toggle?.state = Settings.parseBool(v) == true ? .on : .off
            case .aiSelection:
                row.aiSelection?.selectItem(withTitle: v)
            case .exitURLs:
                row.input?.stringValue = cfg.exitCheckURLs.joined(separator: "\n")
            case .path:
                let auto = Settings.isAuto(v)
                row.autoBox?.state = auto ? .on : .off
                row.input?.stringValue = auto ? "" : v
                updateAutoAppearance(row)
            default:
                row.input?.stringValue = v
            }
            _ = validate(row)
        }
        scheduleChecks(delay: 0.05)
    }

    private func updateAutoAppearance(_ row: Row) {
        guard case .path = row.kind, let tf = row.input else { return }
        let auto = row.autoBox?.state == .on
        tf.isEditable = !auto
        tf.isSelectable = true
        tf.cell?.usesSingleLineMode = !auto
        tf.cell?.isScrollable = !auto
        tf.cell?.wraps = auto
        tf.lineBreakMode = auto ? .byWordWrapping : .byTruncatingMiddle
        tf.isBezeled = !auto
        tf.drawsBackground = !auto
        tf.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        if auto {
            tf.stringValue = row.autoResolved ?? ""
            tf.placeholderString = row.check == nil ? "正在查找…" : "未找到"
            tf.toolTip = row.autoResolved
        } else {
            tf.placeholderString = row.example.isEmpty ? "" : "例如 \(row.example)"
            tf.toolTip = tf.stringValue
        }
    }

    // MARK: - 校验

    /// 用设置项自身的解析规则校验；不通过就标红。返回是否可以保存。
    @discardableResult
    private func validate(_ row: Row) -> Bool {
        var probe = getConfig()
        let raw = value(of: row)
        if let why = row.field.set(&probe, raw) {
            row.error = "✗ \(why)" + (row.example.isEmpty ? "" : "（示例：\(row.example)）")
        } else {
            row.error = nil
        }
        // 本地规则类提示随输入即时更新；其余项的提示来自异步检测，这里不动。
        if Self.localHintKeys.contains(row.field.key) {
            row.check = row.error == nil ? localHint(row, raw) : nil
        }
        renderStatus(row)
        return row.error == nil
    }

    /// 不需要访问外部就能给出的提示（由本地规则决定，不与异步检测结果冲突）。
    private static let localHintKeys: Set<String> = [
        "期望出口IP", "家宽socket地址", "延迟测试地址", "出口校验地址", "AI监控组合",
        "免打扰时段", "稳定提醒秒数", "延迟偏高毫秒", "稳定提醒冷却分钟", "唤醒静默秒",
    ]

    private func localHint(_ row: Row, _ raw: String) -> (text: String, color: NSColor)? {
        let v = Settings.unquote(raw)
        switch row.field.key {
        case "AI监控组合":
            guard let service = AIService.allCases.first(where: { $0.selectionTitle == v }),
                  service.traceHost == nil else { return nil }
            return ("\(service.rawValue) 仅观察连接和直连风险，国家码仅代表 Codex。", .hopBarDetailColor)
        case "期望出口IP":
            let list = Settings.parseList(v)
            if list.isEmpty { return ("未填写时只显示实测 IP，无法确认出口是否匹配", .secondaryLabelColor) }
            let bad = list.filter { !Self.looksLikeIP($0) }
            return bad.isEmpty ? ("多个 IP 用逗号分隔，匹配任意一个即可", .secondaryLabelColor) : ("⚠︎ 这些看起来不像 IP：\(bad.joined(separator: "、"))", .systemOrange)
        case "家宽socket地址":
            return (v.isEmpty ? "自动识别末端地址。多个节点共用前置时，请填写 IP 和端口。" : "按此 IP 和端口识别连接，留空则自动识别", .secondaryLabelColor)
        case "延迟测试地址", "出口校验地址":
            let bad = Settings.parseList(v).filter { !$0.hasPrefix("http://") && !$0.hasPrefix("https://") }
            return bad.isEmpty ? nil : ("⚠︎ 应以 http:// 或 https:// 开头", .systemOrange)
        case "免打扰时段":
            guard let (a, b) = QuietHours.parse(v) else {
                return v.isEmpty ? ("未启用", .secondaryLabelColor) : nil
            }
            let fmt = { (m: Int) in String(format: "%02d:%02d", m / 60, m % 60) }
            return ("每天 \(fmt(a)) 至\(b <= a ? "次日 " : "")\(fmt(b)) 不弹通知、不响提示音"
                    + (QuietHours.contains(v) ? "（此刻正处于免打扰）" : ""), .secondaryLabelColor)
        case "稳定提醒秒数", "延迟偏高毫秒", "稳定提醒冷却分钟", "唤醒静默秒":
            return Double(v) == 0 ? ("设为 0 时关闭", .secondaryLabelColor) : nil
        default:
            return nil
        }
    }

    private static func looksLikeIP(_ s: String) -> Bool {
        if s.contains(":") { return s.allSatisfy { $0.isHexDigit || $0 == ":" } }
        let parts = s.split(separator: ".")
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    private func renderStatus(_ row: Row) {
        let text = row.error ?? row.check?.text ?? ""
        let color = row.error == nil ? row.check?.color : .systemRed
        showStatus(text, in: row.status, color: color)
        row.input?.textColor = row.error == nil ? .labelColor : .systemRed
        row.status.isHidden = text.isEmpty
    }

    private func showStatus(_ text: String, in label: NSTextField, color: NSColor?) {
        let prominent = label === connection || label === repairFiles || color == .systemRed || color == .systemOrange
        let status = NSMutableAttributedString(string: text, attributes: [
            .foregroundColor: prominent ? NSColor.labelColor : NSColor.hopBarDetailColor,
            .font: label.font!
        ])
        if let color, let mark = text.first, "✓⚠︎✗".contains(mark) {
            status.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: String(mark).utf16.count))
        }
        label.attributedStringValue = status
    }

    // MARK: - 保存（即改即生效）

    private func apply(_ row: Row) {
        guard validate(row) else { return }
        var cfg = getConfig()
        let before = row.field.get(cfg)
        _ = row.field.set(&cfg, value(of: row))
        guard row.field.get(cfg) != before else { return }   // 语义没变就不写盘
        onApply(cfg)
        saveNote.stringValue = "已保存 · \(Text.clock(Date()))"
        scheduleChecks()
    }

    private func scheduleApply(_ row: Row) {
        applyTimer?.invalidate()
        applyTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            self?.apply(row)
        }
    }

    // MARK: - 控件事件

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard case .exitURLs = row(for: control)?.kind,
              commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
        textView.insertNewlineIgnoringFieldEditor(nil)
        return true
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let row = row(for: obj.object) else { return }
        if case .exitURLs = row.kind { row.input?.invalidateIntrinsicContentSize() }
        if validate(row) { scheduleApply(row) }
        scheduleChecks()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let row = row(for: obj.object) else { return }
        applyTimer?.invalidate()
        apply(row)
        if case .exitURLs = row.kind {
            row.input?.stringValue = getConfig().exitCheckURLs.joined(separator: "\n")
        }
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let row = row(for: notification.object) else { return }
        // 选择事件发生时 stringValue 还没更新，下一轮再取。
        DispatchQueue.main.async { [weak self] in self?.apply(row) }
    }

    @objc private func switchChanged(_ sender: NSControl) {
        guard let row = row(for: sender) else { return }
        apply(row)
    }

    @objc private func autoChanged(_ sender: NSButton) {
        guard let row = row(for: sender) else { return }
        if sender.state == .off, let found = row.autoResolved, row.input?.stringValue.isEmpty == true {
            // 从「自动」切到手填：先把程序当前找到的路径填进去，用户在此基础上改更方便。
            row.input?.stringValue = found
        }
        updateAutoAppearance(row)
        if sender.state == .off { window?.makeFirstResponder(row.input) }
        apply(row)
    }

    @objc private func browse(_ sender: NSButton) {
        guard let row = row(for: sender), let window else { return }
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true   // 允许进到 Clash Verge.app 里面选内核程序
        panel.allowsMultipleSelection = false
        if case .path(let dir) = row.kind {
            panel.canChooseDirectories = dir
            panel.canChooseFiles = !dir
        } else {
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
        }
        let current = Settings.expandPath(row.autoResolved ?? row.input?.stringValue ?? "")
        if !current.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        panel.message = "选择「\(Settings.displayName(row.field.key).name)」"
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let self else { return }
            let path = url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            if case .pathList = row.kind {
                var list = Settings.parseList(row.input?.stringValue ?? "")
                if !list.contains(path) { list.append(path) }
                row.input?.stringValue = Settings.listText(list)
            } else {
                row.autoBox?.state = .off
                row.input?.stringValue = path
                self.updateAutoAppearance(row)
            }
            self.apply(row)
        }
    }

    @objc private func showHelp(_ sender: NSButton) {
        guard let row = row(for: sender) else { return }
        let label = NSTextField(wrappingLabelWithString: helpText(row))
        label.font = .systemFont(ofSize: 12)
        label.preferredMaxLayoutWidth = 340
        label.isSelectable = true
        label.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            label.widthAnchor.constraint(equalToConstant: 340),
        ])
        let vc = NSViewController()
        vc.view = box
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentViewController = vc
        pop.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    private func helpText(_ row: Row) -> String {
        if case .exitURLs = row.kind {
            return "每行填写一个返回出口 IP 的网址。第一个地址不可用时，按顺序尝试下一行。也可粘贴逗号分隔的地址。"
        }
        var text = row.field.help.joined(separator: "\n")
        if !row.example.isEmpty { text += "\n\n示例：\(row.example)" }
        text += "\n设置文件中的名称：\(row.field.key)"
        return text
    }

    @objc private func openTextFile() {
        onOpenTextFile()
    }

    func windowWillClose(_ notification: Notification) {
        for button in details.keys { setExpanded(false, for: button) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // 程序在后台可能自己改过设置（例如换了前置节点），回到窗口时同步一次。
        refresh(from: getConfig())
    }

    // MARK: - 异步检测（路径是否可用、内核里有哪些节点）

    private func scheduleChecks(delay: TimeInterval = 0.5) {
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.runChecks()
        }
    }

    private func runChecks() {
        guard window?.isVisible == true else { return }
        checkGeneration += 1
        let generation = checkGeneration
        // 以「界面上当前的值」为准做检测（写错的项 set 会失败、保留原值）。
        var cfg = getConfig()
        for row in rows { _ = row.field.set(&cfg, value(of: row)) }
        if !cfg.socketSetting.isEmpty { cfg.mihomoSocket = Settings.expandPath(cfg.socketSetting) }
        let probeCfg = cfg

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.check(probeCfg)
            DispatchQueue.main.async {
                guard let self, generation == self.checkGeneration else { return }
                self.adopt(result, cfg: probeCfg)
            }
        }
    }

    private struct CheckResult {
        var messages: [String: (text: String, color: NSColor)] = [:]
        var autoPaths: [String: String] = [:]
        var kernel: KernelInfo?
        var usingFallback = false
        var missingBackup = false
    }

    /// 在后台线程执行：只读文件属性、调一次内核 /version 与 /proxies、探一下本地代理口。
    private static func check(_ cfg: Config) -> CheckResult {
        var r = CheckResult()
        let fm = FileManager.default
        let ok = NSColor.systemGreen, bad = NSColor.systemRed, warn = NSColor.systemOrange

        // 内核 socket
        var liveSocket: String?
        if cfg.socketSetting.isEmpty {
            if let found = cfg.resolveSocket(preferred: cfg.mihomoSocket) {
                liveSocket = found
                r.autoPaths["内核socket"] = found
                let v = MihomoClient(socket: found).version().map { "，内核 \($0)" } ?? ""
                r.messages["内核socket"] = ("✓ 已连接\(v)", ok)
            } else {
                r.messages["内核socket"] = ("✗ 已知位置都没有可用的 socket（Clash Verge 没在运行？）", bad)
            }
        } else {
            let p = Settings.expandPath(cfg.socketSetting)
            if !fm.fileExists(atPath: p) {
                r.messages["内核socket"] = ("✗ 文件不存在：\(p)", bad)
            } else if let v = MihomoClient(socket: p).version() {
                liveSocket = p
                r.messages["内核socket"] = ("✓ 已连接，内核 \(v)", ok)
            } else {
                r.messages["内核socket"] = ("✗ 文件存在，但连不上内核（权限不足或内核未运行）", bad)
            }
            if liveSocket == nil, let fallback = cfg.resolveSocket(preferred: "") {
                liveSocket = fallback
                r.usingFallback = true
                r.messages["内核socket"]!.text += "；运行时会临时改用 \(fallback)"
            }
        }

        // 备用 socket
        let extras = cfg.socketExtraCandidates.map(Settings.expandPath)
        if extras.isEmpty {
            r.messages["备用socket"] = ("多个路径用逗号分隔", .secondaryLabelColor)
        } else {
            let missing = extras.filter { !fm.fileExists(atPath: $0) }
            r.missingBackup = !missing.isEmpty
            r.messages["备用socket"] = missing.isEmpty
                ? ("✓ \(extras.count) 个文件都存在", ok)
                : ("⚠︎ 不存在：\(missing.joined(separator: "、"))（不影响使用，只是用不上）", warn)
        }

        // Verge 配置目录
        if let home = ChainRepair.configHome(cfg) {
            r.autoPaths["Verge配置目录"] = home.path
            r.messages["Verge配置目录"] = (cfg.vergeDirSetting.isEmpty
                ? "✓ 已找到 clash-verge.yaml" : "✓ 目录有效（含 clash-verge.yaml）", ok)
        } else {
            r.messages["Verge配置目录"] = cfg.vergeDirSetting.isEmpty
                ? ("⚠︎ 没找到 Clash Verge 配置目录：不影响监控，只是链路自愈不可用", warn)
                : ("✗ 这个目录里没有 clash-verge.yaml", bad)
        }

        // 内核程序
        if let bin = ChainRepair.mihomoBinary(cfg) {
            r.autoPaths["内核程序"] = bin
            r.messages["内核程序"] = ("✓ 可执行", ok)
        } else {
            r.messages["内核程序"] = cfg.mihomoBinSetting.isEmpty
                ? ("⚠︎ 没找到：不影响监控，链路自愈时跳过语法预校验", warn)
                : ("✗ 文件不存在或不可执行", bad)
        }

        // 本地代理端口
        if cfg.proxyPort > 0 {
            let nc = Exec.run("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(cfg.proxyPort)], timeout: 3)
            r.messages["本地代理端口"] = nc.ok
                ? ("✓ 端口可连接", ok)
                : ("✗ 连不上此端口，请核对 Clash Verge 的混合代理端口", bad)
        } else {
            r.messages["本地代理端口"] = ("端口设为 0，已关闭出口 IP 校验", .secondaryLabelColor)
        }

        // 内核里的节点与代理组
        if let socket = liveSocket, let proxies = MihomoClient(socket: socket).proxies() {
            let groupTypes: Set<String> = ["Selector", "URLTest", "Fallback", "LoadBalance", "Relay"]
            let skipTypes: Set<String> = ["Direct", "Reject", "RejectDrop", "Compatible",
                                          "Pass", "PassRule", "Dns"]
            var info = KernelInfo()
            for (name, value) in proxies {
                guard let d = value as? [String: Any], let type = d["type"] as? String else { continue }
                if groupTypes.contains(type) {
                    info.groups[name] = (d["now"] as? String ?? "", d["all"] as? [String] ?? [])
                } else if !skipTypes.contains(type) {
                    info.nodes.append(name)
                    if let front = d["dialer-proxy"] as? String, !front.isEmpty { info.fronts[name] = front }
                }
            }
            info.nodes.sort()
            r.kernel = info
        }
        return r
    }

    private func adopt(_ result: CheckResult, cfg: Config) {
        kernel = result.kernel
        if result.kernel == nil {
            showStatus("⚠︎ 无法读取节点，请检查 Clash Verge", in: connection, color: .systemOrange)
        } else if result.usingFallback {
            showStatus("⚠︎ 已通过备用路径连接，请检查手动路径", in: connection, color: .systemOrange)
        } else {
            showStatus("✓ 已连接", in: connection, color: .systemGreen)
        }
        if result.autoPaths["Verge配置目录"] == nil {
            showStatus("⚠︎ 找不到配置文件，自愈不可用", in: repairFiles, color: .systemOrange)
        } else if result.autoPaths["内核程序"] == nil {
            showStatus("⚠︎ 缺少内核程序，自愈时跳过语法检查", in: repairFiles, color: .systemOrange)
        } else {
            showStatus("✓ 文件齐全", in: repairFiles, color: .systemGreen)
        }
        backupNote.stringValue = result.missingBackup ? "⚠︎ 部分备用路径不存在，请展开检查" : ""
        backupNote.isHidden = !result.missingBackup
        for row in rows {
            if let msg = result.messages[row.field.key] { row.check = msg }
            if case .path = row.kind {
                row.autoResolved = result.autoPaths[row.field.key]
                if row.autoBox?.state == .on { updateAutoAppearance(row) }
            }
            if row.kind.isNodeLike { fillNodeRow(row, cfg: cfg) }
            renderStatus(row)
        }
    }

    private func fillNodeRow(_ row: Row, cfg: Config) {
        guard let cb = row.input as? NSComboBox else { return }
        guard let k = kernel else {
            row.check = ("暂时无法读取列表，可手动输入", .secondaryLabelColor)
            return
        }
        // 下拉列表
        let items: [String]
        switch row.field.key {
        case "代理组":
            // 含被监控节点的组排在前面
            items = k.groups.keys.sorted {
                let a = k.groups[$0]!.all.contains(cfg.chainNode), b = k.groups[$1]!.all.contains(cfg.chainNode)
                return a != b ? a : $0 < $1
            }
        case "前置节点":
            items = k.nodes + k.groups.keys.sorted()
        case "被监控节点":
            // 已配置 dialer-proxy 的链式节点排在前面
            items = k.nodes.sorted {
                let a = k.fronts[$0] != nil, b = k.fronts[$1] != nil
                return a != b ? a : $0 < $1
            }
        default:
            items = k.nodes
        }
        if (cb.objectValues as? [String]) != items {
            cb.removeAllItems()
            cb.addItems(withObjectValues: items)
        }

        // 状态
        let v = Settings.unquote(cb.stringValue)
        let ok = NSColor.systemGreen, warn = NSColor.systemOrange
        switch row.field.key {
        case "被监控节点":
            if v.isEmpty {
                row.check = ("⚠︎ 请选择末端节点，或从菜单栏「更多」重新探测链路并写入设置", warn)
            } else if !k.nodes.contains(v) {
                row.check = ("⚠︎ 找不到此节点，请核对名称或从列表重新选择", warn)
            } else if let front = k.fronts[v] {
                row.check = ("✓ 已配置前置节点 \(front)", ok)
            } else {
                row.check = ("⚠︎ 此节点未设置前置，请在 Clash Verge 的「链式代理」中添加", warn)
            }
        case "前置节点":
            if v.isEmpty {
                row.check = ("留空则使用 Clash Verge 中的前置节点", .secondaryLabelColor)
            } else if !k.nodes.contains(v) && k.groups[v] == nil {
                row.check = ("⚠︎ 找不到前置节点或代理组，请核对名称", warn)
            } else if let live = k.fronts[cfg.chainNode], live != v {
                row.check = ("⚠︎ 「\(cfg.chainNode)」实际使用「\(live)」作前置，运行时会自动更新", warn)
            } else {
                row.check = ("✓ 已找到此节点", ok)
            }
        case "代理组":
            if v.isEmpty {
                row.check = ("留空则自动查找包含被监控节点的代理组", .secondaryLabelColor)
            } else if let g = k.groups[v] {
                if g.now.isEmpty {
                    row.check = ("⚠︎ 未读到代理组的当前选择", warn)
                } else if g.now == cfg.chainNode {
                    row.check = ("✓ 已选中被监控节点 \(g.now)", ok)
                } else if !cfg.chainNode.isEmpty, !g.all.contains(cfg.chainNode), k.groups[g.now] == nil {
                    row.check = ("⚠︎ 当前组不包含「\(cfg.chainNode)」，请选择其他代理组", warn)
                } else {
                    row.check = ("当前选中 \(g.now)", .secondaryLabelColor)
                }
            } else {
                row.check = ("⚠︎ 未找到该代理组，请从列表中重新选择", warn)
            }
        default: // 降级备用节点
            if v.isEmpty {
                row.check = ("留空时使用前置节点", .secondaryLabelColor)
            } else {
                row.check = k.nodes.contains(v) ? ("✓ 已找到此节点", ok) : ("⚠︎ 找不到此节点，请重新选择", warn)
            }
        }
    }
}

private extension SettingsWindowController.Kind {
    /// 输入框是否拉满整列宽度（数字、开关保持紧凑）。
    var stretches: Bool {
        switch self {
        case .flag, .number, .aiSelection: return false
        default: return true
        }
    }

    var isNodeLike: Bool {
        switch self {
        case .node, .group: return true
        default: return false
        }
    }
}

/// 按实际可用宽度计算长网址折行后的高度。
private final class ExitURLField: NSTextField {
    override var intrinsicContentSize: NSSize {
        guard bounds.width > 0, let cell else { return super.intrinsicContentSize }
        let area = NSRect(x: 0, y: 0, width: bounds.width, height: .greatestFiniteMagnitude)
        return NSSize(width: NSView.noIntrinsicMetric, height: cell.cellSize(forBounds: area).height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != bounds.width
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }
}

/// 让滚动内容从顶部开始排。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
