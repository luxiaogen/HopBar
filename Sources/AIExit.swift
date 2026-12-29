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
        case .claude: return ["api.anthropic.com"]
        case .codex: return ["chatgpt.com"]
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

struct AINetwork {
    var directMode = false
    var tun: Bool?
    var nodes: [AIService: Set<String>] = [:]
    var canReadConnections = false

    init(config: [String: Any] = [:], connections: [[String: Any]]? = nil) {
        directMode = (config["mode"] as? String)?.lowercased() == "direct"
        tun = JSON.dict(config["tun"])?["enable"] as? Bool
        canReadConnections = connections != nil
        for conn in connections ?? [] {
            guard let host = (JSON.dict(conn["metadata"])?["host"] as? String)?.lowercased(),
                  let service = AIService.allCases.first(where: { $0.hosts.contains(host) }),
                  let node = JSON.strings(conn["chains"]).first, !node.isEmpty else { continue }
            nodes[service, default: []].insert(node)
        }
    }

    func direct(_ service: AIService) -> Bool {
        directMode || nodes[service]?.contains(where: { $0.uppercased() == "DIRECT" }) == true
    }
}

struct AIReport {
    var selection: AIService = .claude
    var services: [AIService] { selection.selectedServices }
    var probeServices: [AIService] { services.filter { $0.traceHost != nil && !network.direct($0) } }
    var traces: [AIService: AITrace] = [:]
    var network = AINetwork()
    var expected: [String] = []
    let checkedAt = Date()

    subscript(service: AIService) -> AITrace? { traces[service] }

    static func check(_ cfg: Config) -> Self {
        let api = MihomoClient(socket: cfg.mihomoSocket)
        let network = AINetwork(config: api.runtimeConfig() ?? [:], connections: api.connections())
        var report = Self(selection: cfg.aiService, network: network, expected: cfg.expectedExitIPs)
        for service in report.probeServices {
            report.traces[service] = AITrace.check(service, port: cfg.proxyPort)
        }
        return report
    }

    func mismatch(_ service: AIService) -> Bool {
        guard !expected.isEmpty, let trace = self[service] else { return false }
        return !expected.contains(trace.ip)
    }

    var badge: String {
        if network.directMode { return "直连!" }
        let codes = services.filter { $0.traceHost != nil }.map { self[$0]?.code ?? "?" }
        let warning = services.contains { network.direct($0) || mismatch($0) }
        let badge = Set(codes).count == 1 ? codes[0] : codes.joined(separator: "/")
        return badge + (warning ? "!" : "")
    }

    func title(for status: String) -> String { "\(badge) \(status)" }

    var summary: String {
        services.map { service in
            let status: String
            if network.direct(service) { status = "直连" }
            else if service.traceHost != nil { status = self[service]?.name ?? "未测到" }
            else if !network.canReadConnections { status = "无法读取" }
            else { status = network.nodes[service] == nil ? "暂无连接" : "有连接" }
            return service.rawValue + " " + status + (mismatch(service) ? " ⚠︎" : "")
        }.joined(separator: "  ·  ")
    }
}

// 按服务独立去重，失败不能沿用旧国家码，也不能抹去上次成功的比较基准。
struct AIAlerts {
    private var last: [AIService: AITrace] = [:]
    private var failures: [AIService: Int] = [:]
    private var risks: [AIService: String] = [:]
    private var lastIPNotice: [AIService: Date] = [:]

    mutating func update(_ report: AIReport, now: Date = Date()) -> String? {
        var changes: [String] = []
        for service in report.services {
            var risk: String?
            let name = service.rawValue
            if report.network.direct(service) {
                failures[service] = 0
                risk = "检测到直连，请检查代理规则"
            } else if let trace = report[service] {
                failures[service] = 0
                if report.mismatch(service) { risk = "与链路期望 IP 不同" }
                if let old = last[service] {
                    if old.code != trace.code {
                        changes.append("\(name) \(old.name) → \(trace.name)")
                    } else if old.ip != trace.ip, now.timeIntervalSince(lastIPNotice[service] ?? .distantPast) >= 300 {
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
