import AppKit

let sample = "h=chatgpt.com\nip=192.0.2.1\nloc=us\ncolo=XYZ\n"
let us = AITrace.parse(sample, host: "chatgpt.com", ms: 123)!
precondition(us.code == "US" && us.name == "美国" && us.ms == 123)
for invalid in ["", "ip=192.0.2.1\nloc=US", sample + "loc=JP", sample.replacingOccurrences(of: "us", with: "XX"),
                sample.replacingOccurrences(of: "192.0.2.1", with: "invalid"), sample + "ip=::1"] {
    precondition(AITrace.parse(invalid, host: "chatgpt.com", ms: 1) == nil)
}
let jp = AITrace.parse("h=api.anthropic.com\r\nip=2001:db8::1\r\nloc=JP\r\n", host: "api.anthropic.com", ms: 2)!
precondition(AITrace.parse(sample, host: "api.anthropic.com", ms: 1) == nil)
let same = AIReport(traces: [.claude: us, .codex: us])
let split = AIReport(traces: [.claude: jp, .codex: us])
let partial = AIReport(traces: [.codex: us])
precondition(same.badge == "US" && split.badge == "JP/US" && partial.badge == "?/US")
precondition(AIReport().badge == "?")
precondition(same.title(for: "出口异常").contains("出口异常"))
precondition(same.title(for: "152ms") == "US 152ms")
precondition(!same.summary.contains(us.ip))
precondition(AIReport(traces: [.claude: us, .codex: us], expected: ["192.0.2.2"]).badge == "US!")
let routes: [[String: Any]] = [
    ["metadata": ["host": "chatgpt.com"], "chains": ["DIRECT"]],
    ["metadata": ["host": "chatgpt.com.invalid"], "chains": ["wrong"]],
    ["metadata": ["host": "API.ANTHROPIC.COM"], "chains": ["relay", "group"]]
]
let network = AINetwork(config: ["mode": "rule", "tun": ["enable": false]], connections: routes)
precondition(network.direct(.codex) && !network.direct(.claude))
precondition(network.nodes[.claude] == ["relay"])
precondition(!AINetwork(config: [:], connections: nil).direct(.codex))
precondition(AINetwork(config: ["mode":"DIRECT"], connections: []).direct(.claude))
var alerts = AIAlerts()
precondition(alerts.update(same) == nil)
precondition(alerts.update(split) != nil && alerts.update(split) == nil)
precondition(alerts.update(partial) == nil && alerts.update(partial) != nil && alerts.update(partial) == nil)
precondition(alerts.update(split) == nil)
precondition(alerts.observe(AIReport(traces: [.claude: jp], network: network)) != nil)
precondition(alerts.observe(AIReport(traces: [.claude: jp], network: network)) == nil)
precondition(!Settings.parse("检查AI出口 = 否").config.checkAIExits)
var rotation = AIAlerts()
let changed = AITrace(ip: "192.0.2.2", code: "US", ms: 2)
let rotated = AIReport(traces: [.claude: changed, .codex: us])
let now = Date()
precondition(rotation.update(same, now: now) == nil)
let message = rotation.update(rotated, now: now)!
precondition(!message.contains(changed.ip) && !message.contains(us.ip))
precondition(rotation.update(same, now: now.addingTimeInterval(60)) == nil)
precondition(rotation.update(rotated, now: now.addingTimeInterval(310)) != nil)
precondition(AITrace.check(.codex, port: 0) == nil)
print("PASS AI exit traces, country badges, partial failures, route evidence and alert transitions")

_ = NSApplication.shared
let menu = NSMenu()
menu.autoenablesItems = false
let clipboard = NSPasteboard.withUniqueName()
defer { clipboard.releaseGlobally() }

