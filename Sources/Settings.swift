// Settings.swift — 人类可读的设置文件（中文 INI 风格）
//
// 设计目标：用户用任何文本编辑器打开就能看懂、敢改。
// - 分节 `[检测路径]`，每项上方都有中文说明；
// - 「键 = 值」，开关写 是/否，多个值用逗号分隔，路径可写 `~`，写「自动」交给程序找；
// - 程序自己更新某项时（如自动探测到被监控节点）**原位改那一行**，
//   用户写的注释、顺序、空行全部保留；缺项自动补到对应分节末尾。
// - 写错的值不会让程序挂掉：该项回落默认值，并在菜单与通知里指出第几行有问题。
import Foundation

enum Settings {

    /// 一个设置项：所在分节、中文键名、说明、以及与 Config 之间的读写。
    struct Field {
        let section: String
        let key: String
        let help: [String]
        let get: (Config) -> String
        /// 返回 nil 表示成功；否则返回给用户看的错误说明。
        let set: (inout Config, String) -> String?
    }

    // MARK: - 值的书写约定

    static let autoWord = "自动"

    static func isAuto(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        return t.isEmpty || t == autoWord || t == "auto"
    }

    static func boolText(_ b: Bool) -> String { b ? "是" : "否" }

    static func parseBool(_ s: String) -> Bool? {
        switch s.trimmingCharacters(in: .whitespaces).lowercased() {
        case "是", "开", "开启", "打开", "true", "yes", "on", "1": return true
        case "否", "关", "关闭", "false", "no", "off", "0": return false
        default: return nil
        }
    }

