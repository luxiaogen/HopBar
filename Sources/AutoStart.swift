// AutoStart.swift — 开机自启（LaunchAgent）管理
//
// 注：~/Library/LaunchAgents/ 下的 plist 由 launchd 在用户登录时自动加载，
// 写入文件本身即等于配置生效，无需手动 launchctl load。
// 在受限执行上下文中 `launchctl bootstrap` 可能返回 "5: Input/output error"，
// 这属于上下文限制而非配置错误，此处做优雅降级。
import Foundation

enum AutoStart {
    static let label = "com.luxiaogen.hopbar"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// plist 文件存在 **不等于** 开机自启真的开着——它可能已被 `launchctl bootout`
    /// 掉，而原来只按文件存在判断，菜单勾选就会显示"已开"其实没开（2026-09-20 修）。
    /// 因此再向 launchd 确认一次；探不清时退回按文件判断，避免反过来误报成"没开"。
    static func isEnabled() -> Bool {
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return false }
        let probe = Exec.run(Bin.launchctl, ["print", "gui/\(getuid())/\(label)"], timeout: 3)
        if probe.timedOut || probe.spawnFailed { return true }
        return probe.ok
    }

    /// 已启用但可执行文件路径与当前不符时，需要重写 plist。
    static func needsRepair() -> Bool {
        guard let data = try? Data(contentsOf: plistURL),
              let text = String(data: data, encoding: .utf8),
              let exe = Bundle.main.executablePath
        else { return false }
        return !text.contains("<string>\(exe)</string>")
    }

    static func enable() -> (ok: Bool, message: String) {
        guard let exe = Bundle.main.executablePath else {
            return (false, "无法获取可执行文件路径")
        }
        // KeepAlive：本程序是常驻监视器，进程一旦意外退出，菜单栏就没有任何入口
        // 能让人发现它已经不在了（实测出现过"退出后再也找不到"的情况）。
        // ThrottleInterval 防的是"启动即崩"时被 launchd 高频重拉。
        // 用户从菜单显式「退出」时会先 bootout 本 agent（见 unloadCurrentSession），
        // 所以不会出现"退了又自己回来"。
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(exe)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>ThrottleInterval</key>
            <integer>10</integer>
            <key>ProcessType</key>
            <string>Interactive</string>
        </dict>
        </plist>
        """
        do {
            try FileManager.default.createDirectory(
                at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plist.write(to: plistURL, atomically: true, encoding: .utf8)
        } catch {
            return (false, "写入 LaunchAgent 失败：\(error.localizedDescription)")
        }

        let result = Exec.run(
            Bin.launchctl, ["bootstrap", "gui/\(getuid())", plistURL.path], timeout: 5)
        if result.ok {
            return (true, "已启用开机自启")
        }
        return (true, "已写入 LaunchAgent，登录时自动生效（当前会话未激活）")
    }

    /// 仅从**当前登录会话**里卸载本 agent，保留 plist。
    /// 供菜单「退出」使用：否则 KeepAlive 会立刻把它重新拉起来，
    /// 用户会发现"退不掉"；而下次登录仍会自动启动。
    static func unloadCurrentSession() {
        _ = Exec.run(Bin.launchctl, ["bootout", "gui/\(getuid())/\(label)"], timeout: 5)
    }

    static func disable() -> (ok: Bool, message: String) {
        _ = Exec.run(Bin.launchctl, ["bootout", "gui/\(getuid())/\(label)"], timeout: 5)
        do {
            if FileManager.default.fileExists(atPath: plistURL.path) {
                try FileManager.default.removeItem(at: plistURL)
            }
            return (true, "已关闭开机自启")
        } catch {
            return (false, "删除 LaunchAgent 失败：\(error.localizedDescription)")
        }
    }
}
