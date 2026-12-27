// SettingsWindow.swift — 图形化设置窗口
//
// - 顶部图标标签页：检测路径 / 监控对象 / 探测 / 提醒 / 自动干预（与 settings.conf 的分节一一对应）；
// - 即改即生效：每次改动先用 Settings.Field.set 校验，通过才写入，错误就地标红、不写盘；
// - 输入框空着时显示灰色示例；每项右侧「?」悬停/点击看完整说明与示例；
// - 路径项：「自动」勾选 + 输入框 + 「浏览…」，旁边实时显示检测结果；
// - 被监控节点 / 前置节点 / 代理组：从内核读出列表做下拉，内核连不上时照样可手填。
//
// 所有项都由 Settings.fields 驱动生成，新增设置项无需改这里。
// 设置文件仍是唯一的存储：窗口改的是它，外部用文本编辑器改了也会同步回窗口。
import AppKit

final class SettingsWindowController: NSWindowController, NSWindowDelegate,
    NSTextFieldDelegate, NSComboBoxDelegate {

    enum Kind {
        case text, number, flag, list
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
        case "期望出口IP", "出口校验地址": return .list
        default: break
        }
        // 其余按默认值的形态推断：开关 / 数字 / 普通文本。
        let v = field.get(Config())
        if v == "是" || v == "否" { return .flag }
        if Double(v) != nil { return .number }
        return .text
    }

    private static let icons: [String: String] = [
        "检测路径": "folder.badge.gearshape",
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
        let status = NSTextField(wrappingLabelWithString: "")
        /// 校验错误（优先显示）与异步检测结果，分开存，免得互相覆盖。
        var error: String?
        var check: (text: String, color: NSColor)?
        /// 「自动」模式下程序实际找到的路径，显示在灰掉的输入框里。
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

    private static let pageSize = NSSize(width: 720, height: 560)
    private static let controlWidth: CGFloat = 430

    init(getConfig: @escaping () -> Config,
         onApply: @escaping (Config) -> Void,
         onOpenTextFile: @escaping () -> Void) {
        self.getConfig = getConfig
        self.onApply = onApply
        self.onOpenTextFile = onOpenTextFile

        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        let window = NSWindow(contentViewController: tabs)
        super.init(window: window)

        for section in Settings.sections {
            let vc = NSViewController()
            vc.view = buildPage(section)
            vc.title = section.name
            vc.preferredContentSize = Self.pageSize
            let item = NSTabViewItem(viewController: vc)
            item.label = section.name
            item.image = NSImage(systemSymbolName: Self.icons[section.name] ?? "gearshape",
                                 accessibilityDescription: section.name)
            tabs.addTabViewItem(item)
        }

        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.title = "HopBar · 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(Self.pageSize)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    // MARK: - 页面

    private func buildPage(_ section: (name: String, help: [String])) -> NSView {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.pageSize))

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        let intro = NSTextField(wrappingLabelWithString: section.help.joined(separator: "\n"))
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor

        let grid = NSGridView(numberOfColumns: 3, rows: 0)
        grid.columnSpacing = 10
        grid.rowSpacing = 16
        grid.rowAlignment = .none

        for field in Settings.fields where field.section == section.name {
            let row = Row(field: field)
            rows.append(row)
            let (label, control, help) = makeRow(row)
            let gridRow = grid.addRow(with: [label, control, help])
            gridRow.yPlacement = .top
        }
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 150
        grid.column(at: 1).width = Self.controlWidth

        let stack = NSStackView(views: [intro, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        intro.preferredMaxLayoutWidth = Self.pageSize.width - 48
        doc.addSubview(stack)
        scroll.documentView = doc

        // 底部：说明保存位置 + 文本编辑入口
        let footNote = NSTextField(labelWithString: "修改即时保存到 "
            + Config.fileURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
        footNote.font = .systemFont(ofSize: 11)
        footNote.textColor = .tertiaryLabelColor
        let openText = NSButton(title: "用文本编辑器打开", target: self, action: #selector(openTextFile))
        openText.bezelStyle = .inline
        openText.controlSize = .small
        let footer = NSStackView(views: [footNote, NSView(), openText])
        footer.orientation = .horizontal
        footer.edgeInsets = NSEdgeInsets(top: 8, left: 24, bottom: 10, right: 24)
        footer.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(scroll)
        root.addSubview(line)
        root.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: line.topAnchor),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        return root
    }

    private func makeRow(_ row: Row) -> (NSView, NSView, NSView) {
        let id = NSUserInterfaceItemIdentifier(row.field.key)
        let (name, unit) = Settings.displayName(row.field.key)
        let placeholder = row.example.isEmpty ? "" : "例如 \(row.example)"

        // 左列：名称（与输入框首行对齐）
        let label = NSTextField(labelWithString: name)
        label.alignment = .right
        label.font = .systemFont(ofSize: 13)
        let labelBox = NSView()
        label.translatesAutoresizingMaskIntoConstraints = false
        labelBox.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: labelBox.topAnchor, constant: 3),
            label.trailingAnchor.constraint(equalTo: labelBox.trailingAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: labelBox.leadingAnchor),
            labelBox.bottomAnchor.constraint(greaterThanOrEqualTo: label.bottomAnchor),
        ])

        // 中列：控件
        var controls: [NSView] = []
        func textField(_ tf: NSTextField = NSTextField()) -> NSTextField {
            tf.placeholderString = placeholder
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
            sw.target = self
            sw.action = #selector(switchChanged(_:))
            sw.identifier = id
            row.toggle = sw
            controls = [sw]

        case .number:
            let tf = textField()
            tf.alignment = .right
            tf.widthAnchor.constraint(equalToConstant: 110).isActive = true
            controls = [tf]
            if let unit {
                let u = NSTextField(labelWithString: unit)
                u.textColor = .secondaryLabelColor
                controls.append(u)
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

        case .text, .list:
            controls = [textField()]
        }

        let line = NSStackView(views: controls)
        line.orientation = .horizontal
        line.spacing = 8
        line.alignment = .centerY
        if let tf = row.input, row.kind.stretches {
            tf.setContentHuggingPriority(.defaultLow, for: .horizontal)
            line.widthAnchor.constraint(equalToConstant: Self.controlWidth).isActive = true
        }

        row.status.font = .systemFont(ofSize: 11)
        row.status.textColor = .secondaryLabelColor
        row.status.preferredMaxLayoutWidth = Self.controlWidth
        row.status.isHidden = true
        row.status.isSelectable = true      // 路径之类的检测结果可以直接选中复制

        let column = NSStackView(views: [line, row.status])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4

        // 右列：「?」
        let help = NSButton(title: "", target: self, action: #selector(showHelp(_:)))
        help.bezelStyle = .helpButton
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
        case .path:
            if row.autoBox?.state == .on { return Settings.autoWord }
            return row.input?.stringValue ?? ""
        default:
            return row.input?.stringValue ?? ""
        }
    }

    /// 按配置回填所有控件。正在输入的那一项跳过，免得把用户敲了一半的内容冲掉。
    func refresh(from cfg: Config) {
        let editing = (window?.firstResponder as? NSTextView)?.delegate as? NSTextField
        for row in rows {
            if let editing, editing === row.input { continue }
            let v = row.field.get(cfg)
            switch row.kind {
            case .flag:
                row.toggle?.state = Settings.parseBool(v) == true ? .on : .off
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
        tf.isEnabled = !auto
        if auto {
            tf.stringValue = ""
            tf.placeholderString = row.autoResolved.map { "自动：\($0)" } ?? "自动查找中…"
        } else {
            tf.placeholderString = row.example.isEmpty ? "" : "例如 \(row.example)"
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
        "期望出口IP", "家宽socket地址", "延迟测试地址", "出口校验地址",
        "免打扰时段", "稳定提醒秒数", "延迟偏高毫秒", "稳定提醒冷却分钟", "唤醒静默秒",
    ]

    private func localHint(_ row: Row, _ raw: String) -> (text: String, color: NSColor)? {
        let v = Settings.unquote(raw)
        switch row.field.key {
        case "期望出口IP":
            let list = Settings.parseList(v)
            if list.isEmpty { return ("留空仅展示实测 IP，无法验证出口", .secondaryLabelColor) }
            let bad = list.filter { !Self.looksLikeIP($0) }
            return bad.isEmpty ? nil : ("⚠︎ 这些看起来不像 IP：\(bad.joined(separator: "、"))", .systemOrange)
        case "家宽socket地址":
            return v.isEmpty ? ("留空 = 从连接表自动识别", .secondaryLabelColor) : nil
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
            return Double(v) == 0 ? ("0 = 关闭", .secondaryLabelColor) : nil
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
        if let error = row.error {
            row.status.stringValue = error
            row.status.textColor = .systemRed
            row.input?.textColor = .systemRed
        } else if let check = row.check {
            row.status.stringValue = check.text
            row.status.textColor = check.color
            row.input?.textColor = .labelColor
        } else {
            row.status.stringValue = ""
            row.input?.textColor = .labelColor
        }
        row.status.isHidden = row.status.stringValue.isEmpty
    }

    // MARK: - 保存（即改即生效）

    private func apply(_ row: Row) {
        guard validate(row) else { return }
        var cfg = getConfig()
        let before = row.field.get(cfg)
        _ = row.field.set(&cfg, value(of: row))
        guard row.field.get(cfg) != before else { return }   // 语义没变就不写盘
        onApply(cfg)
        window?.subtitle = "已保存 · \(Text.clock(Date()))"
        scheduleChecks()
    }

    private func scheduleApply(_ row: Row) {
        applyTimer?.invalidate()
        applyTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            self?.apply(row)
        }
    }

    // MARK: - 控件事件

    func controlTextDidChange(_ obj: Notification) {
        guard let row = row(for: obj.object) else { return }
        if validate(row) { scheduleApply(row) }
        scheduleChecks()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let row = row(for: obj.object) else { return }
        applyTimer?.invalidate()
        apply(row)
    }

    func comboBoxSelectionDidChange(_ notification: Notification) {
        guard let row = row(for: notification.object) else { return }
        // 选择事件发生时 stringValue 还没更新，下一轮再取。
        DispatchQueue.main.async { [weak self] in self?.apply(row) }
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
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
        var text = row.field.help.joined(separator: "\n")
        if !row.example.isEmpty { text += "\n\n示例：\(row.example)" }
        text += "\n设置文件中的名称：\(row.field.key)"
        return text
    }

    @objc private func openTextFile() {
        onOpenTextFile()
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
                r.messages["内核socket"] = ("✓ 已自动找到并连上\(v)", ok)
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
                r.messages["内核socket"]!.text += "；运行时会临时改用 \(fallback)"
            }
        }

        // 备用 socket
        let extras = cfg.socketExtraCandidates.map(Settings.expandPath)
        if extras.isEmpty {
            r.messages["备用socket"] = ("没有就留空", .secondaryLabelColor)
        } else {
            let missing = extras.filter { !fm.fileExists(atPath: $0) }
            r.messages["备用socket"] = missing.isEmpty
                ? ("✓ \(extras.count) 个文件都存在", ok)
                : ("⚠︎ 不存在：\(missing.joined(separator: "、"))（不影响使用，只是用不上）", warn)
        }

        // Verge 配置目录
        if let home = ChainRepair.configHome(cfg) {
            r.autoPaths["Verge配置目录"] = home.path
            r.messages["Verge配置目录"] = (cfg.vergeDirSetting.isEmpty
                ? "✓ 已自动找到（含 clash-verge.yaml）" : "✓ 目录有效（含 clash-verge.yaml）", ok)
        } else {
            r.messages["Verge配置目录"] = cfg.vergeDirSetting.isEmpty
                ? ("⚠︎ 没找到 Clash Verge 配置目录：不影响监控，只是链路自愈不可用", warn)
                : ("✗ 这个目录里没有 clash-verge.yaml", bad)
        }

        // 内核程序
        if let bin = ChainRepair.mihomoBinary(cfg) {
            r.autoPaths["内核程序"] = bin
            r.messages["内核程序"] = (cfg.mihomoBinSetting.isEmpty ? "✓ 已自动找到" : "✓ 可执行", ok)
        } else {
            r.messages["内核程序"] = cfg.mihomoBinSetting.isEmpty
                ? ("⚠︎ 没找到：不影响监控，链路自愈时跳过语法预校验", warn)
                : ("✗ 文件不存在或不可执行", bad)
        }

        // 本地代理端口
        if cfg.proxyPort > 0 {
            let nc = Exec.run("/usr/bin/nc", ["-z", "-G", "1", "127.0.0.1", String(cfg.proxyPort)], timeout: 3)
            r.messages["本地代理端口"] = nc.ok
                ? ("✓ 127.0.0.1:\(cfg.proxyPort) 正在监听", ok)
                : ("✗ 127.0.0.1:\(cfg.proxyPort) 没有在监听，出口 IP 校验会失败", bad)
        } else {
            r.messages["本地代理端口"] = ("0 = 不做出口 IP 校验", .secondaryLabelColor)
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
                    if name != "GLOBAL" {
                        info.groups[name] = (d["now"] as? String ?? "", d["all"] as? [String] ?? [])
                    }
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
            row.check = ("内核未连接，列不出节点；可直接手动输入", .secondaryLabelColor)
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
                row.check = ("⚠︎ 未指定，程序无法监控；可从下拉里选，或用菜单「设置 ▸ 重新自动探测链路」", warn)
            } else if !k.nodes.contains(v) {
                row.check = ("⚠︎ 内核里没有这个节点（名字要完全一致）", warn)
            } else if let front = k.fronts[v] {
                row.check = ("✓ 链式节点，当前前置：\(front)", ok)
            } else {
                row.check = ("⚠︎ 这个节点没有 dialer-proxy，链式代理未建立（请在 Clash Verge「链式代理」里设置前置）", warn)
            }
        case "前置节点":
            if v.isEmpty {
                row.check = ("留空 = 以内核实际的 dialer-proxy 为准", .secondaryLabelColor)
            } else if !k.nodes.contains(v) && k.groups[v] == nil {
                row.check = ("⚠︎ 内核里没有这个节点或前置组", warn)
            } else if let live = k.fronts[cfg.chainNode], live != v {
                row.check = ("⚠︎ 内核里「\(cfg.chainNode)」实际的前置是「\(live)」，程序运行时会自动改成它", warn)
            } else {
                row.check = ("✓ 内核中存在", ok)
            }
        case "代理组":
            if v.isEmpty {
                row.check = ("留空 = 自动找包含被监控节点的组", .secondaryLabelColor)
            } else if let g = k.groups[v] {
                let contains = cfg.chainNode.isEmpty || g.all.contains(cfg.chainNode)
                row.check = contains
                    ? ("✓ 当前选中：\(g.now.isEmpty ? "—" : g.now)" + (g.now == cfg.chainNode ? "（正在用被监控节点）" : ""), ok)
                    : ("⚠︎ 这个组里没有「\(cfg.chainNode)」", warn)
            } else {
                row.check = ("⚠︎ 内核里没有这个代理组", warn)
            }
        default: // 降级备用节点
            if v.isEmpty {
                row.check = ("留空 = 用前置节点", .secondaryLabelColor)
            } else {
                row.check = k.nodes.contains(v) ? ("✓ 内核中存在", ok) : ("⚠︎ 内核里没有这个节点", warn)
            }
        }
    }
}

private extension SettingsWindowController.Kind {
    /// 输入框是否拉满整列宽度（数字、开关保持紧凑）。
    var stretches: Bool {
        switch self {
        case .flag, .number: return false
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

/// 让滚动内容从顶部开始排。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
