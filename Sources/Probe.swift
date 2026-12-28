// Probe.swift — 探测引擎与链路状态机
import Foundation

// MARK: - 状态

enum LinkState: String {
    case unknown        // 尚未探测
    case kernelDown     // mihomo 内核 / 外部控制 API 不可达
    case configMissing  // 未配置被监控节点
    case nodeMissing    // 内核中不存在该节点
    case timeout        // 链路超时（判定为"不通"）
    case unstable       // 单次失败，未达判定阈值（抖动）
    case degraded       // 链路通，但出口异常
    case fallback       // 链路不通，已自动降级到备用节点（流量可用，但出口非预期 IP）
    case selfFault      // socket 在、但本程序调用内核 API 失败（自身异常，非内核离线）
    case exitPending, exitFailed, chainPending, chainIssue, idle
    case ok             // 三层均通过
    case notMonitoring  // 代理组没在走被监控节点，本条链路当前未被使用
    case settling       // 真超时后已恢复拨通 / 未成链时，正在观察是否稳定（见 Stability.swift）
    case chainable      // 未配 dialer-proxy，但末端节点已连续稳定：可以去配链式代理了
    case paused         // 用户手动暂停了后台自动探测

    var label: String {
        switch self {
        case .unknown: return "检测中"
        case .kernelDown: return "内核离线"
        case .configMissing: return "未配置"
        case .nodeMissing: return "节点缺失"
        case .timeout: return "超时"
        case .unstable: return "抖动"
        case .degraded: return "出口异常"
        case .fallback: return "降级"
        case .selfFault: return "读取失败"
        case .ok: return "链路已验证"
        case .exitPending: return "出口待验证"
        case .exitFailed: return "出口校验失败"
        case .chainPending: return "链路待验证"
        case .chainIssue: return "链路异常"
        case .idle: return "链路空闲"
        case .notMonitoring: return "未监控"
        case .settling: return "观察中"
        case .chainable: return "可成链"
        case .paused: return "已暂停"
        }
    }

    var isUsable: Bool { self == .ok }

    var severity: Int {
        switch self {
        case .ok: return 0
        // 中性信息，不算异常，因此不会触发失败提醒。
        case .unknown, .notMonitoring, .chainable, .paused, .idle: return 1
        // 观察中低于「出口异常」，因此不会触发失败提醒，也不会被当成"已恢复"。
        case .unstable, .settling, .exitPending, .chainPending: return 2
        case .degraded, .fallback, .chainIssue, .exitFailed: return 3
        case .nodeMissing, .configMissing, .selfFault: return 4
        case .timeout, .kernelDown: return 5
        }
    }
}

enum ExitCheckResult {
    case match(String)
    case mismatch(String)
    case failed(String)
}

// MARK: - 快照

/// 一次延迟探测的结果（nil = 失败），用于折线图与可用率统计。
struct ProbeSample {
    let at: Date
    let ms: Int?
}

struct Snapshot {
    var state: LinkState = .unknown
    var latencyMs: Int?
    /// 前置节点自身的延迟（本机 → 前置节点）。与 latencyMs 相减可定位瓶颈在哪一段。
    var frontLatencyMs: Int?
    var latencyHistory: [Int] = []
    var exitIP: String?
    var exitIPMatches: Bool?
    var exitCheckedAt: Date?
    var exitCheckFailed = false
    var evidence = ChainEvidence()
    var configuredFront = ""
    var groupSelected: String?
    var groupMissing: Bool = false
    var liveFrontNode: String = ""
    var consecutiveFailures: Int = 0
    var lastOKAt: Date?
    var lastError: String?
    var kernelVersion: String?
    var updatedAt: Date?
    /// 探测线程自学到的 mihomo socket 路径（Clash Verge 升级后可能搬家），
    /// 交由界面线程采纳并落盘。
    var learnedSocket: String?
    var learnedHomeSocket: (host: String, port: Int)?
    /// 是否处于"已自动降级到备用节点"状态。
    var failoverActive: Bool = false
    /// 降级时实际切往的节点。
    var failoverTarget: String?
    /// 本次降级的开始时刻。
    var failoverSince: Date?
    /// 降级相关的说明（未触发时的原因、失败原因等）。
    var failoverNote: String?
    /// 配置层面是否已建立链式代理（被监控节点的 dialer-proxy 非空）。
    var chainConfigured: Bool = false
    /// 代理组未走被监控节点时，"该节点连续稳定"的计时起点；达标后自动切回。
    var reclaimSince: Date?
    /// 自动接管的相关说明。
    var reclaimNote: String?
    /// 链路自愈（自动补回 dialer-proxy）的相关说明。
    var chainRepairNote: String?
    /// 最近一小时的延迟采样（含失败），供折线图与可用率统计。
    var samples: [ProbeSample] = []
    /// 真超时恢复后的稳定观察：本段稳定期起点与需要达到的秒数（不在观察中时为 nil）。
    var settlingSince: Date?
    var settlingHoldSec: Int = 0
    /// 当前状态从何时开始（用于「已稳定 12 分钟」「已中断 3 分钟」）。
    var stateSince: Date?

    /// 指定时间窗内延迟探测的成功率（0～1）；样本不足返回 nil。
    func availability(within window: TimeInterval = 3600, now: Date = Date()) -> Double? {
        let recent = samples.filter { now.timeIntervalSince($0.at) <= window }
        guard recent.count >= 3 else { return nil }
        return Double(recent.filter { $0.ms != nil }.count) / Double(recent.count)
    }

