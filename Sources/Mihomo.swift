// Mihomo.swift — Clash Verge 内核（mihomo）外部控制 API 客户端
//
// Clash Verge Rev 默认关闭 TCP 外部控制（external-controller: ''），
// 仅通过 unix socket 暴露 REST API，因此这里用 curl --unix-socket 直连。
import Foundation

enum DelayOutcome {
    case ok(ms: Int)
    case timeout
    case error(String)
}

final class MihomoClient {
    let socket: String

    /// 最近一次读取失败的**具体原因**（子进程起不来 / 超时 / 非 200 / 响应解析不了）。
    /// 每次请求前清空，失败时写入，供诊断显示"到底卡在哪一步"。
    private(set) var lastFailure: String?

    init(socket: String) {
        self.socket = socket
    }

    /// 经 unix socket 发起一次 HTTP 请求，返回 (HTTP 状态码, 响应体)。
    private func request(_ path: String, timeout: TimeInterval) -> (code: Int, body: String)? {
        let args = [
            "-q", "-sS",
            "-m", String(format: "%.1f", timeout),
            "--noproxy", "*", "--unix-socket", socket,
            "-w", "\n%{http_code}",
            "http://localhost" + path,
        ]
        let r = Exec.run(Bin.curl, args, timeout: timeout + 1.5)
        guard r.ok else {
            if r.spawnFailed {
                lastFailure = "无法启动 curl 子进程（本程序自身异常）"
            } else if r.timedOut {
                lastFailure = "curl 超过 \(String(format: "%.1f", timeout + 1.5))s 未返回"
            } else {
                lastFailure = "curl 退出码 \(r.status)" + Self.detail(r.output)
            }
            return nil
        }

        guard let cut = r.output.lastIndex(of: "\n") else {
            lastFailure = "响应里没有 HTTP 状态码（共 \(r.output.utf8.count) 字节）"
            return nil
        }
        let body = String(r.output[r.output.startIndex..<cut])
        let codeText = String(r.output[r.output.index(after: cut)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let code = Int(codeText) else {
            lastFailure = "HTTP 状态码无法解析：" + String(codeText.prefix(20))
            return nil
        }
        return (code, body)
    }

    /// 把 curl 的报错压缩成一行短摘要（它自带换行，直接截断会把日志切成两行）。
    private static func detail(_ output: String) -> String {
        let flat = output
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        return flat.isEmpty ? "" : "：" + String(flat.suffix(120))
    }

    private func json(_ path: String, timeout: TimeInterval = 4) -> Any? {
        guard let resp = request(path, timeout: timeout) else { return nil }
        guard resp.code == 200 else {
            lastFailure = "HTTP \(resp.code)" + Self.detail(resp.body)
            return nil
        }
        guard let data = resp.body.data(using: .utf8) else {
            lastFailure = "响应不是合法 UTF-8（共 \(resp.body.utf8.count) 字节）"
            return nil
        }
        guard let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            lastFailure = "响应不是合法 JSON（共 \(resp.body.utf8.count) 字节，"
                + "开头：\(resp.body.prefix(40)))"
            return nil
        }
        return any
    }

    /// 内核是否在线（同时返回版本号）。
    func version() -> String? {
        guard let any = json("/version", timeout: 3) as? [String: Any] else { return nil }
        return any["version"] as? String
    }

    /// 全部代理与代理组。注意 API 返回外层包装 {"proxies": {...}}，此处解包。
    ///
    /// 失败时**立刻重试一次**：内核刚热重载、或正在处理订阅更新时会短暂忙，
    /// 单次抖动不该被当成"读不到内核"。重试仍失败才把原因留在 `lastFailure`。
    func proxies() -> [String: Any]? {
        if let ok = proxiesOnce() { return ok }
        let first = lastFailure
        if let ok = proxiesOnce() { return ok }
        if let first, lastFailure == first {
            // 两次原因相同，保持简洁
        } else if let first {
            lastFailure = "重试后仍失败：\(lastFailure ?? "")（首次：\(first)）"
        }
        return nil
    }

    private func proxiesOnce() -> [String: Any]? {
        lastFailure = nil
        guard let any = json("/proxies", timeout: 6) as? [String: Any] else { return nil }
        guard let list = any["proxies"] as? [String: Any] else {
            lastFailure = "响应里没有 proxies 字段（顶层键："
                + any.keys.sorted().prefix(6).joined(separator: ",") + "）"
            return nil
        }
        return list
    }

    func runtimeConfig() -> [String: Any]? {
        json("/configs", timeout: 2) as? [String: Any]
    }

    /// 活动连接列表。
    func connections() -> [[String: Any]]? {
        guard let dict = json("/connections", timeout: 4) as? [String: Any],
              let list = dict["connections"] as? [[String: Any]]
        else { return nil }
        return list
    }

    /// 对单个节点做延迟测试。mihomo 会经由该节点自身的 dialer-proxy 链路拨号，
    /// 因此对链式末端节点测试即可反映整条链路（前置节点 + 家庭带宽 socket）是否可用。
    func delay(node: String, url: String, timeoutMs: Int) -> DelayOutcome {
        let path = "/proxies/" + Text.pctEncode(node) + "/delay?timeout=\(timeoutMs)&url="
            + Text.pctEncode(url)
        let budget = Double(timeoutMs) / 1000.0 + 2.0
        guard let resp = request(path, timeout: budget) else { return .timeout }
        guard let data = resp.body.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .timeout }

        if resp.code == 200, let delay = dict["delay"] as? Int, delay > 0 {
            return .ok(ms: delay)
        }
        if let msg = dict["message"] as? String {
            if resp.code == 504 || msg.lowercased().contains("timeout") {
                return .timeout
            }
            return .error(msg)
        }
        return .error("HTTP \(resp.code)")
    }

