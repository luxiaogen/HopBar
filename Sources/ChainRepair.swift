// ChainRepair.swift — 链式代理"断了"的时候自动把前置节点补回去
//
// 为什么必须有这个东西：
// 末端节点（exit-a）的 `dialer-proxy` 只能写在**用户扩展文件**里，而 Clash Verge
// 每次订阅更新 / 重新应用配置都会**重新生成**运行配置 `clash-verge.yaml`。
// 只要那行字没了，链路就悄悄退化成"直连末端 socket"——
// **组选中项看起来完全正常、出口 IP 一模一样、延迟也照常返回**，
// 唯一区别是本机→末端节点的这一跳不再经前置节点。这个故障极其隐蔽，
// 光看界面永远发现不了，只能靠 /connections 里那条底层拨号连接的 chains 判。
//
// 安全边界（重要）：
// 1. **只在链路已经断了**（末端节点的 dialer-proxy 为空）时才动手，
//    因此不可能把本来正常的配置改坏；
// 2. 改前先备份（扩展文件留 .bak，运行文件在内存里留原文）；
// 3. 热重载后**回读校验**；不通过就立刻把运行文件的原文写回去并再次热重载；
// 4. 连续失败 3 次就不再尝试，改为在菜单里如实报告。
import Foundation

enum ChainRepair {

    struct Outcome {
        var ok: Bool
        var front: String
        var note: String
    }

    // MARK: - 路径

    /// Clash Verge 的配置家目录。内核以 `-f <此目录>/clash-verge.yaml` 启动，
    /// 且 `PUT /configs` 只接受该目录内部的路径，所以这个目录是唯一的落点。
    ///
    /// ⚠︎ Clash Verge 2.5.5 起内核改由系统服务托管，实际运行的是
    /// `/Library/Application Support/clash-verge-service/users/<uid>/runtime/config.yaml`，
    /// 那个目录是 root 权限、本程序读不到也写不了。用户目录下的 `clash-verge.yaml`
    /// 仍由 Verge 照常生成，所以本函数照旧可用；但"写完再热重载"这一步很可能被内核
    /// 以路径不在允许范围为由拒绝——`repair()` 会据此回滚并把原因报出来，不会改坏配置。
    static func configHome(_ cfg: Config) -> URL? {
        let fm = FileManager.default
        // 设置文件里指定了目录就只认它（用户明确说了在哪，就不要猜）。
        if !cfg.vergeDirSetting.isEmpty {
            let dir = URL(fileURLWithPath: Settings.expandPath(cfg.vergeDirSetting))
            return fm.fileExists(atPath: dir.appendingPathComponent("clash-verge.yaml").path) ? dir : nil
        }
        let support = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
        let names = [
            "io.github.clash-verge-rev.clash-verge-rev",
            "io.github.clash-verge-rev.clash-verge",
            "io.github.zzzgydi.clash-verge",
            "clash-verge",
        ]
        for name in names {
            let dir = support.appendingPathComponent(name)
            if fm.fileExists(atPath: dir.appendingPathComponent("clash-verge.yaml").path) {
                return dir
            }
        }
        return nil
    }

