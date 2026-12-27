// Util.swift — 进程执行、编码、格式化等基础工具
import Foundation

// MARK: - 子进程执行（自带超时，macOS 无 timeout 命令）

struct ExecResult {
    let status: Int32
    let output: String
    let timedOut: Bool
    let spawnFailed: Bool

    var ok: Bool { !timedOut && !spawnFailed && status == 0 }

    static let failed = ExecResult(status: -1, output: "", timedOut: false, spawnFailed: true)
}

enum Exec {
    /// 同步执行外部命令，带硬超时（SIGTERM → SIGKILL）；stdout 与 stderr 合并返回。
    ///
    /// **为什么绕开 Foundation 的 `Process` / `NSTask`（2026-09-18 定论）**
    ///
    /// 这是"程序跑几小时后所有子进程调用一律超时、只有重启程序才能恢复"的真正根因：
    ///
    /// 1. `Process.waitUntilExit()` 内部跑 CFRunLoop，实测在**超时路径下会永久卡住**
    ///    （子进程早已不存在，它还在等）。而它跑在
    ///    `DispatchQueue.global(qos: .userInitiated)` 上，该队列线程上限为 64。
    ///    每泄漏一个线程就少一个额度，攒满之后新提交的 block 永远轮不到执行，
    ///    于是 `waitUntilExit()` 再也不会返回 → 所有子进程调用一律超时。
    ///    现场采样实证：**66 个线程全部阻塞在 `-[NSConcreteTask waitUntilExit]`**。
    /// 2. `Process` 会自行回收子进程，我们再 `waitpid` 只能拿到 ECHILD，取不到退出码。
    /// 3. 输出必须边跑边读：`GET /connections` 的响应约 80KB，超过管道 64KB 缓冲，
    ///    读端一旦没被及时调度，子进程就会卡在写管道上永不退出。
    ///
    /// 因此改用 `posix_spawn`：自己 reap、自己判超时、在**同一个线程**里边等边抽干输出，
    /// 不占任何额外线程，对调度器拥塞完全免疫。
    @discardableResult
    static func run(_ launchPath: String, _ args: [String], timeout: TimeInterval) -> ExecResult {
        guard FileManager.default.isExecutableFile(atPath: launchPath) else {
            return .failed
        }
        guard let spawned = spawn(launchPath, args) else { return .failed }
        let pid = spawned.pid
        let readFD = spawned.readFD
        defer { close(readFD) }

        // 非阻塞读：由本线程在等待循环里抽干，既不需要额外线程，
        // 也不会因为管道写满把子进程反压住。
        _ = fcntl(readFD, F_SETFL, O_NONBLOCK)
        let cap = 65_536
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        defer { buf.deallocate() }
        var data = Data()
        /// 抽干当前可读的数据；返回 true 表示已到 EOF。
        func drain() -> Bool {
            while true {
                let n = read(readFD, buf, cap)
                if n > 0 {
                    // 防止异常子进程把内存撑爆。超限后仍继续读、只是不再保留——
                    // 否则管道写满会把它反压住、永远不退出。
                    if data.count < 4_194_304 { data.append(buf, count: n) }
                } else if n == 0 {
                    return true
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return false
                } else {
                    return true
                }
            }
        }

        var status: Int32 = 0
        var atEOF = false
        var timedOut = false
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            let reaped = waitpid(pid, &status, WNOHANG)
            if reaped == pid || (reaped == -1 && errno == ECHILD) { break }
            if !atEOF { atEOF = drain() }
            if Date() >= deadline {
                timedOut = true
                kill(pid, SIGTERM)
                var until = Date().addingTimeInterval(1.0)
                while Date() < until, waitpid(pid, &status, WNOHANG) == 0 {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if waitpid(pid, &status, WNOHANG) == 0 {
                    kill(pid, SIGKILL)
                    until = Date().addingTimeInterval(1.0)
                    while Date() < until, waitpid(pid, &status, WNOHANG) == 0 {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        if !atEOF { _ = drain() }

        // waitpid 的状态是打包值，取出真实退出码；被信号终止记 -1。
        let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return ExecResult(
            status: code,
            output: String(data: data, encoding: .utf8) ?? "",
            timedOut: timedOut,
            spawnFailed: false
        )
    }

    /// 用 `posix_spawn` 起子进程：stdout/stderr 接到一个管道，stdin 接 `/dev/null`。
    /// 返回 (pid, 管道读端)；调用方负责 `close(readFD)`。
    private static func spawn(_ launchPath: String, _ args: [String]) -> (pid: pid_t, readFD: Int32)? {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { return nil }
        let readFD = fds[0]
        let writeFD = fds[1]
        let devNull = open("/dev/null", O_RDONLY)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        if devNull >= 0 { posix_spawn_file_actions_adddup2(&actions, devNull, 0) }
        posix_spawn_file_actions_adddup2(&actions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&actions, writeFD, 2)
        // 必须在 dup2 之后再关：子进程不能替父进程持有管道的任何一端，
        // 否则父进程的读端永远等不到 EOF。
        posix_spawn_file_actions_addclose(&actions, readFD)
        posix_spawn_file_actions_addclose(&actions, writeFD)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        // 让子进程自动关掉除 0/1/2 以外的所有 fd（含父进程的其它句柄）。
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv: [UnsafeMutablePointer<CChar>?] = ([launchPath] + args).map { strdup($0) }
        argv.append(nil)

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, launchPath, &actions, &attr, &argv, environ)

        posix_spawn_file_actions_destroy(&actions)
        posix_spawnattr_destroy(&attr)
        for p in argv { free(p) }
        if devNull >= 0 { close(devNull) }
        // 父进程立刻放掉写端，否则读端等不到 EOF。
        close(writeFD)

        guard rc == 0 else {
            close(readFD)
            return nil
        }
        return (pid, readFD)
    }
}

// MARK: - 常用二进制绝对路径（GUI 进程 PATH 极简，必须写绝对路径）

enum Bin {
    static let curl = "/usr/bin/curl"
    static let osascript = "/usr/bin/osascript"
    static let launchctl = "/bin/launchctl"
    static let open = "/usr/bin/open"
}

// MARK: - URL 编码

enum Text {
    /// 全量百分号编码，仅保留 RFC3986 unreserved 字符。
    /// mihomo 的节点名常含中文与括号，必须完整编码。
    static func pctEncode(_ input: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var out = ""
        out.reserveCapacity(input.count)
        for byte in input.utf8 {
            let scalar = UnicodeScalar(byte)
            let ch = Character(scalar)
            if unreserved.contains(ch) {
                out.append(ch)
            } else {
                out += String(format: "%%%02X", byte)
            }
        }
        return out
    }

    /// 从含夹杂内容的文本中用正则提取第一个匹配组。
    static func firstMatch(_ pattern: String, in text: String, group: Int = 1) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = re.firstMatch(in: text, options: [], range: range) else { return nil }
        guard m.numberOfRanges > group, let r = Range(m.range(at: group), in: text) else { return nil }
        return String(text[r])
    }

    static func timeAgo(_ date: Date?) -> String {
        guard let date else { return "—" }
        let s = Int(Date().timeIntervalSince(date))
        if s < 60 { return "\(s) 秒前" }
        if s < 3600 { return "\(s / 60) 分钟前" }
        return "\(s / 3600) 小时前"
    }

    /// 时长的口语写法：「45 秒」「12 分钟」「2 小时 5 分」「3 天」。
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s) 秒" }
        if s < 3600 { return "\(s / 60) 分钟" }
        if s < 86400 { return s % 3600 / 60 == 0 ? "\(s / 3600) 小时" : "\(s / 3600) 小时 \(s % 3600 / 60) 分" }
        return "\(s / 86400) 天"
    }