    /// 切换 Selector 组当前选中的节点。mihomo 成功时返回 204。
    func select(group: String, node: String) -> Bool {
        let body = "{\"name\":\"" + MihomoClient.escapeJSON(node) + "\"}"
        let args = [
            "-q", "-sS",
            "-m", "5",
            "--noproxy", "*", "--unix-socket", socket,
            "-X", "PUT",
            "-H", "Content-Type: application/json",
            "-d", body,
            "-o", "/dev/null",
            "-w", "%{http_code}",
            "http://localhost/proxies/" + Text.pctEncode(group),
        ]
        let r = Exec.run(Bin.curl, args, timeout: 6.5)
        guard r.ok else { return false }
        let code = Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return code == 204 || code == 200
    }

    /// 让内核热重载指定配置文件。`path` **必须是配置家目录的子路径**，
    /// 否则内核返回 400（`path is not subpath of home directory or SAFE_PATHS`）。
    /// 成功返回 204，且配置有误时内核会拒绝并保留原配置。
    func reload(configPath: String) -> Bool {
        let body = "{\"path\":\"" + MihomoClient.escapeJSON(configPath) + "\"}"
        let args = [
            "-q", "-sS",
            "-m", "10",
            "--noproxy", "*", "--unix-socket", socket,
            "-X", "PUT",
            "-H", "Content-Type: application/json",
            "-d", body,
            "-o", "/dev/null",
            "-w", "%{http_code}",
            "http://localhost/configs?force=true",
        ]
        let r = Exec.run(Bin.curl, args, timeout: 12)
        guard r.ok else { return false }
        let code = Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return code == 204 || code == 200
    }

    /// 直接把完整的 YAML 配置文本作为 payload 热重载进内核。
    /// 绕开 Clash Verge 2.5.5+ 系统服务托管下 SAFE_PATHS 拒绝用户目录路径的限制。
    func reload(configContent: String) -> Bool {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hopbar-\(UUID().uuidString).json")
        guard let data = try? JSONSerialization.data(withJSONObject: ["payload": configContent]),
              FileManager.default.createFile(atPath: tmpURL.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else { return false }
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let args = [
            "-q", "-sS",
            "-m", "10",
            "--noproxy", "*", "--unix-socket", socket,
            "-X", "PUT",
            "-H", "Content-Type: application/json",
            "--data-binary", "@" + tmpURL.path,
            "-o", "/dev/null",
            "-w", "%{http_code}",
            "http://localhost/configs?force=true",
        ]
        let r = Exec.run(Bin.curl, args, timeout: 12)
        guard r.ok else { return false }
        let code = Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return code == 204 || code == 200
    }

    /// 节点名可能含引号或反斜杠，拼 JSON 前做最小转义。
    private static func escapeJSON(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