    /// 逗号分隔（中英文逗号均可），去掉空项。
    static func parseList(_ s: String) -> [String] {
        s.replacingOccurrences(of: "，", with: ",")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func listText(_ list: [String]) -> String { list.joined(separator: ", ") }

    static func numText(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(d)
    }

    /// 去掉成对的引号：用户可能习惯性地给值加引号。
    static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2,
           (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))
            || (t.hasPrefix("「") && t.hasSuffix("」")) {
            return String(t.dropFirst().dropLast())
        }
        return t
    }

    static func expandPath(_ s: String) -> String {
        (s as NSString).expandingTildeInPath
    }

    // MARK: - 字段构造助手

    private static func text(_ section: String, _ key: String, _ help: [String],
                             _ kp: WritableKeyPath<Config, String>,
                             autoWhenEmpty: Bool = false) -> Field {
        Field(section: section, key: key, help: help,
              get: { cfg in
                  let v = cfg[keyPath: kp]
                  return (autoWhenEmpty && v.isEmpty) ? autoWord : v
              },
              set: { cfg, raw in
                  let v = unquote(raw)
                  cfg[keyPath: kp] = (autoWhenEmpty && isAuto(v)) ? "" : v
                  return nil
              })
    }

    private static func list(_ section: String, _ key: String, _ help: [String],
                             _ kp: WritableKeyPath<Config, [String]>) -> Field {
        Field(section: section, key: key, help: help,
              get: { listText($0[keyPath: kp]) },
              set: { cfg, raw in cfg[keyPath: kp] = parseList(raw).map(unquote); return nil })
    }

    private static func flag(_ section: String, _ key: String, _ help: [String],
                             _ kp: WritableKeyPath<Config, Bool>) -> Field {
        Field(section: section, key: key, help: help,
              get: { boolText($0[keyPath: kp]) },
              set: { cfg, raw in
                  guard let b = parseBool(unquote(raw)) else { return "应填「是」或「否」" }
                  cfg[keyPath: kp] = b
                  return nil
              })
    }

    private static func int(_ section: String, _ key: String, _ help: [String],
                            _ kp: WritableKeyPath<Config, Int>, min: Int, max: Int) -> Field {
        Field(section: section, key: key, help: help,
              get: { String($0[keyPath: kp]) },
              set: { cfg, raw in
                  guard let n = Int(unquote(raw)), n >= min, n <= max else {
                      return "应填 \(min)～\(max) 之间的整数"
                  }
                  cfg[keyPath: kp] = n
                  return nil
              })
    }

    private static func num(_ section: String, _ key: String, _ help: [String],
                            _ kp: WritableKeyPath<Config, Double>, min: Double, max: Double) -> Field {
        Field(section: section, key: key, help: help,
              get: { numText($0[keyPath: kp]) },
              set: { cfg, raw in
                  guard let n = Double(unquote(raw)), n >= min, n <= max else {
                      return "应填 \(numText(min))～\(numText(max)) 之间的数字"
                  }
                  cfg[keyPath: kp] = n
                  return nil
              })
    }

    // MARK: - 全部设置项（顺序即文件中的顺序）

    static let sections: [(name: String, help: [String])] = [
        ("检测路径", ["程序去哪里找 Clash Verge。写「自动」= 按已知位置自动寻找（推荐）。",
                  "Clash Verge 升级后路径变了也不用管，自动模式会重新定位。"]),
        ("监控对象", ["要盯的是哪条链路。多个候选请手动选择，期望出口 IP 需自行填写。"]),
        ("探测", ["多久测一次、测哪里、怎样才算不通。"]),
        ("提醒", ["什么时候打扰你、什么时候别打扰你。"]),
        ("自动干预", ["⚠︎ 以下动作会改动 Clash Verge 的选中项或配置文件，默认全部关闭。",
                  "本程序的定位是「只监控、只提醒」，确有需要再打开。"]),
    ]

    static let fields: [Field] = [
        // ── 检测路径 ──
        text("检测路径", "内核socket",
             ["mihomo 内核的外部控制 socket 文件。",
              "常见位置：/var/run/clash-verge-service/users/<你的uid>/verge-mihomo.sock（Verge 2.5.5+）",
              "　　　　　/tmp/verge/verge-mihomo.sock（Verge 2.5.2 及以前）",
              "填了具体路径会优先用它；它连不上时仍会尝试下面的候选与已知位置。"],
             \.socketSetting, autoWhenEmpty: true),
        list("检测路径", "备用socket",
             ["额外的 socket 候选路径，多个用逗号分隔；没有就留空。"],
             \.socketExtraCandidates),
        text("检测路径", "Verge配置目录",
             ["Clash Verge 的用户配置目录（里面有 clash-verge.yaml 与 profiles/）。",
              "仅「链路自愈」会用到。自动 = 在 ~/Library/Application Support 下查找。"],
             \.vergeDirSetting, autoWhenEmpty: true),
        text("检测路径", "内核程序",
             ["verge-mihomo 可执行文件，链路自愈改配置前用它做语法预校验。",
              "自动 = 查找 /Applications/Clash Verge.app 等常见位置；找不到就跳过预校验。"],
             \.mihomoBinSetting, autoWhenEmpty: true),
        int("检测路径", "本地代理端口",
            ["Clash Verge 的混合代理端口，用来做真实的出口 IP 校验。"],
            \.proxyPort, min: 0, max: 65535),

        // ── 监控对象 ──
        text("监控对象", "被监控节点",
             ["链式代理的末端节点（配置了 dialer-proxy 的那个，例如 exit-a，多个候选时请手动选择）。"], \.chainNode),
        text("监控对象", "前置节点",
             ["末端节点的 dialer-proxy。链路换前置时程序会自动更新这一项。"], \.frontNode),
        text("监控对象", "代理组",
             ["承载被监控节点的代理组（Selector），用来判断你当前是否在用这条链路。"], \.proxyGroup),
        list("监控对象", "期望出口IP",
             ["多个 IP 用逗号分隔。留空只展示实测 IP，不判定为已验证。"],
             \.expectedExitIPs),
        Field(section: "监控对象", key: "家宽socket地址",
              help: ["末端 socket 的对端，格式 IP:端口。留空 = 从连接表自动识别。"],
              get: { cfg in
                  cfg.homeSocketHost.isEmpty ? ""
                      : cfg.homeSocketPort > 0 ? "\(cfg.homeSocketHost):\(cfg.homeSocketPort)"
                      : cfg.homeSocketHost
              },
              set: { cfg, raw in
                  let v = unquote(raw)
                  if v.isEmpty || isAuto(v) {
                      cfg.homeSocketHost = ""; cfg.homeSocketPort = 0; return nil
                  }
                  if let colon = v.lastIndex(of: ":") {
                      guard let port = Int(v[v.index(after: colon)...]), (1...65535).contains(port) else {
                          return "端口应为 1～65535，格式 IP:端口"
                      }
                      cfg.homeSocketHost = String(v[..<colon]); cfg.homeSocketPort = port
                  } else {
                      cfg.homeSocketHost = v; cfg.homeSocketPort = 0
                  }
                  return nil
              }),

        // ── 探测 ──
        num("探测", "探测间隔秒", ["多少秒测一次链路延迟。"], \.probeIntervalSec, min: 1, max: 600),
        int("探测", "延迟超时毫秒", ["单次延迟测试的超时。"], \.probeTimeoutMs, min: 500, max: 30000),
        text("探测", "延迟测试地址", ["延迟测试访问的网址（经被监控节点拨号）。"], \.delayTestURL),
        num("探测", "出口校验间隔秒", ["多少秒做一次真实出口 IP 校验（会真的访问外网）。"],
            \.exitCheckIntervalSec, min: 5, max: 3600),
        num("探测", "出口校验超时秒", ["单个出口校验地址的超时。"], \.exitCheckTimeoutSec, min: 1, max: 60),
        list("探测", "出口校验地址", ["返回本机出口 IP 的网址，按顺序回退，逗号分隔。"], \.exitCheckURLs),
        flag("探测", "检查AI出口", ["每 2 秒读取本机代理的连接和网络设置，每分钟检测出口。关闭后停止检查并隐藏国家码。"], \.checkAIExits),
        Field(section: "探测", key: "AI监控组合",
              help: ["Claude 和 Codex 通过本机代理检测出口。Gemini 和 Antigravity 仅观察活动连接和直连风险。",
                     AIService.allCases.map(\.selectionTitle).joined(separator: "、")],
              get: { $0.aiService.selectionTitle },
              set: { cfg, raw in
                  guard let service = AIService.allCases.first(where: { $0.selectionTitle == unquote(raw) })
                  else { return "请选择支持的 AI 监控组合" }
                  cfg.aiService = service
                  return nil
              }),
        int("探测", "连续失败判定次数",
            ["连续失败几次才判为「超时」，用来过滤偶发抖动。"], \.failThreshold, min: 1, max: 20),
        int("探测", "延迟偏高毫秒",
            ["链路通但延迟超过这个值时，菜单栏圆点显示黄色。0 = 不提示。"],
            \.slowLatencyMs, min: 0, max: 60000),

        // ── 提醒 ──
        flag("提醒", "系统通知", ["链路异常时弹系统通知。"], \.notifyOnFailure),
        flag("提醒", "提示音", ["链路异常时播放提示音。"], \.soundOnFailure),
        flag("提醒", "菜单栏显示延迟", ["菜单栏上显示毫秒数；否则只显示「通」。"], \.showLatencyInTitle),
        num("提醒", "稳定提醒秒数",
            ["代理组没在用被监控节点时，它连续稳定多少秒就提醒你「可以切过去了」。0 = 关闭。",
             "只提醒，不会替你切换。"], \.reclaimStableSec, min: 0, max: 86400),
        num("提醒", "超时恢复观察秒",
            ["被监控节点真超时之后，恢复拨通还要连续稳定多少秒，才重新评估链路，",
             "并提醒一次「节点已稳定，可以链式代理了」。期间菜单栏显示「观察中」。",
             "期间偶发单次失败不清零，只有再次判为「超时」才重新计时。0 = 关闭。"],
            \.chainReadyHoldSec, min: 0, max: 86400),
        num("提醒", "稳定提醒冷却分钟",
            ["两次「可以切过去了」提醒之间至少间隔多少分钟，防止链路反复抖动时一直弹。"],
            \.reclaimCooldownMin, min: 0, max: 1440),
        num("提醒", "唤醒静默秒",
            ["Mac 从睡眠唤醒后多少秒内不发提醒（刚唤醒时网络还没就绪，必然误报）。"],
            \.wakeGraceSec, min: 0, max: 600),
        Field(section: "提醒", key: "免打扰时段",
              help: ["这段时间内不弹通知、不响提示音（状态照常显示）。格式 23:00-08:00，留空 = 不启用。"],
              get: { $0.quietHours },
              set: { cfg, raw in
                  let v = unquote(raw)
                  if v.isEmpty { cfg.quietHours = ""; return nil }
                  guard QuietHours.parse(v) != nil else { return "格式应为 HH:MM-HH:MM，例如 23:00-08:00" }
                  cfg.quietHours = v
                  return nil
              }),

        // ── 自动干预 ──
        flag("自动干预", "自动降级",
             ["链路持续超时后，把代理组切到备用节点；链路恢复后再切回。"], \.failoverEnabled),
        text("自动干预", "降级备用节点", ["降级时切到哪个节点。留空 = 用前置节点。"], \.failoverNode),
        num("自动干预", "降级触发秒", ["链路连续不可用多少秒后降级。"], \.failoverTriggerSec, min: 5, max: 3600),
        num("自动干预", "恢复切回秒", ["链路恢复后连续可用多少秒才切回。"], \.failoverRecoverSec, min: 5, max: 3600),
        flag("自动干预", "允许链路自愈",
             ["末端节点丢了 dialer-proxy（链式代理悄悄变成直连）时，按下方条件补回前置。",
              "会改写 Clash Verge 配置并热重载，修改扩展文件前备份，失败时尝试回滚。"], \.chainAutoRepair),
        text("自动干预", "前置关键字", ["留空只使用已记录的前置。填写后，从名称包含该关键字的节点中选择。"], \.chainFrontKeyword),
        int("自动干预", "前置延迟上限毫秒", ["前置节点实测延迟超过此值就不选。"],
            \.chainFrontMaxMs, min: 50, max: 10000),
    ]

    /// 每一项的填写示例：设置窗口里作为输入框的灰色提示，设置文件里写成「# 示例：」。
    static let examples: [String: String] = [
        "内核socket": "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock",
        "备用socket": "/tmp/verge/verge-mihomo.sock, ~/mihomo/mihomo.sock",
        "Verge配置目录": "~/Library/Application Support/io.github.clash-verge-rev.clash-verge-rev",
        "内核程序": "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo",
        "本地代理端口": "7897",
        "被监控节点": "exit-a",
        "前置节点": "front-a",
        "代理组": "MAIN",
        "期望出口IP": "192.0.2.10, 192.0.2.13",
        "家宽socket地址": "192.0.2.10:1080",
        "探测间隔秒": "45",
        "延迟超时毫秒": "6500",
        "延迟测试地址": "http://www.gstatic.com/generate_204",
        "出口校验间隔秒": "300",
        "出口校验超时秒": "8",
        "出口校验地址": "https://ipinfo.io/ip, https://api.ipify.org",
        "检查AI出口": "是",
        "AI监控组合": "Claude + Codex",
        "连续失败判定次数": "3",
        "延迟偏高毫秒": "800",
        "系统通知": "是",
        "提示音": "否",
        "菜单栏显示延迟": "是",
        "稳定提醒秒数": "120",
        "超时恢复观察秒": "60",
        "稳定提醒冷却分钟": "30",
        "唤醒静默秒": "45",
        "免打扰时段": "23:00-08:00",
        "自动降级": "否",
        "降级备用节点": "backup-a",
        "降级触发秒": "45",
        "恢复切回秒": "30",
        "允许链路自愈": "否",
        "前置关键字": "front-",
        "前置延迟上限毫秒": "300",
    ]

    /// 界面上的单位后缀（从键名末尾拆出来，放到输入框右边）。
    private static let units = ["毫秒", "分钟", "秒数", "秒", "次数"]

    /// 界面显示名：拆掉单位后缀，中英文之间加空格（「内核socket」→「内核 socket」）。
    static func displayName(_ key: String) -> (name: String, unit: String?) {
        var name = key == "家宽socket地址" ? "末端socket地址" : key
        var unit: String?
        for u in units where name.hasSuffix(u) && name.count > u.count + 1 {
            name = String(name.dropLast(u.count))
            unit = u == "次数" ? "次" : u == "秒数" ? "秒" : u
            break
        }
        var out = ""
        var prev: Character?
        for ch in name {
            if let p = prev, p.isASCII != ch.isASCII, p != " ", ch != " " { out.append(" ") }
            out.append(ch)
            prev = ch
        }
        return (out, unit)
    }

    private static let fieldByKey: [String: Field] = {
        var map: [String: Field] = [:]
        for f in fields { map[normalizeKey(f.key)] = f }
        return map
    }()

    /// 键名比较时忽略空格与大小写（用户可能写成「内核 socket」）。
    static func normalizeKey(_ k: String) -> String {
        k.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "　", with: "")
            .lowercased()
    }

    // MARK: - 行解析

    private enum Line {
        case blank
        case comment
        case section(String)
        case pair(key: String, value: String)
        case junk
    }

    private static func classify(_ raw: String) -> Line {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return .blank }
        if t.hasPrefix("#") || t.hasPrefix(";") || t.hasPrefix("//") { return .comment }
        if t.hasPrefix("["), t.hasSuffix("]") {
            return .section(String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces))
        }
        // 只认第一个等号：值里可以再出现等号（例如 URL 的查询串）。
        let normalized = t.replacingOccurrences(of: "＝", with: "=")
        guard let eq = normalized.firstIndex(of: "=") else { return .junk }
        let key = String(normalized[..<eq]).trimmingCharacters(in: .whitespaces)
        let value = String(normalized[normalized.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? .junk : .pair(key: key, value: value)
    }

    // MARK: - 解析

    /// 把设置文本解析成 Config。缺项走默认值；写错的项回落默认值并记一条警告。
    static func parse(_ text: String) -> (config: Config, warnings: [String]) {
        var cfg = Config()
        var warnings: [String] = []
        for (idx, raw) in text.components(separatedBy: .newlines).enumerated() {
            switch classify(raw) {
            case .pair(let key, let value):
                // 旧版会把默认开启的值写入文件。新开关必须由用户明确开启。
                if normalizeKey(key) == "链路自愈" { continue }
                guard let field = fieldByKey[normalizeKey(key)] else {
                    warnings.append("第 \(idx + 1) 行：不认识的设置项「\(key)」，已忽略")
                    continue
                }
                if let why = field.set(&cfg, value) {
                    warnings.append("第 \(idx + 1) 行「\(field.key) = \(value)」：\(why)，已改用默认值 \(field.get(Config()))")
                }
            case .junk:
                warnings.append("第 \(idx + 1) 行看不懂（应为「名称 = 值」）：\(raw.trimmingCharacters(in: .whitespaces))")
            default:
                break
            }
        }
        cfg.mihomoSocket = cfg.socketSetting.isEmpty ? cfg.mihomoSocket : expandPath(cfg.socketSetting)
        return (cfg, warnings)
    }

    // MARK: - 生成

    static let header = [
        "# ════════════════════════════════════════════════",
        "#  HopBar · 设置",
        "# ════════════════════════════════════════════════",
        "#  · 改完保存即可，几秒内自动生效，不用重启程序。",
        "#  · 以 # 开头的行是说明，程序不会读它。",
        "#  · 开关写「是」或「否」；多个值用逗号隔开；路径可以用 ~ 表示个人目录。",
        "#  · 写错了也没关系：那一项会用默认值，菜单里会提示是第几行。",
    ]

    private static func block(for field: Field, config: Config) -> [String] {
        field.help.map { "# " + $0 }
            + (examples[field.key].map { ["# 示例：\($0)"] } ?? [])
            + ["\(field.key) = \(field.get(config))"]
    }

    /// 生成一份完整的设置文件（首次创建时用）。
    static func render(_ config: Config) -> String {
        var out = header
        for section in sections {
            out.append("")
            out.append("")
            out.append("[\(section.name)]")
            out += section.help.map { "# " + $0 }
            for field in fields where field.section == section.name {
                out.append("")
                out += block(for: field, config: config)
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// 在用户现有文本上**原位**写入新配置：只改值发生变化的那几行，
    /// 注释、顺序、空行、用户偏好的写法（如 true 代替 是）全部保留；缺项补到对应分节末尾。
    static func merge(_ text: String, with config: Config) -> String {
        var lines = text.components(separatedBy: "\n")
        var seen = Set<String>()
        for i in lines.indices {
            guard case .pair(let key, let value) = classify(lines[i]) else { continue }
            if normalizeKey(key) == "链路自愈" {
                lines[i] = "# 旧版开关已停用：" + lines[i]
                continue
            }
            guard let field = fieldByKey[normalizeKey(key)] else { continue }
            seen.insert(field.key)
            let want = field.get(config)
            // 旧值与新值语义相同（例如 true 与 是、空与自动）就不动它。
            var probe = config
            if field.set(&probe, value) == nil, field.get(probe) == want { continue }
            lines[i] = "\(field.key) = \(want)"
        }

        // 补缺项：按分节归位，分节不存在就整节追加到文件末尾。
        for section in sections {
            let missing = fields.filter { $0.section == section.name && !seen.contains($0.key) }
            guard !missing.isEmpty else { continue }
            var addition: [String] = []
            for field in missing {
                addition.append("")
                addition += block(for: field, config: config)
            }
            if let head = lines.firstIndex(where: {
                if case .section(let name) = classify($0) { return name == section.name }
                return false
            }) {
                var end = lines.count
                for j in (head + 1)..<lines.count {
                    if case .section = classify(lines[j]) { end = j; break }
                }
                while end > head + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                    end -= 1
                }
                lines.insert(contentsOf: addition, at: end)
            } else {
                while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                    lines.removeLast()
                }
                lines += ["", "", "[\(section.name)]"] + section.help.map { "# " + $0 } + addition
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 免打扰时段

enum QuietHours {
    /// 解析 "23:00-08:00"，返回 (起, 止) 的「一天中的分钟数」。
    static func parse(_ s: String) -> (start: Int, end: Int)? {
        let parts = s.replacingOccurrences(of: "～", with: "-")
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: "：", with: ":")
            .split(separator: "-")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let a = minutes(parts[0]), let b = minutes(parts[1]) else { return nil }
        return (a, b)
    }

    private static func minutes(_ s: String) -> Int? {
        let hm = s.split(separator: ":")
        guard hm.count == 2, let h = Int(hm[0]), let m = Int(hm[1]),
              (0...24).contains(h), (0...59).contains(m), h * 60 + m <= 1440 else { return nil }
        return h * 60 + m
    }

    /// 是否处于免打扰时段（支持跨午夜，如 23:00-08:00）。
    static func contains(_ spec: String, at date: Date = Date()) -> Bool {
        guard let (start, end) = parse(spec), start != end else { return false }
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let now = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return start < end ? (now >= start && now < end) : (now >= start || now < end)
    }
}