    /// 时间窗内成功样本的延迟中位数。
    func medianLatency(within window: TimeInterval = 3600, now: Date = Date()) -> Int? {
        let ok = samples.filter { now.timeIntervalSince($0.at) <= window }.compactMap(\.ms).sorted()
        return ok.isEmpty ? nil : ok[ok.count / 2]
    }

    /// 菜单栏标题文字（不含彩色圆点）。
    func titleText(showLatency: Bool) -> String {
        switch state {
        case .ok:
            if showLatency, let ms = latencyMs { return "\(ms)ms" }
            return state.label
        case .settling:
            let held = settlingSince.map { Int(Date().timeIntervalSince($0)) } ?? 0
            return "观察中 \(held)s"
        case .chainable:
            if showLatency, let ms = latencyMs { return "可成链 \(ms)ms" }
            return "可成链"
        case .notMonitoring:
            if reclaimNote != nil {
                if showLatency, let ms = latencyMs { return "可切回 \(ms)ms" }
                return "可切回"
            }
            if let since = reclaimSince {
                let held = Int(Date().timeIntervalSince(since))
                return "观察中 \(held)s"
            }
            return "未监控"
        case .timeout:
            return chainConfigured ? "超时" : "未成链·超时"
        default:
            return state.label
        }
    }
}

// MARK: - 引擎

final class ProbeEngine {
    private var config: Config
    private let allowIntervention: Bool
    var onUpdate: ((Snapshot) -> Void)?
    /// 仅在状态"严重度"发生变化时回调，用于提醒。
    var onTransition: ((LinkState, LinkState, Snapshot) -> Void)?
    /// 自动降级实际生效时回调（在界面线程执行），用于发通知。
    var onFailover: ((FailoverNotice, Snapshot) -> Void)?

    private(set) var snapshot = Snapshot()
    private(set) var isPaused = false
    private let queue = DispatchQueue(label: "hopbar.probe")
    // 主线程切换监控对象后，丢弃旧探测返回的状态、自动识别结果和提醒。
    private var requestedRevision = 0 // 主线程
    private var probeRevision = 0     // 探测队列
    private var timer: DispatchSourceTimer?
    private var busy = false
    private var lastExitCheck = Date.distantPast
    private var lastDelayProbe = Date.distantPast
    private var frontProbes: [String: (ms: Int?, expires: Date)] = [:]
    private var exitFailStreak = 0
    /// 由探测线程独占维护的末端 socket 对端（避免跨线程改写 config）。
    private var runtimeHomeSocketHost = ""
    private var runtimeHomeSocketPort = 0
    /// 由探测线程独占维护的自动降级策略。
    private var failover: FailoverPolicy
    /// 代理组未走被监控节点时，该节点连续稳定的计时起点。
    private var reclaimUpSince: Date?
    /// 本轮稳定期是否已经提醒过"可以切过去了"。稳定会一直持续，
    /// 不设闩锁就会每隔 `reclaimStableSec` 秒打扰用户一次。
    private var reclaimNotified = false
    /// 链路自愈（补 dialer-proxy）的上一次尝试时刻与连续失败次数。
    /// 失败 3 次就停手，避免拿着一个改不动的配置反复写盘。
    private var repairLastAttempt: Date?
    private var repairFailStreak = 0
    /// 连续多少次读不到 /proxies 才判「读取失败」。单次抖动不改变结论，避免误报。
    private var readFailStreak = 0
    /// 上一次重新定位 mihomo socket 的时刻（避免失败期间每轮都去扫一遍）。
    private var lastSocketProbe = Date.distantPast
    /// 上一次发出「可以切过去了」的时刻：链路反复抖动时闩锁会被重置，
    /// 没有冷却的话一晚上能弹十几次。
    private var lastReclaimNotifyAt = Date.distantPast
    /// 内核版本号几乎不变，没必要每轮多起一个 curl 去问。
    private var lastVersionAt = Date.distantPast
    /// 末端节点超时后的稳定观察（探测线程独占）。
    private var stability: StabilityWatch

    init(config: Config, allowIntervention: Bool = false) {
        self.allowIntervention = allowIntervention
        var config = config
        if !allowIntervention { config.chainAutoRepair = false; config.failoverEnabled = false }
        self.config = config
        self.failover = ProbeEngine.policy(from: config)
        self.stability = StabilityWatch(holdSec: config.chainReadyHoldSec)
    }

    private static func policy(from cfg: Config) -> FailoverPolicy {
        var policy = FailoverPolicy(enabled: cfg.failoverEnabled,
                                    fallbackNode: cfg.resolvedFailoverNode,
                                    triggerSec: cfg.failoverTriggerSec,
                                    recoverSec: cfg.failoverRecoverSec)
        // 上次进程若是在降级状态下退出的，恢复该事实，否则重启后会永久停在
        // 「出口异常」且不再自动切回。
        if cfg.failoverEnabled, let saved = FailoverState.load(),
           !saved.target.isEmpty, saved.target != cfg.chainNode {
            policy.restore(saved)
            Log.info("恢复上次的降级状态：→ \(saved.target)（\(Text.timeAgo(saved.since))起）")
        }
        return policy
    }

