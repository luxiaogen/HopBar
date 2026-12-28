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
