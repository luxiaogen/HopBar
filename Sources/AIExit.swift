import Foundation

enum AIService: String, CaseIterable, Codable {
    case claude = "Claude", gemini = "Gemini", antigravity = "Antigravity", codex = "Codex"

    var selectionTitle: String { self == .codex ? "仅 Codex" : "\(rawValue) + Codex" }
    var selectedServices: [Self] { self == .codex ? [.codex] : [self, .codex] }

    // 只向能返回本次请求 IP 和国家的站点发起检测。其余服务仅观察连接表。
    var traceHost: String? {
        switch self {
        case .claude, .codex: return hosts.first
        case .gemini, .antigravity: return nil
        }
    }

    var hosts: [String] {
        switch self {
        case .gemini: return ["gemini.google.com", "generativelanguage.googleapis.com"]
        case .antigravity:
            return ["antigravity.google.com", "daily-cloudcode-pa.googleapis.com",
                    "aicode.googleapis.com", "businessaicode.googleapis.com"]
        case .claude: return ["api.anthropic.com", "anthropic.com", "claude.ai", "claudeusercontent.com"]
        case .codex: return ["chatgpt.com", "openai.com"]
        }
    }
}

// 只读网站返回的本次请求信息。不依据节点名、机房代码或本机地区猜测国家。
struct AITrace {
    let ip: String
    let code: String
    let ms: Int
    var name: String { Locale(identifier: "zh_Hans").localizedString(forRegionCode: code) ?? code }

    static func parse(_ body: String, host: String, ms: Int) -> Self? {
        var fields: [String: String] = [:]
        for line in body.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, ["ip", "loc", "h"].contains(pair[0]) else { continue }
            guard fields.updateValue(String(pair[1]), forKey: String(pair[0])) == nil else { return nil }
        }
        var v4 = in_addr(), v6 = in6_addr()
        guard fields["h"]?.lowercased() == host, let ip = fields["ip"], !ip.utf8.contains(0),
              inet_pton(AF_INET, ip, &v4) == 1 || inet_pton(AF_INET6, ip, &v6) == 1,
              let code = fields["loc"]?.uppercased(), code.utf8.count == 2,
              !["XX", "ZZ"].contains(code), Locale.Region.isoRegions.contains(Locale.Region(code)) else { return nil }
        return Self(ip: ip, code: code, ms: ms)
    }

    static func check(_ service: AIService, port: Int) -> Self? {
        guard let host = service.traceHost, (1...65535).contains(port) else { return nil }
        let start = ProcessInfo.processInfo.systemUptime
        let result = Exec.run(Bin.curl, [
            "-q", "-s", "--proto", "=https", "--max-time", "6", "--max-filesize", "16384",
            "--proxy", "http://127.0.0.1:\(port)", "--noproxy", "", "-w", "\n%{http_code}",
            "--", "https://\(host)/cdn-cgi/trace"
        ], timeout: 7)
        guard result.ok, result.output.hasSuffix("\n200") else { return nil }
        let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        return parse(String(result.output.dropLast(4)), host: host, ms: ms)
    }
}

struct AINetwork: Equatable {
    var directMode = false
    var tun: Bool?
    var advisory: String?
    var nodes: [AIService: Set<String>] = [:]
    var counts: [AIService: Int] = [:]
    var canReadConnections = false
    var canReadMode = false

    static func read(socket: String) -> Self {
        let api = MihomoClient(socket: socket)
        return Self(config: api.runtimeConfig() ?? [:], connections: api.connections())
    }

    init(config: [String: Any] = [:], connections: [[String: Any]]? = nil) {
        let mode = (config["mode"] as? String)?.lowercased()
        canReadMode = mode == "direct" || mode == "rule" || mode == "global"
        directMode = mode == "direct"
        let options = JSON.dict(config["tun"])
        tun = options?["enable"] as? Bool
        if tun == false {
            advisory = "TUN 未开启，未使用代理的应用可能直连。"
        } else if tun == true {
            if options?["auto-route"] as? Bool == false {
                advisory = "未启用自动路由，请确认应用流量经过代理。"
            } else if let dns = options?["dns-hijack"] as? [String], dns.isEmpty {
                advisory = "TUN 未接管 DNS，请核对域名解析设置。"
            }
        } else {
            advisory = "无法确认 TUN 状态。"
        }
        canReadConnections = connections != nil
        for conn in connections ?? [] {
            guard let raw = JSON.dict(conn["metadata"])?["host"] as? String else { continue }
            let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard let service = AIService.allCases.first(where: { service in
                service.hosts.contains { host == $0 || host.hasSuffix("." + $0) }
            }) else { continue }
            counts[service, default: 0] += 1
            guard let node = JSON.strings(conn["chains"]).first, !node.isEmpty else { continue }
            nodes[service, default: []].insert(node)
        }
    }

    func direct(_ service: AIService) -> Bool {
        directMode || nodes[service]?.contains(where: { $0.uppercased() == "DIRECT" }) == true
    }
}

struct AIReference: Codable, Equatable {
    let code: String
    let ip: String?

    static let key = "AIExitReferences"
    static func load() -> [AIService: Self] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([AIService: Self].self, from: data)) ?? [:]
    }
}

struct AIReport {
    var selection: AIService = .claude
    var services: [AIService] { selection.selectedServices }
    var probeServices: [AIService] { traceServices.filter { !network.direct($0) } }
    var traces: [AIService: AITrace] = [:]
    var network = AINetwork()
    var expected: [String] = []
    var checkedAt = Date()
    var baseline: [AIService: AIReference] = [:]

    subscript(service: AIService) -> AITrace? { traces[service] }

