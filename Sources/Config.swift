// Config.swift — 配置模型、读写与自动探测
import Foundation

// MARK: - 配置

struct Config: Codable {
    /// mihomo（Clash Verge 内核）外部控制 unix socket 路径。
    /// Clash Verge Rev 默认关闭 TCP 外部控制，仅暴露 unix socket。
    var mihomoSocket: String = "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
    /// 承载该节点的代理组（Selector）名称，用于读取当前选中项。
    var proxyGroup: String = ""
    /// 被监控的链式节点名称（其配置含 dialer-proxy，即"末端 socket"的出口节点）。
    var chainNode: String = ""
    /// 前置中转节点名称（chainNode 的 dialer-proxy）。
    var frontNode: String = ""
    /// 期望的出口 IP。匹配只代表出口校验通过。
    var expectedExitIPs: [String] = []
    /// 末端 socket 的对端地址，用于从连接表中直接观测该 socket 存活情况。
    var homeSocketHost: String = ""
    var homeSocketPort: Int = 0
    /// 本地混合代理端口，用于做真实端到端出口校验。
    var proxyPort: Int = 7897
    /// 节点延迟探测使用的 URL。
    var delayTestURL: String = "http://www.gstatic.com/generate_204"
    /// 链路探测周期（秒）。
    var probeIntervalSec: Double = 15
    /// 延迟探测超时（毫秒，传给 mihomo）。
    var probeTimeoutMs: Int = 6500
    /// 端到端出口 IP 校验周期（秒）。
    var exitCheckIntervalSec: Double = 300
    /// 端到端出口 IP 校验超时（秒）。
    var exitCheckTimeoutSec: Double = 8
    var checkAIExits = true
    var aiService: AIService = .claude
    /// 出口 IP 校验端点，依次回退。
    var exitCheckURLs: [String] = [
        "https://ipinfo.io/ip",
        "https://api.ipify.org",
    ]
    /// 连续失败多少次才判定为"不通"（抑制网络抖动导致的误报）。
    var failThreshold: Int = 2
    /// 判定为"不通"时发出系统通知。
    var notifyOnFailure: Bool = true
    /// 判定为"不通"时播放提示音（默认关闭：系统通知已足够，提示音在链路反复
    /// 抖动时过于聒噪；需要时可从菜单「失败时提示音」重新打开）。
    var soundOnFailure: Bool = false
    /// 在菜单栏标题中显示延迟数值。
    var showLatencyInTitle: Bool = true
    /// 链路持续超时后，自动把代理组切到备用节点（见 Failover.swift）。
    /// 默认关闭：本程序定位是"只监控、只提醒"，不替用户改动代理组的选中项。
    var failoverEnabled: Bool = false
    /// 降级时切往的节点；留空则使用 frontNode。
    var failoverNode: String = ""
    /// 链路持续不可用多少秒后触发降级（墙钟计时）。
    var failoverTriggerSec: Double = 45
    /// 链路恢复后需连续可用多少秒才自动切回（墙钟计时）。
    var failoverRecoverSec: Double = 30
    /// 代理组没在走被监控节点时，该节点自身连续稳定多少秒就**提醒一次**
    /// 「可以切过去了」。0 = 关闭。
    /// **只提醒、不切换**——组选中项由用户与 Clash Verge 决定
    /// （见 ProbeEngine.applyReclaim）。
    var reclaimStableSec: Double = 120
    /// 末端节点真超时之后，要连续稳定多少秒才重新报「通」并提醒一次
    /// 「节点已稳定，可以链式代理了」。期间状态为「观察中」。0 = 关闭（一恢复就报通）。
    var chainReadyHoldSec: Double = 60
    /// 链路断了（末端节点丢了 dialer-proxy）时自动补回前置节点（见 ChainRepair.swift）。
    var chainAutoRepair: Bool = false
    /// 可选的前置节点筛选条件。空值仅使用明确记录的前置。
    var chainFrontKeyword: String = ""
    /// 前置节点延迟上限（毫秒）。实测超过就不选它，避免把链路接到一个坏前置上。
    var chainFrontMaxMs: Int = 300