    /// 内核自带的配置校验器。找不到就跳过"预校验"这一步（仍靠回读校验兜底）。
    static func mihomoBinary(_ cfg: Config) -> String? {
        if !cfg.mihomoBinSetting.isEmpty {
            let path = Settings.expandPath(cfg.mihomoBinSetting)
            return FileManager.default.isExecutableFile(atPath: path) ? path : nil
        }
        let paths = [
            "/Applications/Clash Verge.app/Contents/MacOS/verge-mihomo",
            "/Applications/Clash Verge Rev.app/Contents/MacOS/verge-mihomo",
            "/Library/Application Support/clash-verge-service/cores/verge-mihomo",
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: - 选前置节点

    /// 未设置筛选条件时只使用该链路记录的前置，不猜测订阅中的节点名。
    static func pickFront(api: MihomoClient, cfg: Config, groupMembers: [String]) -> (name: String, ms: Int)? {
        guard let proxies = api.proxies() else { return nil }
        if cfg.chainFrontKeyword.isEmpty {
            let front = cfg.frontNode
            guard !front.isEmpty, front != cfg.chainNode, proxies[front] != nil,
                  let leaf = ChainEvidence.leaf(front, in: proxies), leaf != cfg.chainNode,
                  case .ok(let ms) = api.delay(node: front, url: cfg.delayTestURL, timeoutMs: cfg.probeTimeoutMs),
                  ms <= cfg.chainFrontMaxMs else { return nil }
            return (front, ms)
        }
        let groupTypes: Set<String> = [
            "Selector", "URLTest", "Fallback", "LoadBalance", "Relay",
            "Direct", "Reject", "RejectDrop", "Compatible", "Pass", "PassRule", "Dns",
        ]
        var pool: [String] = []
        for (name, value) in proxies {
            guard let dict = value as? [String: Any] else { continue }
            if groupTypes.contains(dict["type"] as? String ?? "") { continue }
            if name == cfg.chainNode { continue }
            if !name.contains(cfg.chainFrontKeyword) { continue }
            if !groupMembers.isEmpty, !groupMembers.contains(name) { continue }
            pool.append(name)
        }
        // 按内核已缓存的延迟排序，把已知良好的排在前面，减少现场探测次数。
        pool.sort { cachedDelay(proxies[$0]) < cachedDelay(proxies[$1]) }

        var best: (name: String, ms: Int)?
        for name in pool.prefix(6) {
            guard case .ok(let ms) = api.delay(
                node: name, url: cfg.delayTestURL, timeoutMs: cfg.probeTimeoutMs) else { continue }
            if ms > cfg.chainFrontMaxMs { continue }
            if best == nil || ms < best!.ms { best = (name, ms) }
        }
        return best
    }

    private static func cachedDelay(_ value: Any?) -> Int {
        guard let dict = value as? [String: Any],
              let history = dict["history"] as? [[String: Any]],
              let last = history.last,
              let ms = JSON.int(last["delay"]) else { return 99_999 }
        return ms
    }

    // MARK: - YAML 文本改写（只改一行，不做通用 YAML 解析）

    /// 把 YAML 文本里名为 `node` 的节点条目的 `dialer-proxy` 设为 `front`；
    /// 该键已存在则替换，不存在则追加到条目末尾。
    /// 找不到该节点返回 nil；**已经是目标值则原样返回**（调用方比对文本即可判有无改动）。
    static func setDialerProxy(_ text: String, node: String, front: String) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard let nameIdx = lines.firstIndex(where: { isNodeName($0, equals: node) }) else {
            return nil
        }
        // 键缩进：注意 `- name: exit-a` 这种内联写法，键实际是从 "- " 之后开始的。
        let indent = keyIndent(lines[nameIdx])

        // 条目起点：向上找最近的列表项行。
        var start = nameIdx
        while start > 0,
              !lines[start].trimmingCharacters(in: .whitespaces).hasPrefix("-") {
            start -= 1
        }
        if !lines[start].trimmingCharacters(in: .whitespaces).hasPrefix("-") { start = nameIdx }

        // 条目终点：① 出现新的列表项行；② 出现缩进小于本条目的非空行（已离开该条目）。
        // 只判 ① 是不够的：扩展文件里 `prepend:` 的条目后面紧跟同级的 `append:`，
        // 那不是列表项，却同样意味着条目结束，否则会把键追加到整个文件末尾。
        var end = lines.count
        var i = start + 1
        while i < lines.count {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { i += 1; continue }
            if t.hasPrefix("-") { end = i; break }
            if leadingSpaces(raw).count < indent.count { end = i; break }
            i += 1
        }

        guard front.rangeOfCharacter(from: .newlines) == nil else { return nil }
        let keyLine = indent + "dialer-proxy: '" + front.replacingOccurrences(of: "'", with: "''") + "'"
        if let hit = (start..<end).first(where: {
            lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("dialer-proxy:")
        }) {
            if lines[hit] == keyLine { return text }   // 已经是目标值
            lines[hit] = keyLine
        } else {
            // 追加到条目最后一行之后（跳过条目尾部可能存在的空行）。
            var insertAt = end
            while insertAt > start, lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                insertAt -= 1
            }
            lines.insert(keyLine, at: insertAt)
        }
        return lines.joined(separator: "\n")
    }