    mutating func observe(_ next: AINetwork) {
        network = next
        if unavailable != nil { traces.removeAll() }
        for service in services where next.direct(service) {
            traces[service] = nil
        }
    }

    var unavailable: String? {
        if !network.canReadConnections { return "无法读取连接表，请检查 Clash Verge" }
        if !network.canReadMode { return "无法确认代理模式，请检查 Clash Verge" }
        return nil
    }

    var traceServices: [AIService] { services.filter { $0.traceHost != nil } }

    func reference(includeIP: Bool) -> [AIService: AIReference]? {
        guard unavailable == nil, -checkedAt.timeIntervalSinceNow < 75,
              !services.contains(where: network.direct) else { return nil }
        var result: [AIService: AIReference] = [:]
        for service in traceServices {
            guard let trace = self[service], !mismatch(service) else { return nil }
            result[service] = AIReference(code: trace.code, ip: includeIP ? trace.ip : nil)
        }
        return result
    }

    func baselineChange(_ service: AIService) -> String? {
        guard let normal = baseline[service], let trace = self[service] else { return nil }
        if normal.code != trace.code { return "出口国家已变：\(normal.code) → \(trace.code)" }
        if let ip = normal.ip, ip != trace.ip { return "出口 IP 与记住的不同" }
        return nil
    }

    var headline: String {
        if network.directMode { return "代理处于直连模式" }
        if let service = services.first(where: network.direct) { return "\(service.rawValue) 相关连接正在直连" }
        if services.contains(where: mismatch) { return "出口 IP 不符合预期" }
        if let service = services.first(where: { baselineChange($0) != nil }) { return "\(service.rawValue) 出口已变化" }
        if let unavailable { return unavailable }
        if traces.isEmpty && checkedAt == .distantPast { return "正在检测出口…" }
        if traceServices.contains(where: { self[$0] == nil }) { return "出口待确认" }
        if traceServices.allSatisfy({ baseline[$0] != nil }) { return "出口符合预期" }
        return "正在监控 AI 连接"
    }

    func mismatch(_ service: AIService) -> Bool {
        guard !expected.isEmpty, let trace = self[service] else { return false }
        return !expected.contains(trace.ip)
    }

    var badge: String {
        if network.directMode { return "直连!" }
        if services.contains(where: network.direct) && traces.isEmpty { return "直连!" }
        let codes = traceServices.map { self[$0]?.code ?? "?" }
        let warning = services.contains { network.direct($0) || mismatch($0) || baselineChange($0) != nil }
        let badge = Set(codes).count == 1 ? codes[0] : codes.joined(separator: "/")
        return badge + (warning ? "!" : "")
    }

    func title(for status: String) -> String { "\(badge) \(status)" }

    var summary: String {
        services.map { service in
            let status: String
            if network.direct(service) { status = "直连" }
            else if service.traceHost != nil { status = self[service]?.name ?? (checkedAt == .distantPast ? "检测中" : "未测到") }
            else if !network.canReadConnections { status = "无法读取" }
            else { status = network.counts[service] == nil ? "暂无连接" : "有连接" }
            return service.rawValue + " " + status + (mismatch(service) || baselineChange(service) != nil ? " ⚠︎" : "")
        }.joined(separator: "  ·  ")
    }
}

// 按服务独立去重，失败不能沿用旧国家码，也不能抹去上次成功的比较基准。
struct AIAlerts {
    private var last: [AIService: AITrace] = [:]
    private var failures: [AIService: Int] = [:]
    private var risks: [AIService: String] = [:]
    private var lastIPNotice: [AIService: Date] = [:]
    private var directServices = Set<AIService>()
    private var lastDirectNotice: [AIService: Date] = [:]
    private var unreadable = 0

    // 本地连接采样不计入网站检测失败次数。
    mutating func observe(_ report: AIReport, now: Date = Date()) -> String? {
        var changes: [String] = []
        if let reason = report.unavailable {
            unreadable += 1
            if unreadable == 2 { changes.append(reason) }
        } else {
            unreadable = 0
        }
        let direct = Set(report.services.filter(report.network.direct))
        for service in direct.subtracting(directServices) {
            failures[service] = 0
            if now.timeIntervalSince(lastDirectNotice[service] ?? .distantPast) >= 60 {
                changes.append("\(service.rawValue) 相关流量可能直连，请检查代理规则")
                lastDirectNotice[service] = now
            }
        }
        directServices = direct
        return changes.isEmpty ? nil : changes.joined(separator: "\n")
    }

    mutating func update(_ report: AIReport, now: Date = Date(), checked: Set<AIService>? = nil) -> String? {
        var changes: [String] = []
        for service in report.services {
            var risk: String?
            let name = service.rawValue
            if report.network.direct(service) || checked?.contains(service) == false { continue }
            if let trace = report[service] {
                failures[service] = 0
                risk = report.mismatch(service) ? "与链路期望 IP 不同" : report.baselineChange(service)
                if risk == nil, let old = last[service] {
                    if old.code != trace.code {
                        changes.append("\(name) \(old.name) → \(trace.name)")
                    } else if report.baseline[service] == nil, old.ip != trace.ip,
                              now.timeIntervalSince(lastIPNotice[service] ?? .distantPast) >= 300 {
                        changes.append("\(name) 出口 IP 已变更")
                        lastIPNotice[service] = now
                    }
                }
                last[service] = trace
            } else if service.traceHost != nil {
                failures[service, default: 0] += 1
                if failures[service] == 1 { continue }
                risk = "连续两次未测到出口，请检查代理"
            }
            if let risk, risks[service] != risk { changes.append("\(name) \(risk)") }
            risks[service] = risk
        }
        return changes.isEmpty ? nil : changes.joined(separator: "\n")
    }
}