func display(_ report: AIReport?, paused: Bool = false) -> [NSView] {
    menu.removeAllItems()
    AIExitMenu.populate(menu, report: report, paused: paused, pasteboard: clipboard)
    menu.update()
    func flatten(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(flatten)
    }
    precondition(menu.size.width <= 420 && menu.size.height > 0)
    return menu.items.compactMap(\.view).flatMap { view in
        view.layoutSubtreeIfNeeded()
        let views = flatten(view)
        for label in views.compactMap({ $0 as? NSTextField }) {
            let rect = label.convert(label.bounds, to: view)
            precondition(view.bounds.insetBy(dx: -1, dy: -1).contains(rect))
            let space = NSRect(x: 0, y: 0, width: label.bounds.width, height: 5000)
            precondition(label.cell!.cellSize(forBounds: space).height <= rect.height + 1)
        }
        return views
    }
}
let normal = display(split)
let buttons = normal.compactMap { $0 as? NSButton }
precondition(buttons.count == 2)
for (button, ip) in zip(buttons, [jp.ip, us.ip]) {
    button.performClick(nil)
    precondition(clipboard.string(forType: .string) == ip)
    precondition(button.title == "已复制")
}
var busy = AINetwork()
let names = (1...3).map { "Example relay \($0) " + String(repeating: "x", count: 55) }
busy.nodes[.claude] = Set(names)
let ipv6 = AITrace(ip: "2001:0db8:0000:0000:0123:4567:89ab:cdef", code: "US", ms: 4321)
let long = display(AIReport(traces: [.claude: ipv6, .codex: us], network: busy, expected: [us.ip]))
let labels = long.compactMap { $0 as? NSTextField }
precondition(labels.contains { $0.stringValue.replacingOccurrences(of: "\u{200B}", with: "") == ipv6.ip })
long.compactMap { $0 as? NSButton }.first!.performClick(nil)
precondition(clipboard.string(forType: .string) == ipv6.ip)
precondition(labels.contains { $0.stringValue.contains(names.last!) && $0.bounds.height > 45 })
precondition(labels.contains { $0.stringValue.contains("期望 IP") })
let missing = display(AIReport(network: network))
precondition(!missing.contains { $0 is NSButton })
precondition(missing.contains { ($0 as? NSTextField)?.stringValue.contains("直连") == true })
for paused in [false, true] {
    precondition(!display(nil, paused: paused).contains { $0 is NSButton })
}
print("PASS AI submenu sizing, long names, IPv6, warnings and isolated copy actions")

precondition(Settings.parse("").config.aiService == .claude)
precondition(!Settings.parse("AI监控组合 = unknown").warnings.isEmpty)
for service in AIService.allCases {
    var cfg = Config()
    cfg.aiService = service
    let parsed = Settings.parse(Settings.render(cfg))
    precondition(parsed.warnings.isEmpty && parsed.config.aiService == service)
    let decoded = try! JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
    precondition(decoded.aiService == service)
}
let observed = AINetwork(config: ["mode":"rule"], connections: [
    ["metadata": ["host": "api.anthropic.com"], "chains": ["DIRECT"]],
    ["metadata": ["host": "GEMINI.GOOGLE.COM"], "chains": ["Relay A"]],
    ["metadata": ["host": "generativelanguage.googleapis.com"], "chains": ["Relay B"]],
    ["metadata": ["host": "gemini.google.com.invalid"], "chains": ["DIRECT"]],
    ["metadata": ["host": "daily-cloudcode-pa.googleapis.com"], "chains": ["DIRECT"]]
])
precondition(observed.nodes[.gemini] == ["Relay A", "Relay B"])
precondition(observed.direct(.antigravity))
let only = AIReport(selection: .codex, traces: [.codex: us], network: observed)
precondition(only.services == [.codex] && only.badge == "US" && only.summary == "Codex 美国")
precondition(same.probeServices == [.claude, .codex])
precondition(AIReport(network: network).probeServices == [.claude])
precondition(AIReport(network: AINetwork(config: ["mode": "direct"])).probeServices.isEmpty)
let idle = AIReport(selection: .gemini, traces: [.codex: us], network: AINetwork(config: ["mode":"rule"], connections: []))
precondition(idle.summary.contains("Gemini 暂无连接"))
let google = AIReport(selection: .gemini, traces: [.codex: us], network: observed)
let direct = AIReport(selection: .antigravity, traces: [.codex: us], network: observed)
precondition(google.badge == "US" && google.summary.contains("Gemini 有连接"))
precondition(direct.badge == "US!" && direct.summary.contains("Antigravity 直连"))
var monitor = AIAlerts()
for report in [only, idle, google, direct] {
    precondition(report.probeServices == [.codex])
    let views = display(report)
    let text = views.compactMap { ($0 as? NSTextField)?.stringValue }
    precondition(!text.contains("Claude") && !text.contains("未测到出口"))
    precondition(text.contains(report.selection.rawValue))
    precondition(views.filter { $0 is NSButton }.count == 1)
    let notice = monitor.observe(report)
    precondition(report.selection == .antigravity ? notice?.contains("Antigravity") == true : notice == nil)
    precondition(monitor.observe(report) == nil && monitor.update(report) == nil)
}
print("PASS AI service selection, passive Google routes, direct alerts and Codex-only mode")