    static func clock(_ date: Date?) -> String {
        guard let date else { return "—" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

// MARK: - JSON 取值（mihomo 的数值字段可能是字符串，需容错）

enum JSON {
    static func dict(_ any: Any?) -> [String: Any]? { any as? [String: Any] }

    static func string(_ any: Any?) -> String? { any as? String }

    /// mihomo 的 destinationPort 等字段以字符串形式返回，此处统一容错。
    static func int(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let i = any as? Int { return i }
        if let s = any as? String { return Int(s) }
        return nil
    }

    static func strings(_ any: Any?) -> [String] { (any as? [String]) ?? [] }

    static func dicts(_ any: Any?) -> [[String: Any]] { (any as? [[String: Any]]) ?? [] }
}

// MARK: - 日志
//
// 同时写日志文件：本程序是长驻进程，偶发故障（比如"读不到内核 API"）往往要跑上
// 几小时才出现，没有落盘日志就完全无法事后定位。调用点都是事件驱动（不按 tick 写），
// 量很小，因此文件日志始终开着。

enum Log {
    static var enabled = false
    static var writeEvents = false

    static var fileURL: URL {
        Config.fileURL.deletingLastPathComponent().appendingPathComponent("hopbar.log")
    }

    private static let maxBytes = 262_144      // 256 KB 上限
    private static let keepBytes = 131_072     // 超出时保留最后 128 KB

    static func info(_ message: String) {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss.SSS"
        let line = "[\(f.string(from: Date()))] \(message)\n"
        if enabled {
            FileHandle.standardError.write(line.data(using: .utf8)!)
        }
        if writeEvents { append(line) }
    }

    private static func append(_ line: String) {
        let url = fileURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // 直接按字节操作：原来的写法是「读成 String → 追加 → 整个写回」，
        // 而 256KB/128KB 两个阈值按**字节**比、截断却用 String.suffix 按**字符**取，
        // 含中文的日志行两者并不相等，体积会慢慢失控。Data 的 suffix 就是按字节的。
        var data = (try? Data(contentsOf: url)) ?? Data()
        data.append(line.data(using: .utf8) ?? Data())
        if data.count > maxBytes {
            data = data.suffix(keepBytes)
            // 可能在多字节序列或一行日志的中间被切开，跳到下一个换行再开始，
            // 否则日志开头会一直挂着一串乱码。
            if let nl = data.firstIndex(of: 0x0A) {
                data = data[data.index(after: nl)...]
            }
        }
        try? data.write(to: url, options: .atomic)
    }
}
