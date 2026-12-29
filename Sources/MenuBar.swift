// MenuBar.swift — 菜单栏界面
//
// 菜单结构：
//   [状态卡片]                  ← 结论 + 关键指标 + 近 1 小时延迟折线，展开期间实时刷新
//   [检测] [脱敏摘要] [ping0 复核] ← 快捷按钮行（⌘R / ⌘C 由隐藏菜单项承接）
//   详情 ▸  提醒 ▸  自动干预 ▸  设置 ▸
//   退出
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var engine: ProbeEngine!
    private var config: Config = .init()
    private var snapshot = Snapshot()
    private var lastNotifyAt = Date.distantPast
    private var lastNotifiedState: LinkState = .unknown
    /// 发出失败提醒的时刻，用于恢复提醒里写「中断了多久」。
    private var failureNotifiedAt: Date?
    /// 菜单开关关掉稳定提醒时记下的阈值，重新打开时原样恢复。
    private var reclaimSecBeforeOff: Double = 120
    private var chainReadySecBeforeOff: Double = 60
    /// 菜单只建一次，内容在 menuNeedsUpdate 里按最新快照重建，
    /// 避免定时刷新打断用户已展开的菜单。
    private let menu = NSMenu()
    private let card = StatusCardView()
    private lazy var quickBar = QuickActionBar(width: StatusCardView.width, actions: [
        .init(title: "检测", symbol: "arrow.clockwise", shortcut: "⌘R") { [weak self] in self?.probeNow() },
        .init(title: "复制脱敏摘要", symbol: "doc.on.doc", shortcut: "⌘C") { [weak self] in self?.copyDiagnostics() },
        .init(title: "ping0 复核", symbol: "safari", shortcut: "") { [weak self] in self?.openPing0() },
    ])
    private var menuOpen = false
    /// --trace：在多个时间点采样状态项窗口位置，用于判断"看不到图标"的成因。
    var traceEnabled = false

    /// 唤醒静默期截止时刻：刚唤醒时网络未就绪，此时的超时/离线都是误报。
    private var wakeGraceUntil = Date.distantPast
    /// 静默期内本该发出的失败提醒；静默期过后若状态仍是它，再补发。
    private var deferredAlert: LinkState?
    /// 设置文件热重载：上次看到的修改时间。
    private var settingsMTime: Date?
    private var settingsWatch: Timer?
    private var settingsWindow: SettingsWindowController?
    private var aiTimer: Timer?
    private var aiReport: AIReport?
    private var aiAlerts = AIAlerts()
    private var aiRevision = 0
    private var aiBusy = false
    private var readingConnections = false
    private var nextAIProbe = Date.distantPast
    private var invalidatedTraces = Set<AIService>()
    private var aiMenuOpen = false
    private var aiBaseline = AIReference.load()
    private weak var aiItem: NSMenuItem?

    // MARK: 生命周期

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.toolTip = "HopBar"
        if traceEnabled {
            renderStatusButton(snapshot)
            scheduleTrace()
            return
        }
        let firstLaunch = Config.settingsSource == nil
        let (resolved, notes) = Config.loadOrDetect()
        config = resolved
        // 首次启动时将旧配置另存到 HopBar 目录，旧应用仍可使用原文件。
        if (!notes.isEmpty && !config.chainNode.isEmpty)
            || !FileManager.default.fileExists(atPath: Config.fileURL.path) {
            try? config.save()
            if !notes.isEmpty { Log.info("自动探测配置：" + notes.joined(separator: " | ")) }
        }
        settingsMTime = Self.mtime(Config.fileURL)

        menu.autoenablesItems = false
        menu.delegate = self
        statusItem.menu = menu

        engine = ProbeEngine(config: config, allowIntervention: true)
        engine.onUpdate = { [weak self] snap in
            self?.syncFrontNode(from: snap)
            self?.adoptLearnings(snap)
            self?.noteChainLoss(snap)
            self?.render(snap)
        }
        engine.onTransition = { [weak self] old, new, snap in
            self?.handleTransition(from: old, to: new, snapshot: snap)
        }
        engine.onFailover = { [weak self] notice, snap in
            self?.handleFailover(notice: notice, snapshot: snap)
        }
        engine.start()
        startAIChecks()

        installMainMenu()
        observeSleepWake()
        watchSettingsFile()
        if !Config.lastWarnings.isEmpty {
            Notifier.post(title: "设置文件有 \(Config.lastWarnings.count) 处问题",
                          body: Config.lastWarnings.prefix(2).joined(separator: "\n"))
        }

        render(snapshot)
        if firstLaunch { openGuide() }
    }

    /// 在多个时间点采样状态项窗口，区分「一开始就在屏外」与「先出现后被移走」。
    private func scheduleTrace() {
        print("── 屏幕 ──")
        for screen in NSScreen.screens {
            print(String(format: "  %@  frame=(%.0f, %.0f) %.0fx%.0f",
                         screen.localizedName,
                         screen.frame.origin.x, screen.frame.origin.y,
                         screen.frame.width, screen.frame.height))
        }
        print("── 状态项窗口采样 ──")

        for t in [0.05, 0.30, 1.0, 2.0, 4.0, 7.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard let self else { return }
                let window = self.statusItem.button?.window
                let frame = window?.frame ?? .zero
                let screen = window?.screen?.localizedName ?? "nil"
                let visible = window?.occlusionState.contains(.visible) == true
                print(String(format: "  t=%.2fs  frame=(%.0f, %.0f)  %.0fx%.0f  screen=%@  occlusion=%@",
                             t, frame.origin.x, frame.origin.y,
                             frame.width, frame.height, screen, visible ? "visible" : "hidden"))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) {
            print("── 采样结束 ──")
            exit(0)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        aiTimer?.invalidate()
        engine?.stop()
    }

    // MARK: 睡眠 / 唤醒

    private func observeSleepWake() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
            [weak self] _ in
            guard let self else { return }
            self.wakeGraceUntil = Date().addingTimeInterval(self.config.wakeGraceSec)
            Log.info("系统唤醒，\(Int(self.config.wakeGraceSec)) 秒内不发提醒")
            // 网络接口通常要几秒才起来，稍等再测，免得第一轮必然失败。
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                self.engine.probeNow()
                self.startAIChecks()
            }
        }
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
            [weak self] _ in
            // 合盖瞬间的那一轮探测必然失败，同样别提醒。
            self?.wakeGraceUntil = .distantFuture
            self?.stopAIChecks()
        }
    }

    private var inWakeGrace: Bool { Date() < wakeGraceUntil }
    private var inQuietHours: Bool { !config.quietHours.isEmpty && QuietHours.contains(config.quietHours) }

    // MARK: 设置文件热重载

    /// 每 2 秒看一眼修改时间（只读文件属性，几乎零开销）。
    /// 不用 FSEvents/DispatchSource：编辑器保存时多是「写新文件再改名」，
    /// 盯着旧文件描述符会在第一次保存后就失效。
    private func watchSettingsFile() {
        settingsWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.checkSettingsChanged()
        }
    }

    private static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private func checkSettingsChanged() {
        let url = Config.fileURL
        let m = Self.mtime(url)
        guard m != settingsMTime else { return }
        settingsMTime = m
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        // 本程序自己刚写的（开关菜单、自动探测回填），不算用户改动。
        if text == Config.lastSavedText { return }

        let (parsed, warnings) = Settings.parse(text)
        Config.lastWarnings = warnings
        var next = parsed
        // 「自动」模式下 socket 由程序定位，热重载不能把它打回默认值。
        if next.socketSetting.isEmpty { next.mihomoSocket = config.mihomoSocket }
        config = next
        startAIChecks()
        engine.reload(config: config)   // reload 内部会立即跑一轮完整探测
        settingsWindow?.refresh(from: config)
        Log.info("设置文件已重新载入" + (warnings.isEmpty ? "" : "（\(warnings.count) 处问题）"))
        Notifier.post(
            title: warnings.isEmpty ? "设置已生效" : "设置已生效，但有 \(warnings.count) 处问题",
            body: warnings.isEmpty ? "已按新的 settings.conf 重新检测" : warnings.prefix(2).joined(separator: "\n"))
        render(Snapshot(state: engine.isPaused ? .paused : .unknown))
    }

    // MARK: 渲染

    private func render(_ snap: Snapshot) {
        snapshot = snap
        flushDeferredAlert()
        renderStatusButton(snap)
        statusItem.button?.toolTip = tooltip(for: snap)
        // 菜单开着时只原地刷新卡片，不重建菜单。
        if menuOpen { refreshCard() }
    }

    /// 采纳探测线程在运行中自学到的参数（末端 socket 对端）并落盘。
    /// config 只由界面线程持有，避免跨线程读写同一份配置。
    private func adoptLearnings(_ snap: Snapshot) {
        var changed = false

        // 内核 socket 搬家（Clash Verge 升级）后由探测线程重新定位。
        // 设置里是「自动」时只更新内存，不写文件——文件里保持「自动」，下次照样自动找。
        if let socket = snap.learnedSocket, socket != config.mihomoSocket {
            config.mihomoSocket = socket
            startAIChecks()
        }
        if let endpoint = snap.learnedHomeSocket, config.homeSocketHost.isEmpty {
            config.homeSocketHost = endpoint.host
            config.homeSocketPort = endpoint.port
            changed = true
        }
        if changed { saveConfig() }
    }

    /// 写设置文件并同步修改时间，避免热重载把自己的写入当成用户改动。
    private func saveConfig() {
        do {
            try config.save()
        } catch {
            Log.info("写入设置文件失败：\(error.localizedDescription)")
        }
        settingsMTime = Self.mtime(Config.fileURL)
        // 写盘会顺手把写错的值改正，问题清单要跟着重算。
        if let text = try? String(contentsOf: Config.fileURL, encoding: .utf8) {
            Config.lastWarnings = Settings.parse(text).warnings
        }
        if settingsWindow?.window?.isVisible == true { settingsWindow?.refresh(from: config) }
    }

    // MARK: 设置窗口

    @objc private func openSettingsWindow() {
        showSettings(guide: false)
    }

    @objc private func openGuide() {
        showSettings(guide: true)
    }

    private func showSettings(guide: Bool) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                getConfig: { [unowned self] in self.config },
                onApply: { [unowned self] in self.applyFromSettingsWindow($0) },
                onOpenTextFile: { [unowned self] in self.openConfigFile() })
        }
        settingsWindow?.prepareForDisplay(guide: guide)
        settingsWindow?.refresh(from: config)
        // 菜单栏程序没有 Dock 图标，必须主动激活，否则窗口出现在其它程序后面、也拿不到键盘焦点。
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    /// 设置窗口改了某一项（已校验通过）。
    private func applyFromSettingsWindow(_ newConfig: Config) {
        var next = newConfig
        // 「自动」时 socket 仍沿用程序已定位到的那个；手填时以手填为准。
        next.mihomoSocket = next.socketSetting.isEmpty
            ? config.mihomoSocket : Settings.expandPath(next.socketSetting)
        let old = config
        config = next
        saveConfig()
        if old.checkAIExits != next.checkAIExits || old.aiService != next.aiService || old.proxyPort != next.proxyPort ||
            old.mihomoSocket != next.mihomoSocket || old.expectedExitIPs != next.expectedExitIPs {
            startAIChecks()
        }
        // 只影响界面/提醒的项不必重启探测（重启会触发一次真实的出口校验）。
        if Self.probeRelevant(old) != Self.probeRelevant(next) {
            engine.reload(config: config)
            render(Snapshot(state: engine.isPaused ? .paused : .unknown))
        } else {
            render(snapshot)
        }
    }

    /// 把只影响界面与提醒的字段抹平，剩下的才是探测引擎关心的。
    private static func probeRelevant(_ c: Config) -> String {
        var c = c
        let d = Config()
        c.notifyOnFailure = d.notifyOnFailure
        c.soundOnFailure = d.soundOnFailure
        c.showLatencyInTitle = d.showLatencyInTitle
        c.checkAIExits = d.checkAIExits
        c.aiService = d.aiService
        c.slowLatencyMs = d.slowLatencyMs
        c.wakeGraceSec = d.wakeGraceSec
        c.quietHours = d.quietHours
        return Settings.render(c) + c.mihomoSocket
    }

    /// 菜单栏程序默认没有主菜单，设置窗口里的 ⌘C / ⌘V / ⌘A / ⌘Z / ⌘W 就全都失灵。
    /// 装一个不可见的主菜单把这些快捷键接上。
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "退出", action: #selector(quit), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    /// 状态色。链路「通」但延迟超过阈值时给黄色，提示"能用但慢"。
    private func color(for snap: Snapshot) -> NSColor {
        if snap.state == .ok, config.slowLatencyMs > 0,
           let ms = snap.latencyMs, ms > config.slowLatencyMs {
            return .systemYellow
        }
        if snap.state == .notMonitoring {
            if snap.reclaimNote != nil { return .systemBlue }
            if snap.reclaimSince != nil { return .systemTeal }
        }
        return color(for: snap.state)
    }

    private func color(for state: LinkState) -> NSColor {
        switch state {
        case .ok: return .systemGreen
        case .unstable: return .systemYellow
        // 观察中：已经能拨通，但还没稳够时间。用青色和「抖动」的黄色区分开。
        case .settling: return .systemTeal
        case .chainable: return .systemBlue
        case .degraded, .fallback, .chainIssue, .exitFailed: return .systemOrange
        case .exitPending, .chainPending: return .systemYellow
        case .idle: return .systemBlue
        case .timeout, .kernelDown: return .systemRed
        case .nodeMissing, .configMissing, .selfFault: return .systemPurple
        // 「未监控 / 已暂停」不是异常，用中性灰，避免把"你自己选了别的节点"显示成告警。
        case .unknown, .notMonitoring, .paused: return .secondaryLabelColor
        }
    }

    private func renderStatusButton(_ snap: Snapshot) {
        guard let button = statusItem.button else { return }
        button.image = statusImage(for: snap)
        button.imagePosition = .imageLeading
        let status = snap.titleText(showLatency: config.showLatencyInTitle)
        button.attributedTitle = NSAttributedString(
            string: " " + (aiReport?.title(for: status) ?? status),
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                // 按钮把图标垂直居中、文字按基线排，文字会显得偏上；下压一点与图标对齐。
                .baselineOffset: -1,
            ])
    }

    /// 保留应用图标中向右上方弯曲的横笔。中性状态用较细的模板图，随菜单栏明暗变化。
    private static func hopMark(_ state: LinkState, tint: NSColor? = nil) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineWidth = tint == nil ? 2.5 : 4
            for x: CGFloat in [3.5, 12.5] {
                path.move(to: NSPoint(x: x, y: 3))
                path.line(to: NSPoint(x: x, y: 13))
            }
            path.move(to: NSPoint(x: 3.5, y: 5))
            path.curve(to: NSPoint(x: 12.5, y: 11),
                       controlPoint1: NSPoint(x: 3.5, y: 9),
                       controlPoint2: NSPoint(x: 12.5, y: 7))
            (tint ?? .black).setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = tint == nil
        image.accessibilityDescription = state.label
        return image
    }

    /// 异常、暂停和切回提示保留独立的形状，避免只靠颜色区分。
    private func statusImage(for snap: Snapshot) -> NSImage? {
        let name: String
        switch snap.state {
        case .ok: return Self.hopMark(snap.state, tint: color(for: snap))
        case .unknown: return Self.hopMark(snap.state)
        case .paused, .idle: name = "pause.circle"
        case .notMonitoring:
            if snap.reclaimNote != nil { name = "link.circle.fill" }
            else if snap.reclaimSince != nil { name = "hourglass" }
            else { return Self.hopMark(snap.state) }
        case .settling: name = "hourglass"
        case .chainable: name = "link.circle.fill"
        case .unstable, .degraded, .fallback, .chainIssue, .exitPending, .chainPending, .exitFailed:
            name = "exclamationmark.triangle.fill"
        case .timeout, .kernelDown: name = "xmark.octagon.fill"
        case .nodeMissing, .configMissing, .selfFault: name = "questionmark.circle.fill"
        }
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: snap.state.label)?
            .withSymbolConfiguration(symbolConfig) else { return nil }
        if snap.state == .paused {
            base.isTemplate = true
            return base
        }
        let colored = base.withSymbolConfiguration(.init(paletteColors: [color(for: snap)])) ?? base
        colored.isTemplate = false
        return colored
    }

    private func headline(for snap: Snapshot) -> String {
        if snap.failoverActive { return "已降级 · 流量走备用节点，尚未验证" }
        if snap.state.isUsable {
            if config.slowLatencyMs > 0, let ms = snap.latencyMs, ms > config.slowLatencyMs {
                return "链路已验证 · 延迟偏高"
            }
            return "链路已验证"
        }
        switch snap.state {
        case .unknown: return "正在检测…"
        case .paused: return "自动探测已暂停"
        case .notMonitoring:
            if snap.reclaimNote != nil { return "未在使用 · \(config.chainNode) 已稳定，可切回" }
            if snap.reclaimSince != nil { return "未在使用 · 正在观察 \(config.chainNode) 是否稳定" }
            return "未在使用被监控链路"
        case .settling:
            return snap.chainConfigured ? "超时已恢复 · 观察是否稳定，尚未验证"
                : "链式代理未生效 · 正在观察 \(config.chainNode) 是否稳定"
        case .chainable: return "链式代理未生效 · \(config.chainNode) 已稳定，可重新连接"
        default: return "\(snap.state.label) · 尚未验证"
        }
    }

    private func tooltip(for snap: Snapshot) -> String {
        var lines = ["HopBar — \(headline(for: snap))"]
        if let report = aiReport { lines.append("AI 出口 · \(report.summary) · \(Text.clock(report.checkedAt))") }
        if let ms = snap.latencyMs {
            lines.append("整段延迟 \(ms) ms" + (snap.frontLatencyMs.map { "（本机→前置 \($0) ms）" } ?? ""))
        }
        lines.append("节点\(snap.nodeLabel) · 出口\(snap.exitLabel) · \(snap.observationLabel)")
        if let ip = snap.exitIP { lines.append("出口 IP：\(ip)") }
        if let a = snap.availability() {
            lines.append("近 1 小时节点探测成功率 " + String(format: "%.1f%%", a * 100))
        }
        lines.append("节点最近成功：\(Text.timeAgo(snap.lastOKAt))")
        if let err = snap.lastError { lines.append("备注：\(err)") }
        return lines.joined(separator: "\n")
    }

    // MARK: AI 出口（独立于链路结论，只在菜单栏应用中运行）

    private func stopAIChecks() {
        aiTimer?.invalidate()
        aiTimer = nil
        aiRevision += 1
        aiReport = nil
        aiAlerts = AIAlerts()
        refreshAIStatus()
    }

    private func startAIChecks() {
        stopAIChecks()
        guard config.checkAIExits, !engine.isPaused else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.readAIConnections() }
        timer.tolerance = 0.2
        timer.fireDate = Date().addingTimeInterval(2)
        RunLoop.main.add(timer, forMode: .common)
        aiTimer = timer
        checkAIExits()
    }

    private func checkAIExits() {
        nextAIProbe = .distantPast
        readAIConnections()
    }

    private func readAIConnections() {
        guard aiTimer != nil, !readingConnections else { return }
        readingConnections = true
        let cfg = config, revision = aiRevision
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let network = AINetwork.read(socket: cfg.mihomoSocket)
            DispatchQueue.main.async {
                guard let self else { return }
                self.readingConnections = false
                guard revision == self.aiRevision else { return }
                var report = self.aiReport ?? AIReport(selection: cfg.aiService, expected: cfg.expectedExitIPs,
                                                       checkedAt: .distantPast, baseline: self.aiBaseline)
                report.observe(network)
                self.notifyAI(self.aiAlerts.observe(report))
                if self.aiBusy {
                    self.invalidatedTraces.formUnion(report.services.filter(network.direct))
                    if report.unavailable != nil { self.invalidatedTraces.formUnion(report.services) }
                }
                if self.aiReport?.network != network {
                    self.aiReport = report
                    self.refreshAIStatus()
                }
                if report.unavailable == nil && Date() >= self.nextAIProbe {
                    self.probeAIWebsites(report.probeServices)
                }
            }
        }
    }

    private func probeAIWebsites(_ services: [AIService]) {
        guard !aiBusy, !services.isEmpty else { return }
        aiBusy = true
        invalidatedTraces.removeAll()
        nextAIProbe = Date().addingTimeInterval(60)
        let port = config.proxyPort, revision = aiRevision
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var results: [AIService: AITrace] = [:]
            for service in services { results[service] = AITrace.check(service, port: port) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.aiBusy = false
                guard revision == self.aiRevision, var report = self.aiReport else { return }
                for service in self.invalidatedTraces { results[service] = nil }
                report.traces = results
                report.checkedAt = Date()
                self.aiReport = report
                self.refreshAIStatus()
                if report.unavailable == nil {
                    self.notifyAI(self.aiAlerts.update(report, checked: Set(services).subtracting(self.invalidatedTraces)))
                }
            }
        }
    }

    private func notifyAI(_ message: String?) {
        if let message, config.notifyOnFailure, !inQuietHours, !inWakeGrace {
            Notifier.post(title: "AI 出口变化", body: message)
        }
    }

    private var aiTitle: String {
        if engine.isPaused { return "AI 出口  ·  已暂停" }
        return "AI 出口    " + (aiReport?.summary ?? "正在检测…")
    }

    private func refreshAIStatus() {
        renderStatusButton(snapshot)
        statusItem.button?.toolTip = tooltip(for: snapshot)
        aiItem?.title = aiTitle
        if aiMenuOpen, let sub = aiItem?.submenu {
            // 保留正在跟踪的菜单项和键盘焦点，避免每次连接变化都关闭子菜单。
            let updated = NSMenu()
            updated.autoenablesItems = false
            buildAIExits(updated)
            if updated.numberOfItems == sub.numberOfItems {
                for (old, new) in zip(sub.items, updated.items) {
                    if let view = new.view {
                        new.view = nil
                        old.view = view
                    }
                    old.isEnabled = new.isEnabled
                    old.toolTip = new.toolTip
                }
            } else {
                sub.removeAllItems()
                buildAIExits(sub)
            }
        }
    }

    private func buildAIExits(_ m: NSMenu) {
        AIExitMenu.populate(m, report: aiReport, paused: engine.isPaused)
        guard let report = aiReport, !engine.isPaused else { return }
        let saved = report.traceServices.contains { aiBaseline[$0] != nil }
        m.addItem(.separator())
        let item = addAction(saved ? "更新正常出口…" : "记住当前出口…", #selector(rememberExit),
                             key: "", symbol: "bookmark", to: m)
        item.isEnabled = report.reference(includeIP: false) != nil
        if !item.isEnabled { item.toolTip = "请等待检测完成，并确认没有直连或期望 IP 冲突。" }
        if saved {
            addAction("清除当前服务的记录", #selector(forgetExit), key: "", symbol: "bookmark.slash", to: m)
        }
    }

    @objc private func rememberExit() {
        guard let report = aiReport, let captured = report.reference(includeIP: true) else { return }
        let dialog = NSAlert()
        dialog.messageText = "记住这些服务的正常出口？"
        let names = report.traceServices.map { "\($0.rawValue)  \(report[$0]!.name)" }
        dialog.informativeText = names.joined(separator: "  ·  ") + "\n\n只在这台 Mac 上保存。出口变化时提醒你，不会切换代理或断开连接。"
        dialog.addButton(withTitle: "只记国家")
        dialog.addButton(withTitle: "同时记住 IP")
        dialog.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        let answer = dialog.runModal()
        guard answer == .alertFirstButtonReturn || answer == .alertSecondButtonReturn else { return }
        guard let current = aiReport, current.selection == report.selection,
              current.reference(includeIP: true) == captured,
              let values = current.reference(includeIP: answer == .alertSecondButtonReturn) else {
            Notifier.alert(title: "出口已变化", message: "没有保存，请重新检查后再试。")
            return
        }
        aiBaseline.merge(values) { _, new in new }
        saveBaseline()
    }

    @objc private func forgetExit() {
        guard let report = aiReport else { return }
        for service in report.traceServices { aiBaseline[service] = nil }
        saveBaseline()
    }

    private func saveBaseline() {
        if aiBaseline.isEmpty {
            UserDefaults.standard.removeObject(forKey: AIReference.key)
        } else {
            UserDefaults.standard.set(try? JSONEncoder().encode(aiBaseline), forKey: AIReference.key)
        }
        aiReport?.baseline = aiBaseline
        refreshAIStatus()
    }

    // MARK: 菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu { populateMenu() }
        else if menu === aiItem?.submenu {
            menu.removeAllItems()
            buildAIExits(menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === self.menu { menuOpen = true }
        if menu === aiItem?.submenu { aiMenuOpen = true }
    }
    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu { menuOpen = false }
        if menu === aiItem?.submenu { aiMenuOpen = false }
    }

    private func refreshCard() {
        card.update(snapshot: snapshot, config: config,
                    headline: headline(for: snapshot), color: color(for: snapshot))
    }

    private func populateMenu() {
        menu.removeAllItems()

        refreshCard()
        let cardItem = NSMenuItem()
        cardItem.view = card
        menu.addItem(cardItem)

        if !Config.lastWarnings.isEmpty {
            menu.addItem(.separator())
            let warn = addAction("设置文件有 \(Config.lastWarnings.count) 处问题，点此查看",
                                 #selector(openConfigFile), key: "", symbol: "exclamationmark.triangle.fill",
                                 to: menu)
            warn.toolTip = Config.lastWarnings.joined(separator: "\n")
        }

        // 三个高频动作做成卡片下方的一排按钮；原菜单项保留但隐藏，⌘R / ⌘C 照常可用。
        let barItem = NSMenuItem()
        barItem.view = quickBar
        menu.addItem(barItem)
        for (title, action, key) in [("立即检测", #selector(probeNow), "r"),
                                     ("复制脱敏诊断摘要", #selector(copyDiagnostics), "c")] {
            let hidden = addAction(title, action, key: key, to: menu)
            hidden.isHidden = true
            hidden.allowsKeyEquivalentWhenHidden = true
        }

        menu.addItem(.separator())
        if config.checkAIExits {
            aiItem = addSubmenu(aiTitle, symbol: "globe", buildAIExits)
            aiItem?.submenu?.delegate = self
        }
        addAction(engine.isPaused ? "恢复自动探测" : "暂停自动探测",
                  #selector(togglePause), key: "",
                  symbol: engine.isPaused ? "play.circle" : "pause.circle", to: menu)
        menu.addItem(.separator())
        addSubmenu("详情", symbol: "list.bullet.rectangle", buildDetails)
        addSubmenu("提醒", symbol: "bell", buildAlerts)
        addSubmenu("自动干预", symbol: "wand.and.stars", buildIntervention)
        addSubmenu("更多", symbol: "ellipsis.circle", buildSettings)
        addAction("设置…", #selector(openSettingsWindow), key: ",", symbol: "gearshape", to: menu)
        addAction("使用指南…", #selector(openGuide), key: "", symbol: "book", to: menu)

        menu.addItem(.separator())
        addAction("退出 HopBar", #selector(quit), key: "q", symbol: "power", to: menu)
    }

    // MARK: 子菜单

    private func buildDetails(_ m: NSMenu) {
        let snap = snapshot
        let groupName = config.proxyGroup.isEmpty ? "—" : config.proxyGroup
        var groupText = "代理组：\(groupName) → \(snap.groupSelected ?? "—")"
        if snap.groupSelected != nil, snap.groupSelected != config.chainNode {
            groupText += "  ⚠︎ 未选中 \(config.chainNode)"
        }
        addInfo(groupText, to: m)

        addInfo("节点可达性：\(snap.nodeLabel)", to: m)
        addInfo("出口 IP：\(snap.exitLabel)", to: m)
        addInfo("链路观测：\(snap.observationLabel)", to: m)
        if !snap.configuredFront.isEmpty {
            addInfo("前置：\(snap.configuredFront) → \(snap.liveFrontNode.isEmpty ? "待解析" : snap.liveFrontNode)", to: m)
        }
        if !config.homeSocketHost.isEmpty {
            let port = config.homeSocketPort > 0 ? ":\(config.homeSocketPort)" : ""
            addInfo("末端对端：\(config.homeSocketHost)\(port)", to: m)
        }
        let want = config.expectedExitIPs.isEmpty ? "未设定" : config.expectedExitIPs.joined(separator: " / ")
        addInfo("期望出口：\(want)", to: m)
        if !snap.latencyHistory.isEmpty {
            addInfo("最近延迟：\(snap.latencyHistory.suffix(8).map(String.init).joined(separator: " · ")) ms", to: m)
        }

        m.addItem(.separator())
        if config.chainReadyHoldSec <= 0 {
            addInfo("超时恢复观察：已关闭", to: m)
        } else if snap.state == .settling {
            let held = snap.settlingSince.map { Int(Date().timeIntervalSince($0)) } ?? 0
            addInfo("超时恢复观察：已稳定 \(held)s / \(snap.settlingHoldSec)s，达标后提醒", to: m)
        } else {
            addInfo("超时恢复观察：超时后需连续稳定 \(Int(config.chainReadyHoldSec))s 才重新评估", to: m)
        }
        if snap.groupSelected != nil, snap.groupSelected != config.chainNode {
            if config.reclaimStableSec <= 0 {
                addInfo("切换提醒：已关闭", to: m)
            } else if let note = snap.reclaimNote {
                addInfo("切换提醒：\(note)", to: m)
            } else if let since = snap.reclaimSince {
                addInfo("切换提醒：\(config.chainNode) 已稳定 \(Int(Date().timeIntervalSince(since)))s"
                    + " / \(Int(config.reclaimStableSec))s", to: m)
            } else {
                addInfo("切换提醒：等待 \(config.chainNode) 连续稳定 \(Int(config.reclaimStableSec))s", to: m)
            }
        }
        if config.failoverEnabled {
            if snap.failoverActive {
                addInfo("自动降级：已降级 → \(snap.failoverTarget ?? "—")（\(Text.timeAgo(snap.failoverSince))起）", to: m)
            } else {
                addInfo("自动降级：\(snap.failoverNote ?? "待命（超时 \(Int(config.failoverTriggerSec))s → \(config.resolvedFailoverNode)）")", to: m)
            }
        }
        if let note = snap.chainRepairNote { addInfo("链路自愈：\(note)", to: m) }

        m.addItem(.separator())
        addInfo("内核 socket：\(config.mihomoSocket)" + (config.socketSetting.isEmpty ? "（自动）" : ""), to: m)
        addInfo("内核版本：\(snap.kernelVersion ?? "—")　连续失败：\(snap.consecutiveFailures)", to: m)
    }

    private func buildAlerts(_ m: NSMenu) {
        addAction("链路异常时发系统通知", #selector(toggleNotify(_:)), key: "", to: m)
            .state = config.notifyOnFailure ? .on : .off
        addAction("链路异常时播放提示音", #selector(toggleSound(_:)), key: "", to: m)
            .state = config.soundOnFailure ? .on : .off
        addAction("未在使用时，稳定后提醒我切回", #selector(toggleReclaim(_:)), key: "", to: m)
            .state = config.reclaimStableSec > 0 ? .on : .off
        addAction("超时恢复后，稳定了再提醒我", #selector(toggleChainReady(_:)), key: "", to: m)
            .state = config.chainReadyHoldSec > 0 ? .on : .off
        addAction("菜单栏显示延迟数值", #selector(toggleShowLatency(_:)), key: "", to: m)
            .state = config.showLatencyInTitle ? .on : .off
        m.addItem(.separator())
        addInfo("唤醒后 \(Int(config.wakeGraceSec)) 秒内静默；稳定提醒冷却 \(Int(config.reclaimCooldownMin)) 分钟", to: m)
        addInfo(config.quietHours.isEmpty ? "免打扰时段：未设置（在设置文件「[提醒]」里配置）"
                : "免打扰时段：\(config.quietHours)" + (inQuietHours ? "（此刻生效中）" : ""), to: m)
    }

    private func buildIntervention(_ m: NSMenu) {
        addInfo("以下动作会改动 Clash Verge，默认关闭", to: m)
        addAction("链路持续超时时自动降级", #selector(toggleFailover(_:)), key: "", to: m)
            .state = config.failoverEnabled ? .on : .off
        addAction("链路断了自动补前置节点", #selector(toggleChainRepair(_:)), key: "", to: m)
            .state = config.chainAutoRepair ? .on : .off
    }

    private func buildSettings(_ m: NSMenu) {
        addAction("用文本编辑器打开设置文件", #selector(openConfigFile), key: "", symbol: "square.and.pencil", to: m)
        addAction("在访达中显示", #selector(revealConfigFile), key: "", symbol: "folder", to: m)
        addAction("打开事件日志", #selector(openLogFile), key: "", symbol: "doc.text.magnifyingglass", to: m)
        m.addItem(.separator())
        addAction(detectBusy ? "正在重新探测…（读取内核）" : "重新自动探测链路并写入设置",
                  #selector(detectConfig), key: "", symbol: "antenna.radiowaves.left.and.right", to: m)
            .isEnabled = !detectBusy
        m.addItem(.separator())
        addAction("登录时自动启动", #selector(toggleAutoStart), key: "", to: m)
            .state = AutoStart.isEnabled() ? .on : .off
        addInfo("设置文件：\(Config.fileURL.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))", to: m)
    }

    // MARK: 菜单项工具

    @discardableResult
    private func addSubmenu(_ title: String, symbol: String, _ build: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = Self.symbol(symbol)
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        build(sub)
        item.submenu = sub
        menu.addItem(item)
        return item
    }

    @discardableResult
    private func addInfo(_ text: String, to m: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.attributedTitle = NSAttributedString(
            string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        item.isEnabled = false
        m.addItem(item)
        return item
    }

    @discardableResult
    private func addAction(_ title: String, _ action: Selector, key: String,
                           symbol: String? = nil, to m: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.isEnabled = true
        if let symbol { item.image = Self.symbol(symbol) }
        m.addItem(item)
        return item
    }

    private static func symbol(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        img?.isTemplate = true
        return img
    }

    // MARK: 提醒

    /// 链路自愈会换掉前置节点，配置记录必须跟着走，否则菜单与诊断摘要会一直显示旧前置，
    /// 自动降级也会往那个已经不在用的节点上切。
    /// config 只由界面线程写，所以同步动作放在这里，而不是探测线程里。
    private func syncFrontNode(from snap: Snapshot) {
        guard !snap.configuredFront.isEmpty, snap.configuredFront != config.frontNode else { return }
        config.frontNode = snap.configuredFront
        saveConfig()
        engine.adoptFrontNode(snap.configuredFront)
    }

    /// 链路退化成直连时提醒一次。
    /// 关闭「链路断了自动补前置节点」之后，这里是唯一会告诉用户"链没了"的地方——
    /// 该故障在界面上看不出来（组选中项正常、出口 IP 一模一样），不提醒就等于静默失效。
    private var lastChainConfigured: Bool?
    private func noteChainLoss(_ snap: Snapshot) {
        guard snap.groupSelected != nil else { return }
        let previous = lastChainConfigured
        lastChainConfigured = snap.chainConfigured
        guard previous == true, !snap.chainConfigured, config.notifyOnFailure, !inQuietHours else { return }
        Notifier.post(
            title: "链式代理已断开",
            body: "「\(config.chainNode)」的 dialer-proxy 变成空，现在选中它只是直连末端 socket。"
                + "请在 Clash Verge 的「链式代理」里重新为它选一个前置节点。")
    }

    /// 上一次发「可以链式代理了」的时刻。节点反复「稳定→超时→稳定」时用稳定提醒的冷却限流。
    private var lastChainableNotifyAt = Date.distantPast

    private func handleTransition(from old: LinkState, to new: LinkState, snapshot snap: Snapshot) {
        guard old != new else { return }

        // 未配 dialer-proxy、末端节点已连续稳定：提醒用户可以去配链式代理了。
        if new == .chainable {
            let cooldown = max(0, config.reclaimCooldownMin) * 60
            guard Date().timeIntervalSince(lastChainableNotifyAt) >= cooldown else {
                Log.info("可链式提醒（冷却中，未弹出）")
                return
            }
            guard config.notifyOnFailure, !inQuietHours, !inWakeGrace else { return }
            lastChainableNotifyAt = Date()
            Log.info("可链式提醒：\(snap.lastError ?? "")")
            Notifier.post(title: "链式代理未生效，「\(config.chainNode)」已稳定可重新连接",
                          body: (snap.lastError ?? "") + "。")
            return
        }

        // 观察期满转「通」：「已稳定，可以链式代理了」由 chainReady 单独提醒，
        // 这里只收尾失败状态，不再重复弹一条「已恢复」。
        if new == .ok, old == .settling {
            deferredAlert = nil
            lastNotifiedState = .ok
            failureNotifiedAt = nil
            return
        }
        // 恢复：之前真的发过失败提醒，才告诉用户"好了"，否则恢复提醒只是噪音。
        if new == .ok, lastNotifiedState.severity >= LinkState.degraded.severity {
            deferredAlert = nil
            let down = failureNotifiedAt.map { "，中断约 " + Text.duration(Date().timeIntervalSince($0)) } ?? ""
            lastNotifiedState = .ok
            failureNotifiedAt = nil
            if config.notifyOnFailure, !inQuietHours {
                Notifier.post(title: "链式代理已恢复",
                              body: "整段延迟 \(snap.latencyMs.map { "\($0) ms" } ?? "—")\(down)")
            }
            return
        }
        if new.severity < LinkState.degraded.severity {
            if deferredAlert != nil, new != deferredAlert { deferredAlert = nil }
            return
        }
        // 代理组没在走被监控节点时，"出口异常/超时/抖动"这类结论描述的不是正在使用的链路，
        // 提醒没有意义（用户已知自己在用别的节点），不再反复弹。
        // 同理，节点压根没配 dialer-proxy 时"链式代理"并不成立，那只是直连出口的抖动，
        // 也算不上链路异常。内核离线、读取失败这类与链路无关的异常仍然提醒。
        let linkScoped: Set<LinkState> = [.degraded, .timeout, .unstable, .fallback, .chainIssue, .exitFailed]
        if linkScoped.contains(new), !snap.chainConfigured { return }
        if linkScoped.contains(new), snap.groupSelected != config.chainNode { return }
        if inWakeGrace {
            deferredAlert = new
            return
        }
        alertFailure(new, snap)
    }

    /// 唤醒静默期结束后，若状态仍是当时被压下的那个异常，再补发提醒。
    private func flushDeferredAlert() {
        guard let pending = deferredAlert, !inWakeGrace else { return }
        deferredAlert = nil
        guard snapshot.state == pending else { return }
        alertFailure(pending, snapshot)
    }

    private func alertFailure(_ new: LinkState, _ snap: Snapshot) {
        guard Date().timeIntervalSince(lastNotifyAt) > 20 else { return }
        guard lastNotifiedState != new else { return }
        lastNotifyAt = Date()
        lastNotifiedState = new
        if failureNotifiedAt == nil { failureNotifiedAt = Date() }
        guard !inQuietHours else { return }

        if config.soundOnFailure {
            NSSound(named: "Basso")?.play()
        }
        if config.notifyOnFailure {
            var body = "出口 IP：\(snap.exitIP ?? "—")"
            if let err = snap.lastError { body = err }
            Notifier.post(title: "链式代理异常：\(new.label)", body: body)
        }
    }

    /// 降级 / 恢复 / 稳定提醒事件。单独提示，不与状态告警共用 20 秒限流，
    /// 否则"刚降级完又变成超时态"的那一次提示会被吞掉。
    private func handleFailover(notice: FailoverNotice, snapshot snap: Snapshot) {
        lastNotifyAt = Date()
        lastNotifiedState = snap.state
        guard !inQuietHours, !inWakeGrace else { return }
        if config.soundOnFailure {
            NSSound(named: notice.recovered ? "Glass" : "Basso")?.play()
        }
        if config.notifyOnFailure {
            Notifier.post(title: notice.title, body: notice.message)
        }
    }

    // MARK: 动作

    @objc private func probeNow() {
        if engine.isPaused {
            engine.resume()
            startAIChecks()
        } else {
            engine.probeNow()
            checkAIExits()
        }
    }

    @objc private func togglePause() {
        if engine.isPaused {
            engine.resume()
            startAIChecks()
        } else {
            engine.pause()
            stopAIChecks()
        }
    }

    @objc private func openPing0() {
        Exec.run(Bin.open, ["https://ping0.cc/"], timeout: 5)
    }

    @objc private func copyDiagnostics() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Diagnostics.summary(snapshot), forType: .string)
    }

    /// 读取本地内核的拓扑与连接表期间禁止重复触发。
    private var detectBusy = false

    @objc private func detectConfig() {
        guard !detectBusy else { return }   // 连点两次不要叠两轮探测
        detectBusy = true
        let base = config                   // struct 是值类型，跨线程传副本是安全的
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (detected, notes, success) = base.detected()
            DispatchQueue.main.async {
                guard let self else { return }
                self.applyDetected(detected, notes: notes, success: success)
            }
        }
    }

    /// 把探测结果落到配置并重启引擎。只在主线程调用。
    private func applyDetected(_ detected: Config, notes: [String], success: Bool) {
        detectBusy = false
        guard success else {
            Notifier.alert(title: "自动探测失败", message: notes.joined(separator: "\n"))
            return
        }
        config = detected
        saveConfig()
        startAIChecks()
        engine.reload(config: config)
        render(Snapshot(state: engine.isPaused ? .paused : .unknown))
        Notifier.alert(title: "设置已更新",
                       message: notes.joined(separator: "\n") + "\n\n文件：\(Config.fileURL.path)")
    }

    @objc private func openConfigFile() {
        if !FileManager.default.fileExists(atPath: Config.fileURL.path) { saveConfig() }
        Exec.run(Bin.open, ["-t", Config.fileURL.path], timeout: 5)
    }

    @objc private func revealConfigFile() {
        if !FileManager.default.fileExists(atPath: Config.fileURL.path) { saveConfig() }
        Exec.run(Bin.open, ["-R", Config.fileURL.path], timeout: 5)
    }

    /// 打开事件日志。出现"读不到内核"这类偶发故障时，日志里会有具体原因。
    @objc private func openLogFile() {
        if !FileManager.default.fileExists(atPath: Log.fileURL.path) {
            Log.info("（日志已就绪）")
        }
        Exec.run(Bin.open, ["-t", Log.fileURL.path], timeout: 5)
    }

    @objc private func toggleNotify(_ sender: NSMenuItem) {
        config.notifyOnFailure.toggle()
        saveConfig()
    }

    @objc private func toggleSound(_ sender: NSMenuItem) {
        config.soundOnFailure.toggle()
        saveConfig()
    }

    @objc private func toggleShowLatency(_ sender: NSMenuItem) {
        config.showLatencyInTitle.toggle()
        saveConfig()
        render(snapshot)
    }

    @objc private func toggleFailover(_ sender: NSMenuItem) {
        config.failoverEnabled.toggle()
        saveConfig()
        engine.reload(config: config)
    }

    @objc private func toggleReclaim(_ sender: NSMenuItem) {
        if config.reclaimStableSec > 0 {
            reclaimSecBeforeOff = config.reclaimStableSec
            config.reclaimStableSec = 0
        } else {
            config.reclaimStableSec = reclaimSecBeforeOff > 0 ? reclaimSecBeforeOff : 120
        }
        saveConfig()
        engine.reload(config: config)
    }

    @objc private func toggleChainReady(_ sender: NSMenuItem) {
        if config.chainReadyHoldSec > 0 {
            chainReadySecBeforeOff = config.chainReadyHoldSec
            config.chainReadyHoldSec = 0
        } else {
            config.chainReadyHoldSec = chainReadySecBeforeOff > 0 ? chainReadySecBeforeOff : 60
        }
        saveConfig()
        engine.reload(config: config)
    }

    @objc private func toggleChainRepair(_ sender: NSMenuItem) {
        config.chainAutoRepair.toggle()
        saveConfig()
        engine.reload(config: config)
    }

    @objc private func toggleAutoStart(_ sender: NSMenuItem) {
        // 未启用，或已启用但可执行文件已被移动（plist 里的路径失效）→ 写入/重写 plist
        let result: (ok: Bool, message: String)
        if AutoStart.isEnabled() && !AutoStart.needsRepair() {
            result = AutoStart.disable()
        } else {
            result = AutoStart.enable()
        }
        if !result.ok {
            Notifier.alert(title: "开机自启设置失败", message: result.message)
        } else if result.message.contains("登录时自动生效") {
            // launchctl bootstrap 在受限上下文中可能失败，但 plist 已写入，登录时生效
            Notifier.alert(title: "开机自启已配置", message: result.message)
        }
    }

    @objc private func quit() {
        engine.stop()
        // 先把这个会话里的自启 agent 摘掉，否则 KeepAlive 会立刻把进程重新拉起来，
        // 用户会觉得"退不掉"；plist 保留，下次登录照常自动启动。
        AutoStart.unloadCurrentSession()
        NSApp.terminate(nil)
    }
}
