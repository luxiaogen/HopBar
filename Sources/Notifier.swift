// Notifier.swift — 系统通知与诊断文本
import AppKit

enum Notifier {
    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 通过 osascript 投递系统通知（尽力而为，失败静默）。
    /// 放到后台执行：osascript 冷启动要几百毫秒，放在界面线程上会让菜单栏卡一下。
    static func post(title: String, body: String) {
        let script = "display notification \"\(escape(body))\" with title \"\(escape(title))\""
        DispatchQueue.global(qos: .utility).async {
            _ = Exec.run(Bin.osascript, ["-e", script], timeout: 5)
        }
    }

    static func alert(title: String, message: String) {
        let run = {
            let a = NSAlert()
            a.messageText = title
            a.informativeText = message
            a.alertStyle = .informational
            a.addButton(withTitle: "好")
            a.runModal()
        }
        if Thread.isMainThread { run() } else { DispatchQueue.main.async(execute: run) }
    }
}

// MARK: - 诊断摘要

enum Diagnostics {
    /// The clipboard uses a fixed allowlist, never arbitrary node names, file paths or API errors.
    static func summary(_ snap: Snapshot) -> String {
        [
            "HopBar · \(snap.state.label)",
            "节点可达性：\(snap.nodeLabel)",
            "出口 IP：\(snap.exitLabel)",
            "链路观测：\(snap.observationLabel)",
            "节点延迟：\(snap.latencyMs.map { "\($0) ms" } ?? "—")",
            "连续失败：\(snap.consecutiveFailures)"
        ].joined(separator: "\n")
    }

    static func text(config: Config, snapshot snap: Snapshot) -> String {
        var lines = [summary(snap)]
        lines.append("被监控节点：\(config.chainNode)")
        lines.append("代理组：\(config.proxyGroup)（当前选中 \(snap.groupSelected ?? "—")）")
        lines.append("配置前置：\(snap.configuredFront.isEmpty ? "—" : snap.configuredFront)")
        lines.append("实际前置：\(snap.liveFrontNode.isEmpty ? "—" : snap.liveFrontNode)")
        lines.append("期望出口 IP：\(config.expectedExitIPs.joined(separator: ", "))")
        lines.append("实测出口 IP：\(snap.exitIP ?? "—")")
        if let ms = snap.frontLatencyMs { lines.append("前置延迟：\(ms) ms") }
        if let a = snap.availability() {
            lines.append("近 1 小时节点探测成功率 " + String(format: "%.1f%%", a * 100)
                + (snap.medianLatency().map { "，中位延迟 \($0) ms" } ?? ""))
        }
        if let err = snap.lastError { lines.append("备注：\(err)") }
        return lines.joined(separator: "\n")
    }

    /// 环境自检信息，供 --selftest / --diag 输出。
    /// 只做**本地**检查（文件在不在），不碰网络也不起子进程——`--selftest` 紧接着
    /// 就要跑真实探测，这里拖时间没有意义。
    /// - Parameter cfg: 调用方已完成 socket 定位的配置。默认自己读一次，
    ///   但 `--selftest` 会先把配置解析完（socket 可能因 Verge 升级而搬家）再传进来，
    ///   否则这里会打印一个已经不存在的旧路径，与紧随其后的"已重新定位"自相矛盾。
    static func environment(_ cfg: Config = Config.load()) -> [String] {
        var lines: [String] = []
        let source = Config.settingsSource
        let hasSocket = FileManager.default.fileExists(atPath: cfg.mihomoSocket)
        lines.append("系统　　　　：\(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("配置文件　　：\((source ?? Config.fileURL).path)"
            + (source == nil ? "（不存在，将使用默认值）" : ""))
        lines.append("内核 socket ：\(cfg.mihomoSocket)"
            + (hasSocket ? "" : "（文件不存在，内核可能没起来）"))
        lines.append("本地代理口　：127.0.0.1:\(cfg.proxyPort)（端到端出口校验用）")
        lines.append("Verge 配置目录：\(ChainRepair.configHome(cfg)?.path ?? "（未找到，链路自愈不可用）")"
            + (cfg.vergeDirSetting.isEmpty ? "（自动）" : "（设置指定）"))
        lines.append("内核程序　　：\(ChainRepair.mihomoBinary(cfg) ?? "（未找到，自愈时跳过预校验）")"
            + (cfg.mihomoBinSetting.isEmpty ? "（自动）" : "（设置指定）"))
        lines.append("socket 设置 ：\(cfg.socketSetting.isEmpty ? "自动" : cfg.socketSetting)"
            + (cfg.socketExtraCandidates.isEmpty ? "" : "，备用 \(cfg.socketExtraCandidates.count) 个"))
        for w in Config.lastWarnings { lines.append("⚠︎ 设置文件　：\(w)") }
        return lines
    }
}
