<p align="center">
  <a href="assets/readme/app-icon.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@a1eb7164f4b522d69ac0508410c557cd70924422/assets/readme/app-icon.png" width="88" alt="HopBar 应用图标">
  </a>
</p>

<h1 align="center">HopBar</h1>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  在 macOS 菜单栏监控 Clash Verge / mihomo 的链式代理。
</p>

<p align="center">
  <a href="https://github.com/luxiaogen/HopBar/releases/download/v1.1.0/HopBar-v1.1.0-arm64.zip"><strong>下载 v1.1.0</strong></a> ·
  <a href="https://github.com/luxiaogen/HopBar/releases/download/v1.1.0/HopBar-v1.1.0-arm64.zip.sha256">SHA-256 校验文件</a> ·
  <a href="https://github.com/luxiaogen/HopBar/releases">全部版本</a>
</p>

即使流量绕过了前置节点，出口 IP 也可能不变。HopBar 会检查末端节点是否可达、出口 IP 是否符合预期，再从 mihomo 的连接表核对实际路径。

<p align="center">
  <a href="assets/readme/menu.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@6d5238e1ca388b3ab2d459f720adc20a2aed6c8f/assets/readme/menu.png" width="380" alt="HopBar 实机菜单显示 138 条连接全部经过前置，整段延迟 152 ms，出口 IP 符合预期。节点名和 IP 已遮挡。">
  </a>
</p>

## 快速开始

需要 **macOS 13+**，并能通过 Unix socket 访问本机 mihomo。预编译包适用于 **Apple Silicon**。

1. 将 ZIP 和校验文件下载到同一目录，在该目录执行校验，确认输出为 `OK`。

   ```sh
   shasum -a 256 -c \
     HopBar-v1.1.0-arm64.zip.sha256
   ```

2. 解压并打开 `HopBar.app`。应用采用临时签名，未经 Apple 公证。若 macOS 无法验证开发者，请仅在确认来源可信后按 [Apple 说明](https://support.apple.com/zh-cn/102445) 打开。
3. 在 Clash Verge 中选用配置了 `dialer-proxy` 的末端节点。打开 HopBar 的 **设置 → 监控对象**，确认被监控节点和代理组，填写期望出口 IP，多个地址用逗号分隔。
4. 在 **连接设置** 核对混合代理端口（默认 `7897`）。多个节点共用前置时，在 **监控对象** 核对末端 socket 地址。让流量经过这条链路，再点 **检测**。

首次启动时，若未找到 HopBar 或 VirNetCard 的配置，HopBar 会自动打开使用指南。之后可点菜单栏 **H → 使用指南** 重新查看。若找不到 H，请检查 Thaw 等菜单栏管理工具的隐藏区。

<p align="center">
  <a href="assets/readme/first-launch.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@12d93fcffc50c16a814950faf919dbb51bb59fcc/assets/readme/first-launch.png" width="760" alt="HopBar v1.1.0 首次启动时的使用指南，分三步介绍如何连接 Clash Verge、选择监控链路并完成第一次检测。">
  </a>
</p>

## AI 出口（源码版）

默认检查 Claude 和 Codex。点 **H → AI 出口** 查看国家、出口 IP、请求耗时和观测到的节点。点 IP 即可复制。菜单栏的 `US` 表示两次检测都返回美国，`JP/US` 按 Claude、Codex 排列。`?` 表示未测到，`!` 表示直连或与期望 IP 不符。国家码不能证明链路已验证。

HopBar 每 2 秒读取一次本机 mihomo 的连接表和网络设置。**空闲**表示暂未看到相关域名的连接。读不到连接表、发现直连或 TUN 设置有风险时，菜单会单独提示。

确认出口无误后，可点 **记住当前出口**，按服务只记国家或同时记住 IP。记录仅保存在这台 Mac 上，用于比较和提醒，不会切换代理或断开连接。

在 **设置 → 探测 → 高级探测设置 → AI 监控组合** 里，可把 Claude 换成 Gemini 或 Antigravity，也可以只看 Codex。Google 服务只显示观测到的节点和直连风险，**国家码仅代表 Codex**。

HopBar 每分钟通过本地代理访问所选服务中支持检测的公开页面（`api.anthropic.com` 和 `chatgpt.com` 的 `/cdn-cgi/trace`），不发送登录信息或对话。应用实际出口可能不同。提醒遵循通知和免打扰设置。关闭「检查 AI 出口」即可停止。

## 怎么看结果

- **链路已验证** · 节点可达，出口匹配，且至少观测到一条末端连接，全部经过指定前置。
- **链路空闲** · 出口匹配，暂时没有可供核对的末端连接。
- **出口异常** · 出口 IP 不在期望列表中。即使链路空闲，也优先显示此状态。
- **链路异常** · 至少一条末端连接没有经过指定前置。

**新配置默认关闭链路自愈和自动降级。** 只读探测仍会访问外部测试和 IP 回显服务。分享前请复查 **脱敏摘要**。

<details>
<summary>只读诊断、源码构建与旧版迁移</summary>

如果已将应用放入「应用程序」，可在终端执行一次只读诊断。

```sh
(cd /Applications/HopBar.app &&
  Contents/MacOS/HopBar --chain-check)
```

`--chain-check` 和 `--selftest` 仅在链路已验证时返回 `0`。期望出口 IP 留空时无法通过验证。

从源码构建需要 Xcode 命令行工具。在仓库根目录运行以下命令。

```sh
./scripts/build.sh
open build/HopBar.app
```

运行 `./scripts/test.sh` 可执行离线测试和隐私扫描，需要 Python 3。

首次启动时，若 `~/.config/hopbar/settings.conf` 不存在，HopBar 会导入 VirNetCard 的设置，保留旧文件和原自启项。手动开启的选项可能沿用，请检查 **自动干预**。

</details>

[MIT 许可证](LICENSE)