    private static func isNodeName(_ line: String, equals node: String) -> Bool {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        // 列表项可能是内联写法（`- name: exit-a`），也可能把 `name:` 另起一行，
        // 两种都要认——漏掉内联写法就会在整个条目都找不到节点、静默放弃修复。
        if trimmed.hasPrefix("- ") {
            trimmed = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        guard trimmed.hasPrefix("name:") else { return false }
        var v = String(trimmed.dropFirst("name:".count)).trimmingCharacters(in: .whitespaces)
        if v.count >= 2, (v.hasPrefix("'") && v.hasSuffix("'")) || (v.hasPrefix("\"") && v.hasSuffix("\"")) {
            v = String(v.dropFirst().dropLast())
        }
        return v == node
    }

    private static func leadingSpaces(_ line: String) -> String {
        String(line.prefix { $0 == " " || $0 == "\t" })
    }

    /// 该行作为映射键的真实缩进。`- name: exit-a` 这种内联列表写法里，
    /// 键的位置在 "- " 之后，比行首缩进多两个字符——少算这两个字符，
    /// 追加出来的键就会跑到列表外面去。
    private static func keyIndent(_ line: String) -> String {
        let lead = leadingSpaces(line)
        return line.trimmingCharacters(in: .whitespaces).hasPrefix("- ") ? lead + "  " : lead
    }

    // MARK: - 主流程

    /// 尝试修复。调用方需保证「链路当前确实是断的」。
    /// - Parameter groupMembers: 代理组的候选节点列表（用于过滤前置候选）。
    static func repair(cfg: Config, api: MihomoClient, groupMembers: [String]) -> Outcome {
        guard !cfg.chainNode.isEmpty else {
            return Outcome(ok: false, front: "", note: "未配置被监控节点，跳过")
        }
        guard let home = configHome(cfg) else {
            return Outcome(ok: false, front: "", note: cfg.vergeDirSetting.isEmpty
                ? "找不到 Clash Verge 配置目录，未修改任何文件（可在设置「Verge配置目录」里指定）"
                : "设置的 Verge 配置目录里没有 clash-verge.yaml：\(cfg.vergeDirSetting)")
        }
        guard let picked = pickFront(api: api, cfg: cfg, groupMembers: groupMembers) else {
            return Outcome(ok: false, front: "",
                           note: "未找到符合设置的前置节点（或延迟超过 "
                               + "\(cfg.chainFrontMaxMs)ms），未修改任何文件")
        }
        let front = picked.name

        // 记录热重载前各 Selector 代理组的选中项，以便 payload 热重载后无感恢复。
        var savedSelections: [(group: String, now: String)] = []
        if let proxies = api.proxies() {
            for (name, value) in proxies where name != "GLOBAL" {
                guard let dict = value as? [String: Any],
                      (dict["type"] as? String) == "Selector",
                      let now = dict["now"] as? String, !now.isEmpty else { continue }
                savedSelections.append((name, now))
            }
        }

        // 1. 运行配置（磁盘上的 clash-verge.yaml）
        let runtimeURL = home.appendingPathComponent("clash-verge.yaml")
        guard let original = try? String(contentsOf: runtimeURL, encoding: .utf8) else {
            return Outcome(ok: false, front: front, note: "无法读取 \(runtimeURL.lastPathComponent)")
        }
        guard let patched = setDialerProxy(original, node: cfg.chainNode, front: front) else {
            return Outcome(ok: false, front: front,
                           note: "运行配置里找不到节点「\(cfg.chainNode)」的定义，未修改任何文件")
        }

        // 2. 预校验：拿内核自己的校验器过一遍，避免把语法错误写进线上配置
        if let binary = mihomoBinary(cfg) {
            let probeURL = home.appendingPathComponent("hopbar-check-\(UUID().uuidString).yaml")
            guard FileManager.default.createFile(atPath: probeURL.path, contents: Data(patched.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else {
                return Outcome(ok: false, front: front, note: "无法创建预校验文件，未修改配置")
            }
            defer { try? FileManager.default.removeItem(at: probeURL) }
            let r = Exec.run(binary, ["-t", "-d", home.path, "-f", probeURL.path], timeout: 20)
            guard r.ok && r.output.contains("test is successful") else {
                return Outcome(ok: false, front: front, note: "补上 dialer-proxy 后配置校验不通过，未修改配置")
            }
        }

        // 3. 写运行配置 + 热重载（优先用 payload 绕开系统服务目录 SAFE_PATHS 限制）
        if patched != original {
            guard (try? patched.write(to: runtimeURL, atomically: true, encoding: .utf8)) != nil else {
                return Outcome(ok: false, front: front, note: "写入运行配置失败")
            }
        }
        let reloaded = api.reload(configContent: patched) || api.reload(configPath: runtimeURL.path)
        guard reloaded else {
            if patched != original, (try? original.write(to: runtimeURL, atomically: true, encoding: .utf8)) == nil {
                return Outcome(ok: false, front: front, note: "热重载失败且回滚写入失败，请检查运行配置")
            }
            return Outcome(ok: false, front: front, note: "热重载失败，磁盘已恢复原配置，请检查内核状态")
        }

        // 恢复热重载前各代理组的选中项
        for item in savedSelections {
            _ = api.select(group: item.group, node: item.now)
        }

        // 4. 回读校验：内核里该节点的 dialer-proxy 必须真的变成目标值
        let live = (api.proxies()?[cfg.chainNode] as? [String: Any])?["dialer-proxy"] as? String ?? ""
        guard live == front else {
            if patched != original {
                guard (try? original.write(to: runtimeURL, atomically: true, encoding: .utf8)) != nil,
                      api.reload(configContent: original) || api.reload(configPath: runtimeURL.path) else {
                    return Outcome(ok: false, front: front, note: "回读校验及回滚失败，请检查运行配置和内核状态")
                }
            }
            return Outcome(ok: false, front: front, note: "热重载后校验未通过，已保留原配置，请检查内核状态")
        }

        // 5. 同步写回持久来源，让 Verge 下次重新生成配置时也带上这一行
        var patchedFiles: [String] = []
        for file in extensionFiles(home: home, containing: cfg.homeSocketHost) {
            guard let text = try? String(contentsOf: file, encoding: .utf8),
                  let fixed = setDialerProxy(text, node: cfg.chainNode, front: front),
                  fixed != text else { continue }
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let backup = file.appendingPathExtension("bak-\(stamp)")
            guard (try? FileManager.default.copyItem(at: file, to: backup)) != nil,
                  (try? fixed.write(to: file, atomically: true, encoding: .utf8)) != nil else { continue }
            patchedFiles.append(file.lastPathComponent)
        }

        let persisted = patchedFiles.isEmpty
            ? "；⚠︎ 未找到可写的扩展文件，Verge 重新应用配置后可能再次丢失"
            : "；已写回 \(patchedFiles.joined(separator: "、"))"
        return Outcome(ok: true, front: front,
                       note: "自动补回前置「\(front)」（\(picked.ms)ms）\(persisted)")
    }

    /// 可能定义了该节点的用户扩展文件：优先用「末端 socket 地址」做筛选，
    /// 避免误改到同名但无关的文件。
    private static func extensionFiles(home: URL, containing needle: String) -> [URL] {
        let dir = home.appendingPathComponent("profiles")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return []
        }
        return names
            .filter { $0.hasSuffix(".yaml") || $0.hasSuffix(".yml") }
            .sorted()
            .map { dir.appendingPathComponent($0) }
            .filter { url in
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
                return !needle.isEmpty && text.contains(needle)
            }
    }
}
