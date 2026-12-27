// CLI.swift — 无 GUI 验证入口（--selftest / --watch / --detect / --diag）
import AppKit

enum CLI {
    private static func line(_ s: String = "") { print(s) }

    private static func heading(_ s: String) {
        line("")
        line("── \(s) " + String(repeating: "─", count: max(0, 60 - s.count)))
    }

    // MARK: --selftest

    /// Two views of the same read-only snapshot. No independent topology or connection counting.
    static func selftest(showEnvironment: Bool) -> Bool {
        let (config, notes) = Config.loadOrDetect()
        if showEnvironment {
            heading("环境")
            for l in Diagnostics.environment(config) { line(l) }
        }
        for n in notes { line("  · \(n)") }
        guard !config.chainNode.isEmpty else {
            line("未配置监控对象，请在设置中选择被监控节点")
            return false
        }
        let engine = ProbeEngine(config: config)
        var captured: Snapshot?
        engine.onUpdate = { snap in
            captured = snap
            CFRunLoopStop(CFRunLoopGetMain())
        }
        engine.probeNow()
        let deadline = Date().addingTimeInterval(25)
        while captured == nil && Date() < deadline {
            _ = RunLoop.main.run(mode: .default, before: deadline)
        }
        guard let snap = captured else {
            line("未在 25 秒内取得探测结果")
            return false
        }
        line(Diagnostics.text(config: config, snapshot: snap))
        line("结论：\(snap.state.label)")
        return snap.state.isUsable
    }

    // MARK: --watch <秒>

    static func watch(seconds: Double) {
        let (config, notes) = Config.loadOrDetect()
        for n in notes { line("(自动探测) \(n)") }
        let engine = ProbeEngine(config: config)
        var last: LinkState?
        var ticks = 0

        engine.onUpdate = { snap in
            ticks += 1
            if snap.state != last {
                last = snap.state
                let mark = snap.state.isUsable ? "✅" : "⛔"
                var extra = ""
                if let ms = snap.latencyMs {
                    extra += " 整段延迟 \(ms)ms"
                    if let front = snap.frontLatencyMs { extra += "(本机→前置 \(front)ms)" }
                }
                if let ip = snap.exitIP { extra += " 出口 \(ip)" }
                extra += " 节点\(snap.nodeLabel) 出口\(snap.exitLabel) 链路\(snap.observationLabel)"
                if let err = snap.lastError { extra += " 理由: \(err)" }
                line("\(mark) [\(Text.clock(Date()))] \(snap.state.label)\(extra)")
            }
        }
        engine.start()
        line("开始监听 \(Int(seconds)) 秒（仅在状态变化时输出）…")
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        engine.stop()
        line("已采样 \(ticks) 次，结束。")
    }

    // MARK: --failover-test