let healthy: [String: Any] = ["mode": "rule", "tun": ["enable": true, "auto-route": true, "dns-hijack": ["any:53"]]]
let cleanNetwork = AINetwork(config: healthy, connections: [])
let idleLabels = display(AIReport(traces: same.traces, network: cleanNetwork))
    .compactMap { ($0 as? NSTextField)?.stringValue }
precondition(idleLabels.filter { $0 == "当前状态" }.count == 2)
precondition(idleLabels.filter { $0 == "空闲" }.count == 2)
let liveNetwork = AINetwork(config: healthy, connections: [
    ["metadata": ["host": "api.openai.com"], "chains": ["Relay A", "group"]],
    ["metadata": ["host": "sub.chatgpt.com."], "chains": ["DIRECT"]],
    ["metadata": ["host": "notopenai.com"], "chains": ["wrong"]],
    ["metadata": ["host": "foo.claude.ai"], "chains": ["Relay B"]],
    ["metadata": ["host": "chatgpt.com.invalid"], "chains": ["wrong"]]
])
precondition(liveNetwork.counts[.codex] == 2 && liveNetwork.counts[.claude] == 1)
let activeLabels = display(AIReport(network: liveNetwork)).compactMap { ($0 as? NSTextField)?.stringValue }
precondition(activeLabels.contains("1 条连接") && activeLabels.contains("2 条连接") && !activeLabels.contains("空闲"))
precondition(liveNetwork.direct(.codex) && !liveNetwork.direct(.claude))
precondition(cleanNetwork.advisory == nil)
precondition(network.advisory?.contains("未开启") == true && !network.direct(.claude))
for key in ["auto-route", "dns-hijack"] {
    var tun: [String: Any] = ["enable": true, "auto-route": true, "dns-hijack": ["any:53"]]
    if key == "auto-route" { tun[key] = false } else { tun[key] = [String]() }
    precondition(AINetwork(config: ["mode": "rule", "tun": tun], connections: []).advisory != nil)
}
var live = same
live.network = cleanNetwork
let countries = live.reference(includeIP: false)!
let exact = live.reference(includeIP: true)!
precondition(countries[.codex]?.ip == nil && exact[.codex]?.ip == us.ip)
let encoded = try! JSONEncoder().encode(countries)
precondition(!String(decoding: encoded, as: UTF8.self).contains(us.ip))
precondition(try! JSONDecoder().decode([AIService: AIReference].self, from: encoded) == countries)
live.baseline = countries
precondition(live.baselineChange(.claude) == nil)
var countryAlerts = AIAlerts()
precondition(countryAlerts.update(live) == nil)
live.traces[.claude] = changed
precondition(live.baselineChange(.claude) == nil && countryAlerts.update(live) == nil)
live.baseline = exact
precondition(live.baselineChange(.claude) != nil && live.badge == "US!")
live.traces[.claude] = jp
precondition(live.baselineChange(.claude)?.contains("US") == true)
var baselineAlerts = AIAlerts()
precondition(baselineAlerts.update(live) != nil && baselineAlerts.update(live) == nil)
live.expected = [us.ip]
precondition(live.reference(includeIP: false) == nil)
live.expected = []
var events = AIAlerts()
precondition(events.observe(live) == nil)
live.observe(liveNetwork)
precondition(live[.codex] == nil && live.reference(includeIP: false) == nil)
precondition(events.observe(live)?.contains("Codex") == true && events.observe(live) == nil)
live.observe(cleanNetwork)
precondition(live[.codex] == nil && events.observe(live) == nil)
precondition(events.update(live, checked: []) == nil && events.update(live, checked: []) == nil)
live.observe(AINetwork(config: healthy, connections: nil))
precondition(events.observe(live) == nil && events.observe(live) != nil && events.observe(live) == nil)
precondition(live.reference(includeIP: true) == nil)
precondition(events.observe(only) == nil)
let risks = display(live).compactMap { ($0 as? NSTextField)?.stringValue }
precondition(risks.contains("无法读取连接表") && !risks.contains("空闲"))
print("PASS idle, active and unreadable AI connection labels")
var passive = AIReport(selection: .gemini, traces: [.codex: us], network: cleanNetwork)
precondition(passive.reference(includeIP: true)?.count == 1)
passive.checkedAt = Date().addingTimeInterval(-120)
precondition(passive.reference(includeIP: true) == nil)
print("PASS live routes, risk transitions, country/IP references and stale results")
