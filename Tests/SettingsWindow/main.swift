import AppKit

// Keep the window offscreen. No config file, running controller or network is needed.
_ = NSApplication.shared
var settings = Config()
settings.exitCheckURLs.append("https://example.org/check")
var applied: [Config] = []
let controller = SettingsWindowController(getConfig: { settings },
    onApply: { settings = $0; applied.append($0) },
    onOpenTextFile: { fatalError("Unexpected file action") })
let window = controller.window!
let root = window.contentView!

func visibleViews(_ view: NSView) -> [NSView] {
    if view.isHidden { return [] }
    return [view] + view.subviews.flatMap(visibleViews)
}

func button(_ title: String) -> NSButton {
    visibleViews(root).compactMap { $0 as? NSButton }.first { $0.title == title }!
}

for destination in ["监控对象", "连接设置"] {
    controller.prepareForDisplay(guide: true)
    window.layoutIfNeeded()
    precondition(window.title == "HopBar · 使用指南")
    button(destination).performClick(nil)
    precondition(window.title == "HopBar · " + destination)
}
controller.prepareForDisplay(guide: true)
controller.prepareForDisplay(guide: false)
window.layoutIfNeeded()
let toggle = button("高级路径设置")
let clip = toggle.enclosingScrollView!.contentView
let start = clip.bounds.minY
precondition(toggle.isBordered && !toggle.isAccessibilityExpanded())
for expanded in [true, false] {
    toggle.performClick(nil)
    window.layoutIfNeeded()
    precondition(toggle.isAccessibilityExpanded() == expanded)
    precondition(abs(clip.bounds.minY - start) < 2)
    let labels = visibleViews(root).compactMap { ($0 as? NSTextField)?.stringValue }
    for path in ["内核 socket", "备用 socket", "Verge 配置目录", "内核程序"] {
        precondition(labels.contains(path) == expanded)
    }
}
print("PASS guide navigation, path disclosure and scroll position")

func select(_ page: String) {
    let tab = visibleViews(root).compactMap { $0 as? NSButton }.first {
        $0.accessibilityLabel() == page && !$0.keyEquivalent.isEmpty
    }!
    tab.performClick(nil)
    window.layoutIfNeeded()
    precondition(window.title == "HopBar · " + page)
}

controller.refresh(from: settings)
let advanced = ["探测": "高级探测设置", "提醒": "高级提醒设置", "自动干预": "切换与修复条件"]
for (page, count) in [("探测", 2), ("提醒", 4), ("自动干预", 2)] {
    select(page)
    let details = button(advanced[page]!)
    let scroll = details.enclosingScrollView!
    let fields = Settings.fields.filter { $0.section == page }
    for expanded in [false, true, false] {
        if expanded != details.isAccessibilityExpanded() { details.performClick(nil) }
        window.layoutIfNeeded()
        let keys = visibleViews(root).filter {
            ($0 as? NSTextField)?.isEditable == true || $0 is NSSwitch || $0 is NSPopUpButton
        }.compactMap { $0.identifier?.rawValue }
        precondition(details.isAccessibilityExpanded() == expanded)
        precondition(keys.count == (expanded ? fields.count : count))
        if expanded { precondition(Set(keys) == Set(fields.map(\.key))) }
        if !expanded { precondition(scroll.documentView!.bounds.height <= scroll.contentView.bounds.height) }
    }
}
print("PASS basic settings, advanced controls and default page height")
select("探测")
button(advanced["探测"]!).performClick(nil)
window.layoutIfNeeded()
let urls = visibleViews(root).compactMap { $0 as? NSTextField }.first {
    $0.identifier?.rawValue == "出口校验地址"
}!
precondition(urls.stringValue == settings.exitCheckURLs.joined(separator: "\n"))
precondition(urls.cell!.wraps && urls.bounds.height >= urls.attributedStringValue.size().height)
let endEditing = Notification(name: NSControl.textDidEndEditingNotification, object: urls)
controller.controlTextDidEndEditing(endEditing)