    /// 离线时间线测试：把自动降级策略当作纯函数驱动一遍，
    /// 验证「持续超时→降级」「恢复→切回」「人工改选→停止干预」三条路径。
    static func failoverTest() -> Bool {
        heading("自动降级策略 · 离线时间线测试（不触网、不改任何状态）")
        let base = Date()
        typealias Step = (t: Double, usable: Bool, sel: String?)

        var results: [[Int]] = []
        func run(_ title: String, _ policy: inout FailoverPolicy, _ steps: [Step], chain: String) {
            line("")
            line("【\(title)】")
            line("  触发阈值 \(Int(policy.triggerSec))s，恢复阈值 \(Int(policy.recoverSec))s，"
                + "备用节点「\(policy.fallbackNode)」")
            var selection = chain
            var actions: [Int] = []
            for step in steps {
                if let forced = step.sel { selection = forced }
                let now = base.addingTimeInterval(step.t)
                let decision = policy.evaluate(now: now, chainNode: chain,
                                               chainUsable: step.usable,
                                               groupSelected: selection)
                var desc = "无动作"
                switch decision {
                case .idle:
                    break
                case .switchTo(let node):
                    desc = "⇒ 降级，切到「\(node)」"
                    actions.append(node == policy.fallbackNode ? Int(step.t) : -1)
                    policy.markSwitched(target: node, original: chain, at: now)
                    selection = node
                case .switchBack(let node):
                    desc = "⇒ 恢复，切回「\(node)」"
                    actions.append(node == chain ? -Int(step.t) : -1)
                    policy.markSwitchedBack()
                    selection = node
                case .halted(let why):
                    actions.append(0)
                    desc = "⇒ 停止干预：\(why)"
                }
                let t = String(format: "%3d", Int(step.t))
                line("  t=\(t)s  链路\(step.usable ? "可用" : "不可用")"
                    + "  组选中=\(selection)  \(desc)")
            }
            results.append(actions)
        }

        var p1 = FailoverPolicy(enabled: true, fallbackNode: "backup-a",
                                triggerSec: 45, recoverSec: 30)
        run("场景一：持续超时满 45s 才降级；恢复满 30s 才切回", &p1, [
            (0, true, nil),
            (10, false, nil),        // 开始超时
            (50, false, nil),        // 已连续 40s，未达 45s 阈值
            (60, false, nil),        // 已连续 50s ⇒ 触发降级
            (90, false, nil),        // 降级期间，不重复动作
            (100, true, nil),        // 链路刚恢复，进入恢复计时
            (120, true, nil),        // 恢复 20s，未达 30s
            (135, true, nil),        // 恢复 35s ⇒ 切回
        ], chain: "exit-a")

        var p2 = FailoverPolicy(enabled: true, fallbackNode: "backup-a",
                                triggerSec: 45, recoverSec: 30)
        run("场景二：降级后用户手动改选 ⇒ 停止自动干预，不再切回", &p2, [
            (0, false, nil),
            (50, false, nil),
            (60, false, nil),        // 降级
            (80, false, "backup-b"),   // 用户手动改选
            (120, true, nil),        // 即便链路恢复，也不再自动切回
            (160, true, nil),
        ], chain: "exit-a")

        var p3 = FailoverPolicy(enabled: true, fallbackNode: "backup-a",
                                triggerSec: 45, recoverSec: 30)
        run("场景三：组未选中被监控节点时不得介入（避免覆盖手动选择）", &p3, [
            (0, false, "backup-b"),
            (100, false, nil),
            (200, false, nil),
        ], chain: "exit-a")

        var p4 = FailoverPolicy(enabled: false, fallbackNode: "backup-a",
                                triggerSec: 45, recoverSec: 30)
        run("场景四：开关关闭时完全不介入", &p4, [
            (0, false, nil),
            (300, false, nil),
        ], chain: "exit-a")
        // Positive times are switches, negative times are returns, 0 means stop on user selection.
        let expected = [[60, -135], [50, 0], [], []]
        let passed = zip(results, expected).filter { $0 == $1 }.count
        line("结果：\(passed)/\(expected.count) 通过")
        return results == expected
    }

    // MARK: --stability-test

    /// 离线验证「超时恢复后的稳定观察」：真超时才开始观察、单次抖动不清零、
    /// 再次真超时重新计时、启动时不观察。返回是否全部通过。
    static func stabilityTest() -> Bool {
        heading("超时恢复观察 · 离线时间线测试（不触网、不改任何状态）")
        let base = Date()
        var passed = 0, total = 0
        // (秒, 本轮成功?, 已达判定阈值?)
        typealias Step = (t: Double, ok: Bool, hard: Bool)
        func run(_ title: String, hold: Double, _ steps: [Step],
                 expectReadyAt: [Double], expectObservingEnd: Bool) {
            var w = StabilityWatch(holdSec: hold)
            var readyAt: [Double] = []
            line("")
            line("【\(title)】观察 \(Int(hold))s")
            for s in steps {
                let ev = w.feed(now: base.addingTimeInterval(s.t), ok: s.ok, hardFailure: s.hard)
                var desc = w.observing ? "观察中" : "—"
                if case .becameReady(let held, _) = ev { readyAt.append(s.t); desc = "⇒ 提醒：已稳定 \(held)s" }
                line("  t=\(String(format: "%4d", Int(s.t)))s  \(s.ok ? "成功" : (s.hard ? "超时" : "抖动"))  \(desc)")
            }
            total += 1
            let ok = readyAt == expectReadyAt && w.observing == expectObservingEnd
            if ok { passed += 1 }
            line("  \(ok ? "✓" : "✗") 提醒时刻 \(readyAt.map { Int($0) })，期望 \(expectReadyAt.map { Int($0) })")
        }
        run("场景一：启动即正常，不观察、不提醒", hold: 180,
            [(0, true, false), (100, true, false), (300, true, false)],
            expectReadyAt: [], expectObservingEnd: false)
        run("场景二：真超时 → 恢复 → 稳定满 180s 提醒一次", hold: 180,
            [(0, true, false), (10, false, false), (14, false, true), (40, true, false),
             (120, true, false), (219, true, false), (220, true, false), (400, true, false)],
            expectReadyAt: [220], expectObservingEnd: false)
        run("场景三：观察期内单次抖动不清零", hold: 180,
            [(0, false, true), (20, true, false), (100, false, false), (104, true, false), (200, true, false)],
            expectReadyAt: [200], expectObservingEnd: false)
        run("场景四：观察期内再次真超时 → 重新计时", hold: 180,
            [(0, false, true), (20, true, false), (150, false, true), (160, true, false),
             (300, true, false), (340, true, false)],
            expectReadyAt: [340], expectObservingEnd: false)
        run("场景五：没稳够就一直观察", hold: 180,
            [(0, false, true), (30, true, false), (150, true, false)],
            expectReadyAt: [], expectObservingEnd: true)
        run("场景六：关闭（0 秒）时完全不介入", hold: 0,
            [(0, false, true), (30, true, false), (500, true, false)],
            expectReadyAt: [], expectObservingEnd: false)
        line("")
        line("结果：\(passed)/\(total) 通过")
        return passed == total
    }

