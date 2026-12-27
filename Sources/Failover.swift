// Failover.swift — 链路持续超时后自动把代理组切到备用节点，链路恢复后自动切回
//
// 设计要点：
// 1. 判定基于「墙钟时长」而非「失败次数」。故障时单轮探测会因各级超时串行叠加而
//    显著变慢（实测从 4s 膨胀到 20s+），若按次数计时会严重误判"已经超时很久"。
// 2. 仅在「代理组当前正选中被监控节点」时才介入。用户手动切到别的节点即视为
//    人类接管，本程序不再自动切回，避免与用户操作互相打架。
// 3. 所有决策集中在 FailoverPolicy（纯逻辑），因此可用 --failover-test 离线验证。
import Foundation

/// 一次评估得出的动作。
enum FailoverDecision: Equatable {
    /// 无需动作。
    case idle
    /// 降级：把代理组切到备用节点。
    case switchTo(node: String)
    /// 恢复：把代理组切回原节点。
    case switchBack(node: String)
    /// 停止自动干预，并给出原因。
    case halted(String)
}

/// 实际生效后的对外事件，供通知与日志使用。
enum FailoverNotice {
    case switchedTo(node: String, from: String)
    case switchedBack(node: String)
    /// 代理组没在走被监控节点，而该节点已持续稳定 —— **只提醒，不代用户切换**。
    case suggestSwitch(node: String, stableSec: Int)
    /// 末端节点超时后已连续稳定（见 Stability.swift）——**只提醒**。
    case chainReady(node: String, stableSec: Int, chainConfigured: Bool, front: String, outageSince: Date)

    var recovered: Bool {
        switch self {
        case .switchedBack, .chainReady: return true
        default: return false
        }
    }

    var title: String {
        switch self {
        case .switchedTo: return "已自动降级"
        case .switchedBack: return "已切回监控节点"
        case .suggestSwitch: return "可以切回被监控节点了"
        case .chainReady(let node, _, let chained, _, _):
            return chained ? "「\(node)」已稳定，链路已验证" : "「\(node)」已稳定，可以链式代理了"
        }
    }

    var message: String {
        switch self {
        case .switchedTo(let node, let from):
            return "链路持续超时，已自动从「\(from)」切换到「\(node)」"
        case .switchedBack(let node):
            return "节点已恢复，已自动切回「\(node)」"
        case .suggestSwitch(let node, let stableSec):
            return "「\(node)」已连续稳定 \(stableSec) 秒，仅确认节点可达。"
                + "代理组当前没在走它，需要你自己切过去。"
        case .chainReady(_, let stableSec, let chained, let front, let outageSince):
            let down = Text.duration(Date().timeIntervalSince(outageSince) - Double(stableSec))
            let head = "超时约 \(down) 后恢复，已连续稳定 \(Text.duration(Double(stableSec)))。"
            return chained
                ? head + "链路经前置「\(front)」，出口与前置均已核验。"
                : head + "它目前没有 dialer-proxy，可以在 Clash Verge 的「链式代理」里给它配前置节点了。"
        }
    }
}

struct FailoverPolicy {
    var enabled: Bool
    /// 降级时切往的节点（调用方已把"空则取前置节点"的兜底逻辑解析掉）。
    var fallbackNode: String
    var triggerSec: Double
    var recoverSec: Double

    /// 当前是否处于本程序造成的降级状态。
    private(set) var active = false
    /// 降级时切往的节点。
    private(set) var target = ""
    /// 降级前组里的选中项（恢复时切回它）。
    private(set) var originalNode = ""
    /// 本次降级的开始时刻。
    private(set) var since: Date?
    /// 链路持续不可用的起点。
    private var chainDownSince: Date?
    /// 链路持续可用的起点。
    private var chainUpSince: Date?
    /// 一旦人类接管，记录原因并停止动作（需重新配置才恢复）。
    private(set) var haltedReason: String?

