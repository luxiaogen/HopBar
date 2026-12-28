import AppKit

// Keep the window offscreen. No config file, running controller or network is needed.
_ = NSApplication.shared
let controller = SettingsWindowController(getConfig: { Config() },
    onApply: { _ in fatalError("Navigation must not save settings") },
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

window.setContentSize(window.contentMinSize)
for page in ["连接设置", "监控对象", "探测", "提醒", "自动干预", "使用指南"] {
    let tab = visibleViews(root).compactMap { $0 as? NSButton }.first {
        $0.accessibilityLabel() == page && !$0.keyEquivalent.isEmpty
    }!
    tab.performClick(nil)
    if page == "连接设置" { toggle.performClick(nil) }
    window.layoutIfNeeded()
    precondition(window.title == "HopBar · " + page)
    for field in visibleViews(root).compactMap({ $0 as? NSTextField }) where field.isEditable {
        let doc = field.enclosingScrollView!.documentView!
        let frame = field.convert(field.bounds, to: doc)
        precondition(frame.width > 60 && frame.minX >= 0 && frame.maxX <= doc.bounds.width)
    }
}
print("PASS settings fields at minimum window size")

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