    func start() {
        stop()
        guard !isPaused else { return }
        queue.async { [weak self] in self?.tick(forceExitCheck: true) }
        let t = DispatchSource.makeTimerSource(queue: queue)
        let interval = max(1.0, config.probeIntervalSec)
        t.schedule(deadline: .now() + interval, repeating: interval,
                   leeway: .milliseconds(400))
        t.setEventHandler { [weak self] in self?.tick(forceExitCheck: false) }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    func pause() {
        isPaused = true
        stop()
        queue.async { [weak self] in
            guard let self, self.isPaused else { return }
            var snap = self.snapshot
            snap.updatedAt = Date()
            snap.latencyMs = nil
            snap.lastError = "自动探测已暂停（后台不消耗流量、不发提醒）"
            self.apply(&snap, .paused)
            self.publish(snap)
        }
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        start()
    }

    func probeNow() {
        guard !isPaused else { return }
        // 单次自检不展示分段延迟，不为它额外拨号。
        let monitoring = timer != nil
        queue.async { [weak self] in self?.tick(forceExitCheck: true, fillMissingFront: monitoring) }
    }

    /// 链路自愈换了前置节点后，让引擎这一侧跟上（只改配置，不触发整轮探测）。
    /// 少了这一步，自动降级会一直把流量切往那个已经不在用的旧前置节点。
    func adoptFrontNode(_ node: String) {
        guard !node.isEmpty else { return }
        queue.async {
            guard self.config.frontNode != node else { return }
            self.config.frontNode = node
            self.failover.reconfigure(enabled: self.config.failoverEnabled,
                                      fallbackNode: self.config.resolvedFailoverNode,
                                      triggerSec: self.config.failoverTriggerSec,
                                      recoverSec: self.config.failoverRecoverSec)
        }
    }

    func reload(config newConfig: Config) {
        requestedRevision += 1
        let revision = requestedRevision
        queue.async {
            self.probeRevision = revision
            let old = self.config
            var newConfig = newConfig
            if !self.allowIntervention { newConfig.chainAutoRepair = false; newConfig.failoverEnabled = false }
            self.config = newConfig
            if old.mihomoSocket != newConfig.mihomoSocket || old.delayTestURL != newConfig.delayTestURL {
                self.frontProbes.removeAll()
            }
            self.failover.reconfigure(enabled: newConfig.failoverEnabled,
                                      fallbackNode: newConfig.resolvedFailoverNode,
                                      triggerSec: newConfig.failoverTriggerSec,
                                      recoverSec: newConfig.failoverRecoverSec)
            self.stability.holdSec = max(0, newConfig.chainReadyHoldSec)
            if old.chainNode != newConfig.chainNode { self.stability.reset() }
            self.lastExitCheck = .distantPast
            self.lastDelayProbe = .distantPast
            self.exitFailStreak = 0
            self.runtimeHomeSocketHost = newConfig.homeSocketHost
            self.runtimeHomeSocketPort = newConfig.homeSocketPort
            // 只有换了被监控节点，历史采样才失去意义；改个开关不该把统计清零。
            self.snapshot.exitIPMatches = nil
            self.snapshot.exitIP = nil
            self.snapshot.exitCheckFailed = false
            if old.chainNode != newConfig.chainNode {
                self.snapshot = Snapshot()
                self.reclaimUpSince = nil
                self.reclaimNotified = false
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.requestedRevision == revision else { return }
                self.start()
            }
        }
    }

    // MARK: 单次探测

    private func tick(forceExitCheck: Bool, fillMissingFront: Bool = true) {
        if busy || isPaused { return }
        busy = true
        defer { busy = false }

        let cfg = config
        let api = MihomoClient(socket: cfg.mihomoSocket)
        var snap = snapshot
        snap.updatedAt = Date()
        snap.learnedHomeSocket = nil
        snap.learnedSocket = nil
        snap.chainRepairNote = nil
        snap.lastError = nil

        // ---- 1. 内核可达性 + 节点存在性 ----
        guard let proxies = api.proxies() else {
            readFailStreak += 1
            let reason = api.lastFailure ?? "原因未知"
            // 暂时撤销旧的绿色结论，达到失败阈值后才告警。
            snap = Snapshot(latencyHistory: snap.latencyHistory, lastOKAt: snap.lastOKAt,
                            updatedAt: Date(), samples: snap.samples)
            lastExitCheck = .distantPast
            if readFailStreak < max(1, cfg.failThreshold), snapshot.state != .unknown {
                apply(&snap, .unstable)
                snap.lastError = "读取内核 API 失败（第 \(readFailStreak) 次）：\(reason)"
                publish(snap)
                return
            }
            // socket 会随 Clash Verge 升级而搬家（2.5.5 就把内核改成系统服务托管、
            // 路径整个换掉）。持续读不到时定期重新定位一次，定位到了立刻切过去继续跑，
            // 不必等用户重启程序，也不用用户手工改配置。
            if Date().timeIntervalSince(lastSocketProbe) > 60 {
                lastSocketProbe = Date()
                if let found = cfg.resolveSocket(preferred: ""), found != cfg.mihomoSocket {
                    config.mihomoSocket = found
                    frontProbes.removeAll()
                    snap.learnedSocket = found
                    snap.lastError = "mihomo socket 已变更，正在切换到 \(found)"
                    Log.info("mihomo socket 重新定位：\(cfg.mihomoSocket) → \(found)")
                    publish(snap)
                    return
                }
            }
            // socket 存在却调不通 ⇒ 问题在本程序侧（例如句柄耗尽），
            // 不要一律归咎于内核，否则会出现"Verge 界面明明正常却显示内核离线"。
            if FileManager.default.fileExists(atPath: cfg.mihomoSocket) {
                // 再探一次最轻量的端点，把两种完全不同的故障分开：
                //   /version 也失败 ⇒ 本程序的子进程调用层坏了（重启程序才能恢复）；
                //   /version 正常   ⇒ 内核在线，只是 /proxies 读不动（响应大、内核正忙）。
                let kernelAlive = api.version() != nil
                apply(&snap, .selfFault)
                snap.lastError = kernelAlive
                    ? "读不到 /proxies：\(reason)。（/version 正常，内核在线；疑似响应过大或内核正忙）"
                    : "本程序调不动内核 API：\(reason)。（连 /version 也失败，socket 虽在但本程序自身异常）"
            } else {
                apply(&snap, .kernelDown)
                snap.lastError = "mihomo 外部控制 API 不可达：\(cfg.mihomoSocket)"
            }
            if readFailStreak == max(1, cfg.failThreshold) {
                Log.info("内核读取失败：\(snap.lastError ?? "")")
            }
            publish(snap)
            return
        }
        if readFailStreak > 0 {
            Log.info("内核读取已恢复（此前连续失败 \(readFailStreak) 次）")
        }
        readFailStreak = 0
        if snap.kernelVersion == nil || Date().timeIntervalSince(lastVersionAt) > 300 {
            lastVersionAt = Date()
            snap.kernelVersion = api.version() ?? snap.kernelVersion
        }

        guard !cfg.chainNode.isEmpty else {
            snap = Snapshot(state: .configMissing)
            snap.lastError = "未指定或存在多个链式节点，请在设置 → 监控对象中选择"
            publish(snap)
            return
        }
        guard let nodeDict = proxies[cfg.chainNode] as? [String: Any] else {
            snap = Snapshot(state: .nodeMissing)
            lastExitCheck = .distantPast
            snap.lastError = "内核中不存在节点「\(cfg.chainNode)」"
            publish(snap)
            return
        }
        let previousSelected = snap.groupSelected
        let rawFront = nodeDict["dialer-proxy"] as? String ?? ""
        var liveFront = ChainEvidence.leaf(rawFront, in: proxies) ?? ""
        snap.configuredFront = rawFront
        snap.liveFrontNode = liveFront
        snap.chainConfigured = !rawFront.isEmpty

        let groupName = cfg.proxyGroup.isEmpty
            ? ChainEvidence.group(for: cfg.chainNode, in: proxies) : cfg.proxyGroup
        let group = groupName.flatMap { JSON.dict(proxies[$0]) }
        let groupCandidates = JSON.strings(group?["all"])
        let selected = group?["now"] as? String
        snap.groupSelected = selected.flatMap { ChainEvidence.leaf($0, in: proxies) ?? $0 }
        snap.groupMissing = group == nil || selected == nil
        if previousSelected != snap.groupSelected || snapshot.liveFrontNode != liveFront {
            lastExitCheck = .distantPast
            exitFailStreak = 0
            snap.exitIPMatches = nil
            snap.exitIP = nil
            snap.frontLatencyMs = nil
        }

        // ---- 2.5 链路自愈：末端节点的 dialer-proxy 丢了就补回前置节点 ----
        // 这是"链路会悄悄退化成直连"的唯一补救点：组选中项和出口 IP 都看不出来，
        // 只有这个字段能判。只在此字段为空时动手，因此不会破坏正常配置。
        if allowIntervention, !snap.chainConfigured, cfg.chainAutoRepair,
           !cfg.chainNode.isEmpty,
           Date().timeIntervalSince(repairLastAttempt ?? .distantPast) > 60,
           repairFailStreak < 3 {
            repairLastAttempt = Date()
            let outcome = ChainRepair.repair(cfg: cfg, api: api, groupMembers: groupCandidates)
            snap.chainRepairNote = outcome.note
            if outcome.ok {
                repairFailStreak = 0
                snap.configuredFront = outcome.front
                liveFront = ChainEvidence.leaf(outcome.front, in: proxies) ?? ""
                snap.chainConfigured = true
                snap.liveFrontNode = liveFront
                Log.info("链路自愈成功：\(outcome.note)")
            } else {
                repairFailStreak += 1
                Log.info("链路自愈失败(\(repairFailStreak)/3)：\(outcome.note)")
            }
        }

        // 一次采样同时用于识别对端和统计连接，保留接口失败与空列表的区别。
        if runtimeHomeSocketHost.isEmpty, !cfg.homeSocketHost.isEmpty {
            runtimeHomeSocketHost = cfg.homeSocketHost
            runtimeHomeSocketPort = cfg.homeSocketPort
        }
        let connections = api.connections()
        if runtimeHomeSocketHost.isEmpty, !liveFront.isEmpty, let connections,
           let target = ChainEvidence.endpoint(in: connections, front: liveFront, node: cfg.chainNode, proxies: proxies) {
            runtimeHomeSocketHost = target.host
            runtimeHomeSocketPort = target.port
            snap.learnedHomeSocket = target
        }
        snap.evidence = ChainEvidence.observe(connections, host: runtimeHomeSocketHost,
                                              port: runtimeHomeSocketPort, front: liveFront)

        // ---- 4. 节点延迟探测（经该节点自身 dialer-proxy 链路拨号） ----
        // 仅当未成链、或当前代理组未选中被监控节点时，才将后台主动拨号间隔拉长到至少 60 秒（省流量、防裸连阻断）；
        // 当用户正在使用被监控节点时按正常周期探测，且刚切回时立即探测。
        let activelyUsingNode = snap.groupSelected == cfg.chainNode
        let justSwitchedToNode = (previousSelected != snap.groupSelected) && (snap.groupSelected == cfg.chainNode)
        let backgroundInterval = max(60.0, cfg.probeIntervalSec)
        let shouldSkipBackgroundProbe = (!snap.chainConfigured || !activelyUsingNode)
            && !forceExitCheck
            && !justSwitchedToNode
            && (snap.latencyMs != nil || snap.consecutiveFailures > 0)
            && Date().timeIntervalSince(lastDelayProbe) < backgroundInterval

        var delayFailed = false
        var stabilityEvent: StabilityWatch.Event = .none
        if shouldSkipBackgroundProbe {
            delayFailed = snap.consecutiveFailures > 0
        } else {
            lastDelayProbe = Date()
            switch api.delay(node: cfg.chainNode, url: cfg.delayTestURL, timeoutMs: cfg.probeTimeoutMs) {
            case .ok(let ms):
                snap.latencyMs = ms
                snap.latencyHistory.append(ms)
                if snap.latencyHistory.count > 12 { snap.latencyHistory.removeFirst() }
                snap.lastOKAt = Date()
                snap.consecutiveFailures = 0
                record(&snap, ms)
            case .timeout:
                record(&snap, nil)
                delayFailed = true
                snap.consecutiveFailures += 1
                snap.lastError = "链路拨号超时（\(cfg.chainNode)）"
                // 失败必须清空：否则菜单一直挂着上一次成功的毫秒数，
                // 看起来像"链路正常、只是偶发慢"，掩盖了当前这次是真的超时。
                snap.latencyMs = nil
            case .error(let message):
                record(&snap, nil)
                delayFailed = true
                snap.consecutiveFailures += 1
                snap.lastError = "链路拨号失败：\(message)"
                snap.latencyMs = nil
            }
            let hard = delayFailed && snap.consecutiveFailures >= max(1, cfg.failThreshold)
            stabilityEvent = stability.feed(now: Date(), ok: !delayFailed, hardFailure: hard)
        }

        // ---- 4a. 超时后的稳定观察：真断过的节点要连续稳定一段时间才算"可以链式代理了" ----
        let hardFailure = delayFailed && snap.consecutiveFailures >= max(1, cfg.failThreshold)
        let settling = stability.observing
        snap.settlingSince = settling ? stability.stableSince : nil
        snap.settlingHoldSec = Int(stability.holdSec)

        // ---- 4b. 前置节点延迟：优先读内核缓存，仅给正在使用的实际前置补测 ----
        let usingChain = snap.chainConfigured && activelyUsingNode
        let front = liveFront.isEmpty ? cfg.frontNode : liveFront
        var frontMs: Int?
        if !front.isEmpty, front != cfg.chainNode {
            if delayFailed {
                frontMs = shouldSkipBackgroundProbe ? snap.frontLatencyMs
                    : probeFront(front, api: api, diagnose: true)
            } else if !liveFront.isEmpty {
                frontMs = Self.cachedDelay(proxies[front])
                if frontMs == nil, usingChain, fillMissingFront {
                    frontMs = probeFront(front, api: api, diagnose: false)
                }
            }
        }
        snap.frontLatencyMs = snap.chainConfigured ? frontMs : nil
        if delayFailed && shouldSkipBackgroundProbe {
            snap.lastError = snapshot.lastError
        } else if delayFailed {
            if let ms = frontMs {
                snap.lastError = snap.chainConfigured
                    // 前置可达而链式末端不可达 → 问题落在末端 socket 那一段
                    ? "前置节点正常（\(ms)ms），末端 socket 一段异常"
                    // 未成链时谈不上"整条链路中断"，只能确定末端节点自己拨不通；
                    // 前置可达这件事单独说，别混进链路结论里。
                    : "链路未建立（无 dialer-proxy），末端节点拨号失败；前置节点本身正常（\(ms)ms）"
            } else if !front.isEmpty, front != cfg.chainNode {
                snap.lastError = snap.chainConfigured
                    ? "前置节点亦不可达，整条链路中断"
                    : "链路未建立（无 dialer-proxy），末端节点与前置节点均不可达"
            }
        }

        // ---- 5. 端到端出口 IP 校验（低频、权威；节点拨号失败时绝不雪上加霜） ----
        if !usingChain || delayFailed || cfg.proxyPort == 0 {
            // 节点中断或离开链路后，恢复当轮必须重新校验，不能沿用旧的匹配。
            snap.exitIP = nil
            snap.exitIPMatches = nil
            snap.exitCheckFailed = false
            snap.exitCheckedAt = nil
            exitFailStreak = 0
            lastExitCheck = .distantPast
        } else {
            // 首次（lastExitCheck == .distantPast）立即校验；
            // 已匹配时按 exitCheckIntervalSec 低频复核；未匹配或失败后至少退避 60s，防止连环请求打挂家宽节点。
            let interval = (snap.exitIPMatches == true)
                ? max(30.0, cfg.exitCheckIntervalSec)
                : max(60.0, min(cfg.exitCheckIntervalSec, 90.0))
            let due = forceExitCheck || Date().timeIntervalSince(lastExitCheck) >= interval
            if due {
                lastExitCheck = Date()
                performExitCheck(cfg: cfg, snap: &snap)
            }
        }

        // ---- 5b. 自动降级（链路持续超时 → 备用节点；恢复后切回） ----
        let notice = applyFailover(cfg: cfg, api: api, candidates: groupCandidates,
                                   chainUsable: !delayFailed, snap: &snap)
        snap.failoverActive = failover.active
        snap.failoverTarget = failover.active ? failover.target : nil
        snap.failoverSince = failover.since

        // ---- 5c. 代理组没走被监控节点时：稳定到点就提醒用户去切 ----
        let reclaimNotice = applyReclaim(cfg: cfg, chainUsable: !delayFailed, snap: &snap)

        // ---- 6. 状态判定 ----
        if failover.active {
            // 已降级：链路本身仍不可用，但流量已改走备用节点，出口不再是预期 IP。
            apply(&snap, .fallback)
            snap.lastError = "已自动降级：\(cfg.chainNode) 不可用，流量经「\(failover.target)」，"
                + "出口待重新核验（\(snap.exitIP ?? "待校验")）"
        } else if !snap.chainConfigured {
            // 没有 dialer-proxy 时「链式代理」根本不存在，拿出口 IP 去判「出口异常」毫无意义。
            // 此时唯一有用的问题是：末端 SOCKS5 节点自己稳不稳，能不能去给它配前置了。
            // 单次偶发抖动（!hardFailure）不跳去 .notMonitoring，避免状态反复横跳。
            let held = stability.heldSec(now: Date()) ?? 0
            let hold = Int(stability.holdSec)
            if delayFailed {
                apply(&snap, hardFailure ? .timeout : .unstable)
                snap.settlingSince = nil
            } else if held >= hold {
                apply(&snap, .chainable)
                snap.settlingSince = nil
                snap.lastError = "内核里「\(cfg.chainNode)」没有 dialer-proxy，链式代理此刻未生效。"
                    + "它已连续稳定 \(Text.duration(Double(held)))，可以在 Clash Verge「链式代理」里重新连接"
            } else {
                apply(&snap, .settling)
                snap.settlingSince = stability.stableSince
                snap.lastError = "内核里「\(cfg.chainNode)」没有 dialer-proxy，链式代理此刻未生效。正在观察它是否稳定"
                    + "（\(held)s / \(hold)s），稳定后菜单栏将显示「可成链」"
            }
        } else if snap.groupMissing {
            apply(&snap, .chainPending)
            snap.lastError = "无法确认代理组选中项，请在设置中选择代理组"
        } else if let selected = snap.groupSelected, selected != cfg.chainNode {
            // 代理组没在走被监控节点：此刻出口校验、延迟抖动描述的都**不是**这条链路。
            // 硬按期望出口去比对会得出"出口异常"，而那是用户自己另外选的节点 —— 属误报。
            apply(&snap, .notMonitoring)
            snap.lastError = "代理组「\(cfg.proxyGroup)」当前选中「\(selected)」，"
                + "未在走被监控节点「\(cfg.chainNode)」"
        } else if delayFailed {
            apply(&snap, snap.consecutiveFailures >= max(1, cfg.failThreshold) ? .timeout : .unstable)
        } else {
            let state = snap.verdict(settling: settling,
                                     exitFailureThresholdReached: exitFailStreak >= max(1, cfg.failThreshold))
            apply(&snap, state)
            switch state {
            case .degraded: snap.lastError = "实测出口 IP 与期望不匹配"
            case .chainIssue: snap.lastError = snap.observationLabel
            case .exitFailed, .exitPending:
                snap.lastError = snap.exitCheckFailed ? "出口校验失败，等待复核" :
                    (cfg.proxyPort == 0 ? "出口校验已关闭" : "请设置期望出口 IP")
            case .chainPending:
                snap.lastError = snap.evidence.observation == .unreadable
                    ? "连接表读取失败，无法确认链路" : "无法确认前置节点或末端对端，请在设置中核对末端 socket 地址"
            case .idle: snap.lastError = "已配置，采样时未观察到目标连接"
            case .settling: snap.lastError = "节点已恢复，正在观察稳定性"
            default: break
            }
        }

        var notices = [notice, reclaimNotice].compactMap { $0 }
        if case .becameReady(let held, let outage) = stabilityEvent, snap.state == .ok {
            notices.append(.chainReady(
                node: cfg.chainNode, stableSec: held, chainConfigured: true,
                front: snap.liveFrontNode, outageSince: outage))
        }
        publish(snap, notices: notices)
    }

    /// 按实际前置复用补测结果，失败也退避。末端拨号失败时仍需即时诊断。
    private func probeFront(_ node: String, api: MihomoClient, diagnose: Bool) -> Int? {
        let now = Date()
        frontProbes = frontProbes.filter { $0.value.expires > now }
        if !diagnose, let recent = frontProbes[node] { return recent.ms }

        let timeout = diagnose ? config.probeTimeoutMs : min(2000, config.probeTimeoutMs)
        var ms: Int?
        if case .ok(let delay) = api.delay(node: node, url: config.delayTestURL, timeoutMs: timeout) {
            ms = delay
        }
        frontProbes[node] = (ms, Date().addingTimeInterval(ms == nil ? 120 : 300))
        return ms
    }

    /// 读取内核在 /proxies 里已缓存的最近一次有效延迟（>0），避免每轮额外发网络请求陪测前置节点。
    private static func cachedDelay(_ value: Any?) -> Int? {
        guard let dict = value as? [String: Any],
              let history = dict["history"] as? [[String: Any]],
              let last = history.last,
              let ms = JSON.int(last["delay"]), ms > 0 else { return nil }
        return ms
    }

    // MARK: 自动降级

    /// 评估并执行降级/恢复。返回实际生效的事件（用于通知），无动作时返回 nil。
    private func applyFailover(cfg: Config, api: MihomoClient, candidates: [String],
                               chainUsable: Bool, snap: inout Snapshot) -> FailoverNotice? {
        guard allowIntervention, cfg.failoverEnabled, !cfg.proxyGroup.isEmpty, !snap.groupMissing else {
            snap.failoverNote = nil
            return nil
        }
        let decision = failover.evaluate(now: Date(), chainNode: cfg.chainNode,
                                         chainUsable: chainUsable,
                                         groupSelected: snap.groupSelected)
        switch decision {
        case .switchTo(let node):
            guard candidates.contains(node) else {
                snap.failoverNote = "备用节点「\(node)」不在代理组「\(cfg.proxyGroup)」的候选列表中，未切换"
                return nil
            }
            let from = snap.groupSelected ?? cfg.chainNode
            guard api.select(group: cfg.proxyGroup, node: node) else {
                snap.failoverNote = "切换到备用节点「\(node)」被内核拒绝"
                return nil
            }
            failover.markSwitched(target: node, original: from, at: Date())
            FailoverState(target: node, original: from, since: failover.since ?? Date()).save()
            snap.groupSelected = node        // 立即反映，避免同一轮重复判定
            snap.failoverNote = "已自动降级：「\(from)」持续超时 ≥\(Int(failover.triggerSec))s"
            Log.info("自动降级：\(from) → \(node)")
            return .switchedTo(node: node, from: from)

        case .switchBack(let node):
            guard api.select(group: cfg.proxyGroup, node: node) else {
                snap.failoverNote = "切回「\(node)」被内核拒绝"
                return nil
            }
            failover.markSwitchedBack()
            FailoverState.clear()
            snap.groupSelected = node
            snap.failoverNote = "链路已恢复 ≥\(Int(failover.recoverSec))s，已自动切回"
            Log.info("自动恢复：切回 \(node)")
            return .switchedBack(node: node)

        case .halted(let why):
            // 已放弃对代理组的接管，落盘的状态随之作废，避免下次启动误恢复。
            FailoverState.clear()
            snap.failoverNote = why
            return nil

        case .idle:
            snap.failoverNote = failover.note
            return nil
        }
    }

    // MARK: 稳定提醒（原「兜底接管」）

    /// 代理组当前没走被监控节点时，持续观察该节点自身是否稳定，
    /// 连续稳定达到 `reclaimStableSec` 就**提醒用户"可以切过去了"**。
    ///
    /// **它不做任何切换。** 组选中项交给用户与 Clash Verge —— 用户明确要求
    /// 「别切换了，就提醒我就行了」；而且"把组选到末端节点"本身也建立不了链式代理。
    ///
    /// 为什么需要它：组没选被监控节点时，本条链路根本没被使用，界面上看不出它其实
    /// 已经恢复可用；不提醒的话用户永远不会知道该切回去了。
    ///
    /// 稳定判定用 `api.delay` 对节点本身做探测：它绕开代理组选中项、直接经该节点拨号，
    /// 因此组选在哪里都不影响结论。
    ///
    /// 前提条件：该节点必须已配 `dialer-proxy`（`snap.chainConfigured`）。
    /// 否则选了它也只是直连，谈不上"可用的链路"。
    private func applyReclaim(cfg: Config, chainUsable: Bool,
                              snap: inout Snapshot) -> FailoverNotice? {
        snap.reclaimNote = nil
        let hold = cfg.reclaimStableSec
        // 降级期间由 FailoverPolicy 全权处理，两套逻辑不同时插手。
        guard hold > 0, !failover.active,
              !cfg.chainNode.isEmpty, !cfg.proxyGroup.isEmpty,
              snap.groupSelected != nil, !snap.groupMissing,
              snap.groupSelected != cfg.chainNode else {
            reclaimUpSince = nil
            reclaimNotified = false
            snap.reclaimSince = nil
            snap.reclaimNote = nil
            return nil
        }
        // 「链式」的成立与否取决于该节点定义里有没有 dialer-proxy，而不是代理组选没选它。
        // 没有 dialer-proxy 时它只是个直连出口，切上去也成不了链路，提醒没有意义。
        guard snap.chainConfigured else {
            reclaimUpSince = nil
            reclaimNotified = false
            snap.reclaimSince = nil
            snap.reclaimNote = "「\(cfg.chainNode)」无 dialer-proxy（当前为直连出口），"
                + "切过去也建立不了链式代理"
            return nil
        }
        // 只有"连续失败达到判定阈值"才算真的不稳定。单次抖动不清零：
        // 部分链路会偶发单点超时，
        // 若要求零失败才能攒满 2 分钟，判定会被无休止地重置、几乎永不达标。
        if !chainUsable, snap.consecutiveFailures >= max(1, cfg.failThreshold) {
            reclaimUpSince = nil
            reclaimNotified = false
            snap.reclaimSince = nil
            return nil
        }
        if reclaimUpSince == nil { reclaimUpSince = Date() }
        guard let since = reclaimUpSince else { return nil }
        snap.reclaimSince = since
        let held = Date().timeIntervalSince(since)
        guard held >= hold else { return nil }

        snap.reclaimNote = "「\(cfg.chainNode)」已连续稳定 \(Int(held)) 秒，可以切过去了"
        // 只提醒一次：稳定状态会一直持续，不设闩锁就会每 `hold` 秒打扰一次。
        guard !reclaimNotified else { return nil }
        reclaimNotified = true
        let cooldown = max(0, cfg.reclaimCooldownMin) * 60
        guard Date().timeIntervalSince(lastReclaimNotifyAt) >= cooldown else {
            Log.info("稳定提醒（冷却中，未弹出）：\(snap.reclaimNote ?? "")")
            return nil
        }
        lastReclaimNotifyAt = Date()
        Log.info("稳定提醒：\(snap.reclaimNote ?? "")")
        return .suggestSwitch(node: cfg.chainNode, stableSec: Int(held))
    }

    // MARK: 出口校验

    private func performExitCheck(cfg: Config, snap: inout Snapshot) {
        snap.exitCheckedAt = Date()
        snap.exitCheckFailed = false
        switch ExitCheck.run(cfg: cfg) {
        case .match(let ip):
            snap.exitIP = ip
            snap.exitIPMatches = true
            exitFailStreak = 0
        case .mismatch(let ip):
            snap.exitIP = ip
            snap.exitIPMatches = cfg.expectedExitIPs.isEmpty ? nil : false
            exitFailStreak = 0
        case .failed:
            exitFailStreak += 1
            snap.exitIP = nil
            snap.exitIPMatches = nil
            snap.exitCheckFailed = true
        }
    }

    // MARK: 发布

    private func apply(_ snap: inout Snapshot, _ newState: LinkState) {
        snap.state = newState
    }

    /// 记一次延迟采样，只保留最近一小时。
    private func record(_ snap: inout Snapshot, _ ms: Int?) {
        let now = Date()
        snap.samples.append(ProbeSample(at: now, ms: ms))
        if let first = snap.samples.first, now.timeIntervalSince(first.at) > 3600 {
            snap.samples.removeAll { now.timeIntervalSince($0.at) > 3600 }
        }
    }

    private func publish(_ snap: Snapshot, notices: [FailoverNotice] = []) {
        var snap = snap
        let old = snapshot.state
        if snap.state != old || snap.stateSince == nil { snap.stateSince = Date() }
        snapshot = snap
        let captured = snap
        let revision = probeRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.requestedRevision == revision else { return }
            self.onUpdate?(captured)
            if captured.state != old {
                self.onTransition?(old, captured.state, captured)
            }
            for notice in notices { self.onFailover?(notice, captured) }
        }
    }
}