    init(enabled: Bool, fallbackNode: String, triggerSec: Double, recoverSec: Double) {
        self.enabled = enabled
        self.fallbackNode = fallbackNode
        self.triggerSec = max(5, triggerSec)
        self.recoverSec = max(5, recoverSec)
    }

    /// 应用新配置。保留"是否已降级"这一既成事实，只重置计时与停止标记，
    /// 否则用户在中途拨动开关会让程序忘记自己正停在备用节点上。
    mutating func reconfigure(enabled: Bool, fallbackNode: String,
                              triggerSec: Double, recoverSec: Double) {
        let kept = (active, target, originalNode, since)
        self = FailoverPolicy(enabled: enabled, fallbackNode: fallbackNode,
                              triggerSec: triggerSec, recoverSec: recoverSec)
        if enabled { (active, target, originalNode, since) = kept }
    }

    /// 记录已成功切到备用节点。
    mutating func markSwitched(target: String, original: String, at now: Date) {
        active = true
        self.target = target
        originalNode = original
        since = now
        chainUpSince = nil
    }

    /// 用上次进程留下的切换事实恢复「已降级」状态。
    mutating func restore(_ state: FailoverState) {
        active = true
        target = state.target
        originalNode = state.original
        since = state.since
        chainUpSince = nil
    }

    /// 记录已成功切回原节点。
    mutating func markSwitchedBack() {
        active = false
        target = ""
        originalNode = ""
        since = nil
        chainDownSince = nil
        chainUpSince = nil
    }

    /// 供界面显示的附加说明。
    var note: String? { haltedReason }

    mutating func evaluate(now: Date, chainNode: String,
                           chainUsable: Bool, groupSelected: String?) -> FailoverDecision {
        guard enabled else { return .idle }
        guard !fallbackNode.isEmpty, fallbackNode != chainNode else {
            return .halted("未配置可用的备用节点（failoverNode / frontNode 均为空）")
        }
        guard haltedReason == nil else { return .idle }

        if chainUsable {
            if chainUpSince == nil { chainUpSince = now }
            chainDownSince = nil
        } else {
            if chainDownSince == nil { chainDownSince = now }
            chainUpSince = nil
        }

        // 降级期间：只等链路恢复，不重复切换。
        if active {
            if let sel = groupSelected, sel != target {
                active = false
                haltedReason = "代理组选择已被手动改为「\(sel)」，停止自动干预"
                return .halted(haltedReason!)
            }
            if let up = chainUpSince, now.timeIntervalSince(up) >= recoverSec {
                return .switchBack(node: originalNode.isEmpty ? chainNode : originalNode)
            }
            return .idle
        }

        // 未降级：组没在用被监控节点时不介入，避免覆盖用户的手动选择。
        guard groupSelected == chainNode else { return .idle }
        if let down = chainDownSince, now.timeIntervalSince(down) >= triggerSec {
            return .switchTo(node: fallbackNode)
        }
        return .idle
    }
}

// MARK: - 降级状态的跨进程持久化

/// 「已降级」这一事实必须跨进程存活。
///
/// 否则本程序只要在降级期间重启一次（升级、手动重启、异常退出后重拉），就会忘记
/// "组里现在停在的备用节点是自己切过去的"，随后从 `evaluate` 看就是"用户改过选择"，
/// 于是**永远停在「出口异常」且再也不会自动切回**——恰恰废掉了本功能的全部价值。
///
/// 只在**本程序亲自执行过切换**时落盘，因此恢复出来的状态必定是自己造成的，
/// 不会把"用户本来就手动选了备用节点"误判为自己的降级。
struct FailoverState: Codable {
    /// 降级时切往的节点。
    var target: String
    /// 降级前组里的选中项。
    var original: String
    /// 本次降级的开始时刻。
    var since: Date

    static var fileURL: URL {
        Config.fileURL.deletingLastPathComponent().appendingPathComponent("failover.json")
    }

    static func load() -> FailoverState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? JSONDecoder().decode(FailoverState.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