window.setContentSize(window.contentMinSize)
for page in ["连接设置", "监控对象", "探测", "提醒", "自动干预", "使用指南"] {
    select(page)
    if page == "连接设置" { toggle.performClick(nil); window.layoutIfNeeded() }
    if let title = advanced[page], !button(title).isAccessibilityExpanded() {
        button(title).performClick(nil)
        window.layoutIfNeeded()
    }
    for field in visibleViews(root).compactMap({ $0 as? NSTextField }) where field.isEditable {
        let doc = field.enclosingScrollView!.documentView!
        let frame = field.convert(field.bounds, to: doc)
        precondition(frame.width > 60 && frame.minX >= 0 && frame.maxX <= doc.bounds.width)
    }
}
print("PASS settings fields at minimum window size")
precondition(applied.isEmpty, "Navigation and unchanged addresses must not save settings")
select("探测")
urls.stringValue = "https://example.org/a\r\n\n https://example.org/b，https://example.org/c"
controller.controlTextDidEndEditing(endEditing)
precondition(applied.count == 1)
precondition(applied[0].exitCheckURLs == ["https://example.org/a", "https://example.org/b", "https://example.org/c"])
precondition(urls.stringValue == applied[0].exitCheckURLs.joined(separator: "\n"))
settings.exitCheckURLs.append("https://example.org/" + String(repeating: "a", count: 90))
controller.refresh(from: settings)
window.layoutIfNeeded()
let measure = NSRect(x: 0, y: 0, width: urls.bounds.width, height: 1000)
precondition(urls.bounds.height >= urls.cell!.cellSize(forBounds: measure).height)
print("PASS multiline exit addresses and ordered settings round trip")

let aiPicker = visibleViews(root).compactMap { $0 as? NSPopUpButton }.first {
    $0.identifier?.rawValue == "AI监控组合"
}!
precondition(aiPicker.titleOfSelectedItem == "Claude + Codex")
for service in [AIService.gemini, .antigravity, .codex, .claude] {
    aiPicker.selectItem(withTitle: service.selectionTitle)
    aiPicker.sendAction(aiPicker.action!, to: aiPicker.target)
    precondition(settings.aiService == service)
    controller.refresh(from: settings)
    window.layoutIfNeeded()
    precondition(aiPicker.titleOfSelectedItem == service.selectionTitle)
    precondition(aiPicker.bounds.width >= aiPicker.intrinsicContentSize.width)
    let hints = visibleViews(root).compactMap { ($0 as? NSTextField)?.stringValue }
    precondition(hints.contains { $0.contains("国家码仅代表 Codex") } == (service.traceHost == nil))
}
print("PASS AI selection, conditional hints and minimum window width")

let card = StatusCardView()
var config = Config()
config.frontNode = String(repeating: "Relay ", count: 15)
config.chainNode = String(repeating: "末端节点", count: 15)
var snapshot = Snapshot()
snapshot.chainConfigured = true
snapshot.latencyMs = 90
snapshot.frontLatencyMs = 100
snapshot.exitIP = "2001:db8::1"
snapshot.exitIPMatches = false
snapshot.evidence.observation = .idle
card.update(snapshot: snapshot, config: config, headline: "出口异常", color: .systemRed)
card.layoutSubtreeIfNeeded()
let labels = visibleViews(card).compactMap { $0 as? NSTextField }
for name in [config.frontNode, config.chainNode] {
    let label = labels.first { $0.stringValue == name }!
    precondition(label.frame.width >= 80 && label.toolTip == name)
}
precondition(labels.contains { $0.stringValue == "后段 ≈ 0 ms" })
precondition(labels.contains { $0.stringValue.contains("出口不匹配") && $0.stringValue.contains("空闲") })
card.update(snapshot: Snapshot(), config: Config(), headline: "正在检测…", color: .secondaryLabelColor)
precondition(!visibleViews(card).contains { ($0 as? NSTextField)?.stringValue == "出口 IP · 点击复制" })
print("PASS long node names, exit mismatch, segment estimate and empty menu")
