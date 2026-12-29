<p align="center">
  <a href="assets/readme/app-icon.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@a1eb7164f4b522d69ac0508410c557cd70924422/assets/readme/app-icon.png" width="88" alt="HopBar app icon">
  </a>
</p>

<h1 align="center">HopBar</h1>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  Monitor Clash Verge / mihomo proxy chains from the macOS menu bar.
</p>

<p align="center">
  <a href="https://github.com/luxiaogen/HopBar/releases/download/v1.1.0/HopBar-v1.1.0-arm64.zip"><strong>Download v1.1.0</strong></a> ·
  <a href="https://github.com/luxiaogen/HopBar/releases/download/v1.1.0/HopBar-v1.1.0-arm64.zip.sha256">SHA-256</a> ·
  <a href="https://github.com/luxiaogen/HopBar/releases">All releases</a>
</p>

Traffic can skip the relay without changing your exit IP. HopBar checks whether the exit node responds, whether the IP matches, and which route mihomo reports for each connection to that node.

<p align="center">
  <a href="assets/readme/menu.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@6d5238e1ca388b3ab2d459f720adc20a2aed6c8f/assets/readme/menu.png" width="380" alt="HopBar menu showing all 138 connections using the relay, 152 ms latency and a matching exit IP. Node names and IP are redacted.">
  </a>
</p>

## Get started

The download is for **Apple Silicon** on **macOS 13+**. HopBar connects to mihomo over a local Unix socket. The app uses Chinese menu labels.

1. Save the ZIP and SHA-256 file in one folder. Run this command there and check for `OK`.

   ```sh
   shasum -a 256 -c \
     HopBar-v1.1.0-arm64.zip.sha256
   ```

2. Unzip and open `HopBar.app`. Apple hasn’t notarized this ad hoc signed build. If macOS cannot verify the developer, follow [Apple’s guidance](https://support.apple.com/en-us/102445) only if you trust the source.
3. In Clash Verge, select an exit node with a `dialer-proxy`. In HopBar’s menu, open **设置 → 监控对象**. Select the same node and group, then enter the expected exit IPs (comma-separated).
4. Confirm the mixed port under **连接设置**. The default is `7897`. If nodes share a relay, check the exit node’s socket address under **监控对象**. Send traffic through the chain and click **检测**.

HopBar opens the setup guide on first launch if it finds no HopBar or VirNetCard settings. Reopen it from **H → 使用指南** in the menu bar. If H is missing, check Thaw’s hidden items or your menu bar manager.

<p align="center">
  <a href="assets/readme/first-launch.png">
    <img src="https://cdn.jsdelivr.net/gh/luxiaogen/HopBar@12d93fcffc50c16a814950faf919dbb51bb59fcc/assets/readme/first-launch.png" width="760" alt="HopBar v1.1.0 setup guide showing how to connect to Clash Verge, select a proxy chain and run the first check.">
  </a>
</p>

## AI exits (source build)

By default HopBar checks Claude and Codex. Open **H → AI 出口** for countries, IPs, request times and observed nodes. Click an IP to copy it. `US` means both checks returned the US. `JP/US` lists Claude first, then Codex. `?` means a missing result and `!` flags a direct route or an unexpected IP. Country codes cannot verify the proxy chain.

HopBar reads local mihomo connections and network settings every two seconds. **Idle (空闲)** means no connections to the monitored domains were observed. The menu flags unreadable connection data, direct routes and potential TUN issues separately.

Once you’ve checked the exits, choose **记住当前出口** to remember each service’s country or both its country and IP. HopBar keeps these references on this Mac for alerts. This feature never switches proxies or disconnects apps.

Under **设置 → 探测 → 高级探测设置 → AI 监控组合**, replace Claude with Gemini or Antigravity, or choose Codex alone. For Google services HopBar only observes active connections and direct routes in mihomo. **The country code then refers to Codex alone.**

Once a minute HopBar requests the selected public `/cdn-cgi/trace` pages on `chatgpt.com` and, if selected, `api.anthropic.com` through the local proxy. No credentials or chat content are sent. App traffic may take a different route. Alerts respect notification preferences and quiet hours. Turn off **检查 AI 出口** to stop monitoring.

## Read the result

- **Verified (链路已验证)** · The node responded, the IP matched, and at least one connection was observed. All used the relay.
- **Idle (链路空闲)** · The IP matched, but HopBar saw no active connections to the node.
- **Exit mismatch (出口异常)** · The IP was outside your list. This takes priority over idle traffic.
- **Route mismatch (链路异常)** · At least one connection to the node lacked the expected relay.

**Automatic repair and failover are off by default.** Checks contact external test and IP services. Review the redacted summary (**脱敏摘要**) before sharing it.

<details>
<summary>Read-only CLI, source build and migration</summary>

Run a read-only check if you installed HopBar in Applications.

```sh
(cd /Applications/HopBar.app &&
  Contents/MacOS/HopBar --chain-check)
```

Both `--chain-check` and `--selftest` return `0` only for a verified chain. A missing expected IP prevents verification.

To build locally, install Xcode Command Line Tools and run these commands from the repository root.

```sh
./scripts/build.sh
open build/HopBar.app
```

Run `./scripts/test.sh` for offline tests and privacy checks (Python 3 required).

On first launch, if `~/.config/hopbar/settings.conf` is missing, HopBar imports VirNetCard settings. The original files and login item stay intact. Review **自动干预** because explicit preferences can carry over.

</details>

[MIT License](LICENSE)