// MARK: - 端到端出口 IP 校验

enum ExitCheck {
    static func run(cfg: Config) -> ExitCheckResult {
        var lastError = "无可用的校验端点"
        // 单轮最多尝试前 2 个端点；若首个端点已因超时失败，说明代理链路本身正卡顿，
        // 立即停手不再连发后续请求，避免把脆弱的家宽 socket 彻底堵死。
        for url in cfg.exitCheckURLs.prefix(2) {
            let args = [
                "-q", "-sS", "--proto", "=http,https",
                "-m", String(format: "%.1f", cfg.exitCheckTimeoutSec),
                "-x", "http://127.0.0.1:\(cfg.proxyPort)",
                "--noproxy", "",
                "-w", "\n%{http_code}",
                "--", url,
            ]
            let r = Exec.run(Bin.curl, args, timeout: cfg.exitCheckTimeoutSec + 1.5)
            if r.timedOut {
                lastError = "请求超时（\(host(of: url))）"
                break
            }
            guard r.ok else {
                lastError = "curl 退出码 \(r.status)（\(host(of: url))）"
                continue
            }
            guard let cut = r.output.lastIndex(of: "\n") else {
                lastError = "响应格式异常（\(host(of: url))）"
                continue
            }
            let code = r.output[r.output.index(after: cut)...].trimmingCharacters(in: .whitespacesAndNewlines)
            let ip = r.output[..<cut].trimmingCharacters(in: .whitespacesAndNewlines)
            var v4 = in_addr()
            var v6 = in6_addr()
            guard code == "200", !ip.utf8.contains(0),
                  inet_pton(AF_INET, ip, &v4) == 1 || inet_pton(AF_INET6, ip, &v6) == 1 else {
                lastError = "出口响应无效（\(host(of: url))）"
                continue
            }
            if cfg.expectedExitIPs.contains(ip) {
                return .match(ip)
            }
            return .mismatch(ip)
        }
        return .failed(lastError)
    }

    private static func host(of url: String) -> String {
        Text.firstMatch(#"^[a-z]+://([^/]+)"#, in: url) ?? url
    }
}