    // ---- 检测路径（设置文件「[检测路径]」节；空 = 自动） ----
    /// 用户在设置文件里写的内核 socket（空 = 自动定位）。`mihomoSocket` 是运行时实际在用的值。
    var socketSetting: String = ""
    /// 额外的 socket 候选路径。
    var socketExtraCandidates: [String] = []
    /// Clash Verge 用户配置目录（空 = 自动查找）。
    var vergeDirSetting: String = ""
    /// verge-mihomo 可执行文件（空 = 自动查找）。
    var mihomoBinSetting: String = ""

    // ---- 体验 ----
    /// 链路通但整段延迟超过此值时圆点显示黄色（0 = 不提示）。
    var slowLatencyMs: Int = 800
    /// 两次「可以切过去了」提醒之间的最短间隔（分钟）。
    var reclaimCooldownMin: Double = 30
    /// 睡眠唤醒后的静默期（秒），期间不发提醒。
    var wakeGraceSec: Double = 45
    /// 免打扰时段，如 "23:00-08:00"；空 = 不启用。
    var quietHours: String = ""

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/hopbar")
    }

    /// 人类可读的设置文件（中文 INI 风格，见 Settings.swift）。
    static var fileURL: URL { directory.appendingPathComponent("settings.conf") }

    /// 已有 HopBar 设置优先。旧版只作为首次导入的来源，绝不移动或改写它。
    static var settingsSource: URL? {
        let old = directory.deletingLastPathComponent().appendingPathComponent("virnetcard")
        return [fileURL, old.appendingPathComponent("settings.conf"), old.appendingPathComponent("config.json")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// 最近一次读取设置文件时发现的问题（第几行写错了等），供菜单与 CLI 展示。
    static var lastWarnings: [String] = []

    // MARK: 容错解码（缺键走默认值，便于升级配置）

    private enum CodingKeys: String, CodingKey {
        case mihomoSocket, proxyGroup, chainNode, frontNode, expectedExitIPs
        case homeSocketHost, homeSocketPort, proxyPort, delayTestURL
        case probeIntervalSec, probeTimeoutMs, exitCheckIntervalSec, exitCheckTimeoutSec
        case exitCheckURLs, checkAIExits, aiService, failThreshold, notifyOnFailure, soundOnFailure, showLatencyInTitle
        case failoverEnabled, failoverNode, failoverTriggerSec, failoverRecoverSec
        case reclaimStableSec
        case chainAutoRepair, chainFrontKeyword, chainFrontMaxMs
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        mihomoSocket = c.fallback(.mihomoSocket, d.mihomoSocket)
        proxyGroup = c.fallback(.proxyGroup, d.proxyGroup)
        chainNode = c.fallback(.chainNode, d.chainNode)
        frontNode = c.fallback(.frontNode, d.frontNode)
        expectedExitIPs = c.fallback(.expectedExitIPs, d.expectedExitIPs)
        homeSocketHost = c.fallback(.homeSocketHost, d.homeSocketHost)
        homeSocketPort = c.fallback(.homeSocketPort, d.homeSocketPort)
        proxyPort = c.fallback(.proxyPort, d.proxyPort)
        delayTestURL = c.fallback(.delayTestURL, d.delayTestURL)
        probeIntervalSec = c.fallback(.probeIntervalSec, d.probeIntervalSec)
        probeTimeoutMs = c.fallback(.probeTimeoutMs, d.probeTimeoutMs)
        exitCheckIntervalSec = c.fallback(.exitCheckIntervalSec, d.exitCheckIntervalSec)
        exitCheckTimeoutSec = c.fallback(.exitCheckTimeoutSec, d.exitCheckTimeoutSec)
        exitCheckURLs = c.fallback(.exitCheckURLs, d.exitCheckURLs)
        checkAIExits = c.fallback(.checkAIExits, d.checkAIExits)
        aiService = c.fallback(.aiService, d.aiService)
        failThreshold = c.fallback(.failThreshold, d.failThreshold)
        notifyOnFailure = c.fallback(.notifyOnFailure, d.notifyOnFailure)
        soundOnFailure = c.fallback(.soundOnFailure, d.soundOnFailure)
        showLatencyInTitle = c.fallback(.showLatencyInTitle, d.showLatencyInTitle)
        failoverEnabled = c.fallback(.failoverEnabled, d.failoverEnabled)
        failoverNode = c.fallback(.failoverNode, d.failoverNode)
        failoverTriggerSec = c.fallback(.failoverTriggerSec, d.failoverTriggerSec)
        failoverRecoverSec = c.fallback(.failoverRecoverSec, d.failoverRecoverSec)
        reclaimStableSec = c.fallback(.reclaimStableSec, d.reclaimStableSec)
        // 旧 JSON 也可能包含已自动写入的开启值，迁移时保留默认关闭。
        chainFrontKeyword = c.fallback(.chainFrontKeyword, d.chainFrontKeyword)
        chainFrontMaxMs = c.fallback(.chainFrontMaxMs, d.chainFrontMaxMs)
    }

    /// 降级时实际切往的节点：未显式指定则取前置节点。
    var resolvedFailoverNode: String {
        failoverNode.isEmpty ? frontNode : failoverNode
    }

    // MARK: 持久化

    /// 所有读取都无副作用。菜单栏首次启动或显式保存时才写入新目录。
    static func load() -> Config {
        lastWarnings = []
        guard let source = settingsSource else { return Config() }
        do {
            if source.pathExtension == "json" {
                return try JSONDecoder().decode(Config.self, from: Data(contentsOf: source))
            }
            let (cfg, warnings) = Settings.parse(try String(contentsOf: source, encoding: .utf8))
            lastWarnings = warnings
            return cfg
        } catch {
            lastWarnings = ["无法读取设置文件 " + source.path]
            return Config()
        }
    }

    // MARK: mihomo socket 定位

    /// 外部控制 socket 的候选路径。
    ///
    /// Clash Verge 2.5.5 起把内核交给系统服务托管，socket 从
    /// `/tmp/verge/verge-mihomo.sock`（用户态内核）搬到了
    /// `/var/run/clash-verge-service/users/<uid>/verge-mihomo.sock`，
    /// 升级后旧路径会被整个删掉。这类路径属于第三方产品的实现细节，
    /// 因此这里把所有已知形态列全、逐个探活，别写死一个。
    func socketCandidates(preferred: String) -> [String] {
        var list: [String] = []
        func add(_ path: String) {
            let p = Settings.expandPath(path)
            if !p.isEmpty, !list.contains(p) { list.append(p) }
        }
        // 用户在设置文件里指定的路径与额外候选永远排在最前。
        add(socketSetting)
        add(preferred)
        for extra in socketExtraCandidates { add(extra) }
        add("/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock")
        add("/tmp/verge/verge-mihomo.sock")
        return list
    }

    /// 逐个探活，返回第一个能应答的 socket；都不可用返回 nil。
    /// 用最轻量的 `/version` 探测，不会对内核造成负担。
    func resolveSocket(preferred: String) -> String? {
        for path in socketCandidates(preferred: preferred)
        where FileManager.default.fileExists(atPath: path) {
            if MihomoClient(socket: path).version() != nil { return path }
        }
        return nil
    }

    /// 读取配置；若尚未指定被监控节点，则现场自动探测一次（不做网络校验、不落盘）。
    /// 供 CLI 与 GUI 启动路径共用。
    static func loadOrDetect() -> (config: Config, notes: [String]) {
        var cfg = load()
        var notes: [String] = []
        // 内核 socket 会随 Clash Verge 升级而搬家，启动时先重新定位一次。
        // 设置里写的是「自动」时只在内存里更新，不回写文件（保持「自动」）。
        if let resolved = cfg.resolveSocket(preferred: cfg.mihomoSocket),
           resolved != cfg.mihomoSocket {
            if !cfg.socketSetting.isEmpty {
                notes.append("设置里的内核 socket 连不上，临时改用 \(resolved)")
            }
            cfg.mihomoSocket = resolved
        }
        guard cfg.chainNode.isEmpty else { return (cfg, notes) }
        let detected = cfg.detected(includeEndpoint: false)
        return (detected.config, notes + detected.notes)
    }

    /// 写入设置文件：已存在则**原位**更新变化的行（保留用户注释与写法），否则生成带说明的完整文件。
    func save() throws {
        let url = Config.fileURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text: String
        if let source = Config.settingsSource, source.pathExtension == "conf" {
            let existing = try String(contentsOf: source, encoding: .utf8)
            text = Settings.merge(existing, with: self)
            if source == url && text == existing { return }
        } else {
            text = Settings.render(self)
        }
        try text.write(to: url, atomically: true, encoding: .utf8)
        Config.lastSavedText = text
    }

    /// 本程序自己最近一次写入的内容。热重载监听据此区分「用户改了文件」与「我自己刚写的」。
    static var lastSavedText: String?

    /// 只补全能唯一确定的目标。真实出口不能自行证明它符合用户预期。
    func detected(includeEndpoint: Bool = true) -> (config: Config, notes: [String], success: Bool) {
        var cfg = self
        var notes: [String] = []

        if let live = cfg.resolveSocket(preferred: cfg.mihomoSocket) { cfg.mihomoSocket = live }
        let client = MihomoClient(socket: cfg.mihomoSocket)
        guard let proxies = client.proxies() else {
            return (self, ["无法读取 /proxies，未更改监控对象"], false)
        }
        let candidates = proxies.keys.filter { name in
            guard let entry = JSON.dict(proxies[name]), entry["all"] == nil,
                  let front = entry["dialer-proxy"] as? String else { return false }
            return !front.isEmpty
        }.sorted()
        if cfg.chainNode.isEmpty {
            guard candidates.count == 1 else {
                let why = candidates.isEmpty ? "未发现链式节点" :
                    "发现多个链式节点：\(candidates.joined(separator: "、"))"
                return (self, [why + "。请在设置 → 监控对象中选择被监控节点"], false)
            }
            cfg.chainNode = candidates[0]
        }
        guard candidates.contains(cfg.chainNode),
              let front = JSON.dict(proxies[cfg.chainNode])?["dialer-proxy"] as? String else {
            return (self, ["指定节点不存在或未配置前置，请在设置中确认监控对象"], false)
        }
        cfg.frontNode = front
        notes.append("被监控节点「\(cfg.chainNode)」，前置「\(front)」")
        if cfg.proxyGroup.isEmpty {
            cfg.proxyGroup = ChainEvidence.group(for: cfg.chainNode, in: proxies) ?? ""
        }
        if cfg.proxyGroup.isEmpty {
            notes.append("无法唯一确定代理组，请在设置中选择代理组")
        }
        if includeEndpoint, cfg.homeSocketHost.isEmpty, let leaf = ChainEvidence.leaf(front, in: proxies),
           let list = client.connections(),
           let target = ChainEvidence.endpoint(in: list, front: leaf, node: cfg.chainNode, proxies: proxies) {
            cfg.homeSocketHost = target.host
            cfg.homeSocketPort = target.port
            notes.append("识别到末端对端 \(target.host):\(target.port)")
        }
        if cfg.expectedExitIPs.isEmpty { notes.append("请设置期望出口 IP，未设置时仅展示实测结果") }
        return (cfg, notes, true)
    }
}

private extension KeyedDecodingContainer {
    func fallback<T: Decodable>(_ key: Key, _ def: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? def
    }
}
