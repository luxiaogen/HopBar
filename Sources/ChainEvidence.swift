// Shared by the menu, diagnostics and automatic discovery.
import Foundation

struct ChainEvidence {
    enum Observation: String {
        case unknown = "待观测"
        case unreadable = "连接表读取失败"
        case idle = "空闲"
        case confirmed = "已观测经前置"
        case inconsistent = "存在未匹配前置的连接"
    }

    var observation: Observation = .unknown
    var total = 0
    var chained = 0

    /// Keep the configured group name separate from its current leaf. Cycles cannot prove a route.
    static func leaf(_ name: String, in proxies: [String: Any]) -> String? {
        var current = name
        var visited = Set<String>()
        while !current.isEmpty, visited.insert(current).inserted {
            guard let entry = JSON.dict(proxies[current]) else { return nil }
            if let next = entry["now"] as? String {
                current = next
            } else {
                let kind = entry["type"] as? String ?? ""
                guard entry["all"] == nil,
                      !["Direct", "Reject", "RejectDrop", "Pass", "PassRule", "Dns"].contains(kind)
                else { return nil }
                return current
            }
        }
        return nil
    }

    static func group(for node: String, in proxies: [String: Any]) -> String? {
        var groups = proxies.keys.filter { JSON.strings(JSON.dict(proxies[$0])?["all"]).contains(node) }
        if groups.count > 1 { groups.removeAll { $0 == "GLOBAL" } }
        if groups.count == 1 { return groups.first }
        let active = groups.filter { JSON.dict(proxies[$0])?["now"] as? String == node }
        return active.count == 1 ? active.first : nil
    }

    static func endpoint(in connections: [[String: Any]], front: String, node: String,
                         proxies: [String: Any]) -> (host: String, port: Int)? {
        // 同一实际前置可服务多条链。只看到一条活动连接也不能把它归给指定节点。
        for (name, value) in proxies where name != node {
            if let other = JSON.dict(value)?["dialer-proxy"] as? String,
               leaf(other, in: proxies) == front { return nil }
        }
        var candidate: (host: String, port: Int)?
        for conn in connections {
            guard let md = JSON.dict(conn["metadata"]), md["type"] as? String == "Inner",
                  JSON.strings(conn["chains"]).contains(front),
                  let host = md["destinationIP"] as? String, !host.isEmpty,
                  let port = JSON.int(md["destinationPort"]), (1...65535).contains(port) else { continue }
            if let old = candidate, old != (host, port) { return nil }
            candidate = (host, port)
        }
        return candidate
    }

    static func observe(_ connections: [[String: Any]]?, host: String, port: Int, front: String) -> Self {
        guard let connections else { return Self(observation: .unreadable) }
        guard !front.isEmpty else { return Self() }
        guard !host.isEmpty else { return Self(observation: connections.isEmpty ? .idle : .unknown) }
        var result = Self()
        for conn in connections {
            guard let md = JSON.dict(conn["metadata"]), md["destinationIP"] as? String == host,
                  port == 0 || JSON.int(md["destinationPort"]) == port else { continue }
            result.total += 1
            if JSON.strings(conn["chains"]).contains(front) { result.chained += 1 }
        }
        if result.total == 0 { result.observation = .idle }
        else if result.total == result.chained { result.observation = .confirmed }
        else { result.observation = .inconsistent }
        return result
    }
}

extension Snapshot {
    var nodeLabel: String {
        if latencyMs != nil { return "可达" }
        return consecutiveFailures > 0 ? "探测失败" : "未检测"
    }

    var exitLabel: String {
        guard let match = exitIPMatches else { return exitCheckFailed ? "校验失败" : "未核验" }
        return match ? "匹配" : "不匹配"
    }

    var observationLabel: String {
        let result = evidence.observation
        if result == .unknown || result == .unreadable { return result.rawValue }
        return "\(result.rawValue)（经前置 \(evidence.chained)/\(evidence.total)）"
    }

    /// Only called for a selected, configured chain after a successful node probe.
    /// Positive evidence of a fault takes priority over missing evidence and idle traffic.
    func verdict(settling: Bool, exitFailureThresholdReached: Bool) -> LinkState {
        guard latencyMs != nil else { return .unknown }
        if exitIPMatches == false { return .degraded }
        if evidence.observation == .inconsistent { return .chainIssue }
        if exitFailureThresholdReached { return .exitFailed }
        if settling { return .settling }
        if exitIPMatches != true { return .exitPending }
        switch evidence.observation {
        case .confirmed: return .ok
        case .idle: return .idle
        case .unreadable, .unknown: return .chainPending
        case .inconsistent: return .chainIssue
        }
    }
}