    // MARK: --detect [--save]

    static func detect(save: Bool) -> Bool {
        let (detected, notes, success) = Config.load().detected()
        heading("自动探测结果")
        for n in notes { line("  · \(n)") }
        guard success else { return false }
        heading("建议写入的「监控对象」")
        for f in Settings.fields where f.section == "监控对象" {
            line("  \(f.key) = \(f.get(detected))")
        }
        line("  （内核 socket 实测可用：\(detected.mihomoSocket)）")
        if !save { line("\n加 --save 写入 \(Config.fileURL.path)") }
        if save {
            do {
                try detected.save()
                line("已写入：\(Config.fileURL.path)")
            } catch {
                line("写入失败：\(error.localizedDescription)")
                return false
            }
        }
        return true
    }

    // MARK: --diag

    static func diag() {
        var cfg = Config.load()
        let candidates = cfg.socketCandidates(preferred: cfg.mihomoSocket)
        if let live = cfg.resolveSocket(preferred: cfg.mihomoSocket) { cfg.mihomoSocket = live }
        heading("环境")
        for l in Diagnostics.environment(cfg) { line(l) }
        heading("socket 候选（按优先级）")
        for c in candidates {
            let exists = FileManager.default.fileExists(atPath: c)
            line("  \(c == cfg.mihomoSocket ? "→" : " ") \(c)\(exists ? "" : "（不存在）")")
        }
        heading("配置")
        line("mihomo socket：\(cfg.mihomoSocket)")
        let probe = Exec.run(Bin.curl,
                             ["-q", "-sS", "-m", "3", "--noproxy", "*", "--unix-socket", cfg.mihomoSocket,
                              "-o", "/dev/null", "-w", "%{http_code}", "http://localhost/version"],
                             timeout: 5)
        line("内核 API 探测：\(probe.timedOut ? "超时" : "HTTP \(probe.output.trimmingCharacters(in: .whitespacesAndNewlines))")")
        heading("进程 / 自启")
        let ps = Exec.run("/usr/bin/pgrep", ["-lf", "HopBar"], timeout: 4)
        line("HopBar 进程：\(ps.output.isEmpty ? "未运行" : ps.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        line("开机自启：\(AutoStart.isEnabled() ? "已生效" : "未生效")"
            + "（plist \(FileManager.default.fileExists(atPath: AutoStart.plistURL.path) ? "在" : "不在")，"
            + "\(AutoStart.plistURL.path)）")
        line("如菜单栏图标未显示，可用 --trace 查看本机状态项位置。")
    }

    // MARK: --chain-repair（执行一次链路自愈）

