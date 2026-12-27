// Stability.swift — 末端 SOCKS5 节点"超时后是否已经稳定下来"的观察期
//
// 动因：部分 SOCKS5 节点时不时会超时一阵。超时刚结束时立刻报「通」并不可靠——
// 它常常好一会儿又断。用户要的是：超时之后继续探测，**连续稳定一段时间**再告诉我
// 「SOCKS5 节点已经稳了，可以链式代理了」。
//
// 口径（与 applyReclaim 一致）：只有「连续失败达到 failThreshold」才算真的断，
// 才会清零稳定计时；单次抖动不清零，否则遇到周期性单点超时，
// 观察期几乎永远攒不满。
//
// 纯逻辑、不触网，因此可用 --stability-test 离线验证。
import Foundation

struct StabilityWatch {
    /// 需要连续稳定多少秒才算"可以链式代理了"。0 = 关闭本功能（回到旧行为）。
    var holdSec: Double

    /// 当前这段稳定期的起点（nil = 此刻并不处于稳定期）。
    private(set) var stableSince: Date?
    /// 最近一次"真超时"的开始时刻；稳定达标后清空。非 nil 表示"断过、还没稳下来"。
    private(set) var outageSince: Date?
    /// 自上次真超时（或程序启动）以来，是否已经连续稳定达标。
    private(set) var ready = false

    enum Event: Equatable {
        case none
        /// 从一次真超时里恢复过来，且本轮刚刚稳定达标。
        case becameReady(stableSec: Int, outageSince: Date)
    }

    init(holdSec: Double) {
        self.holdSec = max(0, holdSec)
    }

    var enabled: Bool { holdSec > 0 }

    /// 喂一次探测结果。
    /// - ok: 本轮延迟探测是否成功。
    /// - hardFailure: 连续失败是否已达判定阈值（即状态会被判为「超时」）。
    mutating func feed(now: Date, ok: Bool, hardFailure: Bool) -> Event {
        guard enabled else { return .none }
        if hardFailure {
            stableSince = nil
            ready = false
            if outageSince == nil { outageSince = now }
            return .none
        }
        // 单次抖动：不清零稳定计时，也不开启新的稳定期。
        guard ok else { return .none }
        if stableSince == nil { stableSince = now }
        guard !ready, let since = stableSince else { return .none }
        let held = now.timeIntervalSince(since)
        guard held >= holdSec else { return .none }
        ready = true
        // 没断过（例如刚启动）就不算"恢复"，不必提醒。
        guard let outage = outageSince else { return .none }
        outageSince = nil
        return .becameReady(stableSec: Int(held), outageSince: outage)
    }

    /// 是否应显示「观察中」：只在"真断过、还没稳下来"时。
    /// 从没断过就不观察，否则程序一启动要白等几分钟才显示「通」。
    var observing: Bool { enabled && !ready && outageSince != nil }

    /// 已稳定的秒数（不在稳定期时为 nil）。关闭时视为"立即稳定"。
    func heldSec(now: Date) -> Int? {
        guard enabled else { return 0 }
        return stableSince.map { Int(now.timeIntervalSince($0)) }
    }

    /// 换了被监控节点：之前的观察对新节点毫无意义。
    mutating func reset() {
        stableSince = nil
        outageSince = nil
        ready = false
    }
}