    static func chainRepair(force: Bool) -> Bool {
        let (config, notes) = Config.loadOrDetect()
        for n in notes { line("(自动探测) \(n)") }
        let api = MihomoClient(socket: config.mihomoSocket)
        guard !config.chainNode.isEmpty, let proxies = api.proxies(),
              proxies[config.chainNode] != nil else {
            line("没有确定可修复的节点，未修改配置")
            return false
        }
        let liveFront = (proxies[config.chainNode] as? [String: Any])?["dialer-proxy"] as? String ?? ""
        heading("链路自愈")
        if !liveFront.isEmpty, !force {
            line("当前 dialer-proxy = \(liveFront)，链路并未断开，无需修复。")
            line("（想强制重挑一遍前置节点，加 --force）")
            return true
        }
        var members: [String] = []
        if let group = proxies[config.proxyGroup] as? [String: Any] {
            members = (group["all"] as? [String]) ?? []
        }
        line("前置筛选关键字：\(config.chainFrontKeyword)　延迟上限：\(config.chainFrontMaxMs)ms")
        line("正在挑选并热重载…")
        let outcome = ChainRepair.repair(cfg: config, api: api, groupMembers: members)
        line("")
        line(outcome.ok ? "✅ \(outcome.note)" : "⛔ \(outcome.note)")
        if outcome.ok {
            let now = (api.proxies()?[config.chainNode] as? [String: Any])?["dialer-proxy"] as? String ?? ""
            line("回读核验：dialer-proxy = \(now.isEmpty ? "(空)" : now)")
        }
        return outcome.ok
    }

    // MARK: --repair-test（离线验证 YAML 改写，不触网、不落盘）

    static func repairTest() -> Bool {
        heading("YAML 改写 · 离线测试（不触网、不落盘）")
        var pass = 0
        var fail = 0
        func check(_ name: String, _ ok: Bool, dump: String? = nil) {
            line("\(ok ? "✅" : "⛔") \(name)")
            if !ok, let dump {
                for l in dump.split(separator: "\n", omittingEmptySubsequences: false) {
                    line("      | \(l)")
                }
            }
            if ok { pass += 1 } else { fail += 1 }
        }

        let front = "backup-b"

        // 用例 1：Verge 生成的运行配置（无引号、顶层列表）
        let runtime = """
        # Generated by Clash Verge
        proxies:
        - type: socks5
          name: exit-a
          server: 192.0.2.10
          port: 1080
          udp: true
        - name: other-node
          type: vless
          server: 192.0.2.11
        proxy-groups:
        - name: MAIN
          type: select
          proxies:
          - exit-a
        """
        let r1 = ChainRepair.setDialerProxy(runtime, node: "exit-a", front: front)
        check("运行配置：插入到条目末尾而非文件末尾",
              r1?.contains("  udp: true\n  dialer-proxy: '\(front)'\n- name: other-node") == true,
              dump: r1)
        check("运行配置：没有误改到后面的节点",
              r1?.components(separatedBy: "dialer-proxy").count == 2, dump: r1)

        // 用例 2：用户扩展文件（单引号、缩进列表）
        let ext = """
        prepend:
          - type: 'socks5'
            name: 'exit-a'
            server: '192.0.2.10'
            port: 1080
            udp: true
        append: []
        delete: []
        """
        let r2 = ChainRepair.setDialerProxy(ext, node: "exit-a", front: front)
        check("扩展文件：缩进正确（4 空格）",
              r2?.contains("    udp: true\n    dialer-proxy: '\(front)'\nappend: []") == true,
              dump: r2)

        // 用例 3：已有 dialer-proxy → 原地替换，不重复插入
        let r3 = ChainRepair.setDialerProxy(r1 ?? "", node: "exit-a", front: "front-a")
        check("已有该键：原地替换",
              r3?.contains("dialer-proxy: 'front-a'") == true
              && r3!.components(separatedBy: "dialer-proxy").count == 2, dump: r3)

        // 用例 4：已是目标值 → 原样返回（调用方据此判断"无需改动"）
        let same = ChainRepair.setDialerProxy(r1 ?? "", node: "exit-a", front: front)
        check("已是目标值：原样返回", same == r1)

        // 用例 5：节点不存在 → nil，绝不瞎改
        check("节点不存在：返回 nil", ChainRepair.setDialerProxy(runtime, node: "不存在", front: front) == nil)

        // 用例 6：同名节点在代理组列表里出现，不能误判
        let tricky = """
        proxies:
        - name: exit-a
          type: socks5
          server: 192.0.2.12
        proxy-groups:
        - name: G
          proxies:
          - exit-a
        """
        let r6 = ChainRepair.setDialerProxy(tricky, node: "exit-a", front: front)
        check("组内的 \"- exit-a\" 不会被误当作节点定义，且不越出条目",
              r6?.contains("  server: 192.0.2.12\n  dialer-proxy: '\(front)'\nproxy-groups:") == true,
              dump: r6)

        heading("结果")
        line("通过 \(pass) 项，失败 \(fail) 项")
        return fail == 0
    }

    // MARK: --settings-test（离线验证设置文件的解析 / 生成 / 原位更新，不落盘）

    static func settingsTest() -> Bool {
        heading("设置文件 · 离线测试（不触网、不落盘）")
        var pass = 0
        var fail = 0
        func check(_ name: String, _ ok: Bool, dump: String? = nil) {
            line("\(ok ? "✅" : "⛔") \(name)")
            if !ok, let dump {
                for l in dump.split(separator: "\n", omittingEmptySubsequences: false).prefix(40) {
                    line("      | \(l)")
                }
            }
            if ok { pass += 1 } else { fail += 1 }
        }

        let defaults = Settings.parse("").config
        check("默认不启用任何代理写入", !defaults.chainAutoRepair && !defaults.failoverEnabled && defaults.chainFrontKeyword.isEmpty)
        check("旧版默认写入的自愈开关不代表授权", !Settings.parse("链路自愈 = 是").config.chainAutoRepair)
        check("旧 JSON 默认值不启用自愈",
              (try? JSONDecoder().decode(Config.self, from: Data(#"{"chainAutoRepair":true}"#.utf8)))?.chainAutoRepair == false)
        let opted = Settings.parse("允许链路自愈 = 是").config
        check("手动启用后可保存并重新读取", opted.chainAutoRepair &&
              Settings.parse(Settings.merge("链路自愈 = 是", with: opted)).config.chainAutoRepair)
        var sample = Config()
        sample.chainNode = "exit-a"
        sample.frontNode = "front-a"
        sample.proxyGroup = "MAIN"
        sample.expectedExitIPs = ["192.0.2.10", "192.0.2.12"]
        sample.homeSocketHost = "192.0.2.10"
        sample.homeSocketPort = 1080
        sample.delayTestURL = "http://www.gstatic.com/generate_204?a=1&b=2"
        sample.quietHours = "23:00-08:00"

        // 1. 生成 → 解析 往返一致
        let rendered = Settings.render(sample)
        let (back, w1) = Settings.parse(rendered)
        let same = Settings.fields.allSatisfy { $0.get(back) == $0.get(sample) }
        check("生成后再解析：所有字段往返一致、无警告", same && w1.isEmpty, dump: w1.joined(separator: "\n"))
        check("生成的文件含中文分节与说明", rendered.contains("[检测路径]") && rendered.contains("内核socket = 自动"))
        let noExample = Settings.fields.filter { (Settings.examples[$0.key] ?? "").isEmpty }.map(\.key)
        check("每个设置项都有填写示例", noExample.isEmpty, dump: noExample.joined(separator: "、"))
        let badExample = Settings.fields.filter { f in
            var c = Config(); return f.set(&c, Settings.examples[f.key] ?? "") != nil
        }.map(\.key)
        check("所有示例本身都是合法值", badExample.isEmpty, dump: badExample.joined(separator: "、"))
        check("界面显示名：拆单位、中英文加空格",
              Settings.displayName("内核socket") == ("内核 socket", nil)
              && Settings.displayName("探测间隔秒") == ("探测间隔", "秒")
              && Settings.displayName("连续失败判定次数") == ("连续失败判定", "次")
              && Settings.displayName("家宽socket地址").name == "末端 socket 地址")

        // 2. 宽松写法
        let loose = """
        [检测路径]
        内核 socket = "~/my.sock"
        备用socket = /a.sock， /b.sock
        Verge配置目录 = auto
        [提醒]
        系统通知 = 关
        提示音 = true
        免打扰时段 = 22：30～07:00
        [探测]
        延迟测试地址 = http://x/y?a=1&b=2
        """
        let (lc, w2) = Settings.parse(loose)
        check("键名忽略空格、值可加引号、~ 展开",
              lc.socketSetting == "~/my.sock" && lc.mihomoSocket == NSHomeDirectory() + "/my.sock")
        check("中文逗号分隔列表", lc.socketExtraCandidates == ["/a.sock", "/b.sock"])
        check("auto / 自动 都表示自动", lc.vergeDirSetting.isEmpty)
        check("开关接受 关 / true", lc.notifyOnFailure == false && lc.soundOnFailure == true)
        check("值里的等号不被截断", lc.delayTestURL == "http://x/y?a=1&b=2")
        check("免打扰时段接受全角冒号与波浪线", QuietHours.parse(lc.quietHours) != nil && w2.isEmpty,
              dump: w2.joined(separator: "\n"))

        // 3. 写错的值：回落默认 + 带行号警告
        let bad = """
        探测间隔秒 = 快一点
        系统通知 = 也许
        不存在的项 = 1
        这一行没有等号
        """
        let (bc, w3) = Settings.parse(bad)
        check("写错的数字回落默认值", bc.probeIntervalSec == Config().probeIntervalSec)
        check("写错的开关回落默认值", bc.notifyOnFailure == Config().notifyOnFailure)
        check("每处问题都带行号提示（4 处）",
              w3.count == 4 && w3[0].hasPrefix("第 1 行") && w3[3].hasPrefix("第 4 行"),
              dump: w3.joined(separator: "\n"))

        // 4. 原位更新：保留注释与用户写法，只改变化的行；缺项补到分节末尾
        let user = """
        # 我自己的备注：别删
        [监控对象]
        被监控节点 = exit-a
        # 前置会自动换
        前置节点 = 旧前置

        [提醒]
        系统通知 = true
        """
        var updated = Settings.parse(user).config
        updated.frontNode = "新前置"
        let merged = Settings.merge(user, with: updated)
        check("原位更新：用户注释保留", merged.contains("# 我自己的备注：别删") && merged.contains("# 前置会自动换"))
        check("原位更新：只改变化的行", merged.contains("前置节点 = 新前置") && !merged.contains("旧前置"), dump: merged)
        check("原位更新：语义相同的写法不被改写（true 保持 true）", merged.contains("系统通知 = true"), dump: merged)
        let mergedLines = merged.components(separatedBy: "\n")
        let monitorIdx = mergedLines.firstIndex(of: "[监控对象]") ?? -1
        let groupIdx = mergedLines.firstIndex(of: "代理组 = ") ?? -1
        let alertIdx = mergedLines.firstIndex(of: "[提醒]") ?? -1
        check("缺项补进对应分节（代理组落在 [监控对象] 与 [提醒] 之间）",
              monitorIdx >= 0 && groupIdx > monitorIdx && groupIdx < alertIdx, dump: merged)
        check("缺失的整个分节追加到末尾", merged.contains("[检测路径]") && merged.contains("[自动干预]"))
        let (again, w4) = Settings.parse(merged)
        check("更新后的文件可再解析且无警告", again.frontNode == "新前置" && w4.isEmpty, dump: w4.joined(separator: "\n"))
        check("无变化时 merge 结果与原文相同", Settings.merge(merged, with: again) == merged)

        // 5. 免打扰跨午夜
        let cal = Calendar.current
        func at(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: Date())! }
        check("免打扰 23:00-08:00：23:30 / 07:59 在内，08:00 / 12:00 不在",
              QuietHours.contains("23:00-08:00", at: at(23, 30)) && QuietHours.contains("23:00-08:00", at: at(7, 59))
              && !QuietHours.contains("23:00-08:00", at: at(8, 0)) && !QuietHours.contains("23:00-08:00", at: at(12, 0)))

        // 6. socket 候选：设置项与备用候选排在最前
        var sc = Config()
        sc.socketSetting = "/custom.sock"
        sc.socketExtraCandidates = ["/extra.sock"]
        let cands = sc.socketCandidates(preferred: "/old.sock")
        check("socket 候选顺序：设置 → 当前 → 备用 → 已知位置",
              Array(cands.prefix(3)) == ["/custom.sock", "/old.sock", "/extra.sock"]
              && cands.contains("/tmp/verge/verge-mihomo.sock"), dump: cands.joined(separator: "\n"))

        heading("结果")
        line("通过 \(pass) 项，失败 \(fail) 项")
        return fail == 0
    }
}
