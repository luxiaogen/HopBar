# HopBar

macOS 原生菜单栏工具，用于监控和诊断 Clash Verge / mihomo 链式代理。

![HopBar 菜单栏与只读诊断示例](assets/readme/hero.svg)
![macOS 13+、Swift 5、AppKit、Xcode 命令行工具与离线测试](assets/readme/badges.svg)

[English overview](#english-overview)

## 下载与首次打开

需要 macOS 13 或更新版本，以及能通过 Unix socket 访问的本机 Clash Verge / mihomo。预编译包面向 Apple Silicon（arm64）。

1. 到 [GitHub Releases](https://github.com/luxiaogen/HopBar/releases) 查看已发布版本。以 v1.0.0 为例，将 `HopBar-v1.0.0-arm64.zip` 和 `HopBar-v1.0.0-arm64.zip.sha256` 下载到同一目录。若尚无安装包，可从源码构建。
2. 在下载目录执行以下命令。仅在校验显示 `OK` 时继续。

   ```sh
   shasum -a 256 -c HopBar-v1.0.0-arm64.zip.sha256
   ```

3. 解压后将 `HopBar.app` 拖入「应用程序」，双击启动。HopBar 显示在菜单栏，Dock 中没有常驻图标。
4. 当前构建使用本地临时签名，未经过 Apple 公证。若 macOS 提示无法验证开发者，且你已确认来源可信、下载完整，可按 [Apple 的首次打开说明](https://support.apple.com/zh-cn/102445) 在「系统设置 → 隐私与安全性」中选择「仍要打开」。如系统提示应用已损坏或包含恶意软件，请停止并检查下载来源。

## 从源码构建

安装 Xcode Command Line Tools，在项目根目录运行以下命令。构建脚本按本机架构编译，应用无需安装即可运行。

```sh
./scripts/build.sh
open build/HopBar.app
```

可选的 `./scripts/install.sh` 会构建、安装并启动 HopBar。默认安装到 `/Applications/HopBar.app`，也可运行 `DEST="$HOME/Applications/HopBar.app" ./scripts/install.sh`。父目录须已存在，已有目标须通过应用身份检查。如已设置 HopBar 登录自启，脚本会更新其启动路径。

## 配置与旧版迁移

**首次启动时，HopBar 优先使用 `~/.config/hopbar/settings.conf`。** 若该文件不存在，菜单栏程序会从 VirNetCard 的 `~/.config/virnetcard/settings.conf` 导入设置，也兼容旧目录中的 `config.json`。旧文件保持原样，日志、降级状态及登录自启项不会复制。两个版本使用独立的应用标识，HopBar 的 Bundle ID 和自启标识均为 `com.luxiaogen.hopbar`。

**新配置默认只监控和提醒。** 链路自愈和自动降级均关闭。旧版可能自动写入「链路自愈」开启值，迁移时忽略这个旧键，保留手动设置的「允许链路自愈」和「自动降级」。建议只让一个版本管理代理。只读命令可以读取旧配置，始终禁用两种干预，也不会触发迁移写入。

先在 Clash Verge 中配置含 `dialer-proxy` 的链式节点，再完成以下设置。

1. 打开菜单栏的「设置」，在「监控对象」里确认末端节点和承载它的代理组。只有一个链式候选时可自动识别，多个候选时请从下拉列表中选择。
2. 填写可信来源提供的「期望出口 IP」。多个值用逗号分隔。留空只展示实测结果，不会把第一次测到的地址当成期望值。
3. 确认本地混合代理端口，默认 `7897`。设为 `0` 会停用出口校验，链路无法通过完整验证。
4. 检查末端对端地址。可从连接表自动识别唯一的对端。多个节点共用前置、存在多个对端或切换监控对象时，请手动核对地址和端口。设置文件沿用键名 `家宽socket地址`。

## 如何判断链路

![三层判据与默认采样间隔](assets/readme/how-it-works.svg)

菜单栏、自检和链路诊断共用一份判定逻辑。

| 层次 | 证据 | 边界 |
| --- | --- | --- |
| 节点可达 | mihomo 的节点延迟测试成功且延迟大于零 | 仅表示该节点能访问测试地址 |
| 出口 IP 匹配 | 经本地混合代理端口请求回显服务，HTTP 200 且响应为期望列表中的单个 IP | 无期望值、请求失败、无效响应都无法通过 |
| 实际链路观测 | 在同一次 `/connections` 快照内按末端 IP 和已配置的端口统计连接，检查每条 `chains` 是否包含实际前置节点 | 嵌套前置组按当前选择逐层解析。空列表、读取失败和部分匹配分别处理 |

先检查内核、配置、代理组选中项和节点可达性。对已选中且可达的链路，按以下顺序判定。

- **出口不匹配优先报告「出口异常」**，即使没有活动连接或连接表读取失败。
- 目标连接中有任何一条未经过实际前置，报告「链路异常」。出口请求连续失败达到阈值时报告「出口校验失败」。
- 节点超时恢复后会重新校验出口。稳定观察期内显示「观察中」。出口尚未核验时显示「出口待验证」。
- 出口匹配后，连接表读取失败或无法确认前置时显示「链路待验证」，无目标连接时显示「链路空闲」。只有至少一条目标连接且全部匹配前置，才显示「链路已验证」。

![相同出口下，目标连接是否经过前置的对比示例](assets/readme/silent-failure.svg)

默认每 15 秒采样。未使用节点时，后台主动拨号间隔至少 60 秒。出口匹配后默认每 300 秒复核，异常后按退避间隔重试。快照只能说明采样时观测到的路径，无法保证某个应用的下一次请求会使用相同路由。

## 命令行

```sh
BIN=build/HopBar.app/Contents/MacOS/HopBar
"$BIN" --detect
"$BIN" --selftest
"$BIN" --chain-check
"$BIN" --watch 30
"$BIN" --diag
```

| 命令 | 行为 |
| --- | --- |
| `--detect` | 读取拓扑，显示候选设置。加 `--save` 才写入自身设置，无法确定节点时拒绝保存 |
| `--selftest`、`--chain-check` | 执行一次只读诊断，前者另附环境信息。仅完整验证通过时返回 0，未通过或超时返回 1 |
| `--watch 秒数` | 只读观察状态变化，到时结束。正常结束返回 0 |
| `--diag`、`--trace` | 前者查看本机环境、内核 API 和自启信息，后者单独采样菜单栏窗口位置 |
| `--chain-repair` | **写操作**。尝试补回前置并热重载。加 `--force` 会在已有前置时重新选择 |

菜单「自动干预」里的链路自愈开关允许程序改写 Clash Verge 配置并热重载。前置关键字留空时只尝试已记录的前置。修复会在修改扩展文件前备份，运行配置校验失败时尝试回滚。自动降级开关允许持续超时后切换代理组，恢复后切回。开启前请自行备份配置。

## 隐私与离线测试

只读诊断仍会主动探测。默认节点测试访问 `www.gstatic.com`，出口回显通过本地代理访问 `ipinfo.io` 或 `api.ipify.org`，可在设置中更换。菜单「ping0 复核」仅在点击后用浏览器打开外部站点。

CLI 输出、设置、事件日志和截图可能含节点名、IP 和本机路径。公开反馈优先用「脱敏摘要」，发送前请复查。不要上传本机配置、历史备份或整个构建目录。

```sh
./scripts/test.sh
# 已构建时也可单独扫描
./scripts/check_privacy.sh
# 可选的项目外 UTF-8 词表，每行一项
HOPBAR_PRIVATE_TERMS="$HOME/.config/hopbar-private-terms" ./scripts/check_privacy.sh
```

测试需 Python 3。脚本重新编译、检查签名及 plist，运行 Swift 内置测试，再用临时用户目录、Unix socket 和回环 HTTP 服务模拟 mihomo 与出口回显。不会安装应用。任一测试失败或隐私扫描命中都会返回非零退出码。

扫描覆盖 `Sources`、`scripts`、`Tests`、`Resources`、`assets`、`.github`、README、LICENSE、.gitignore 和新构建的整个应用包。通用规则检查凭据格式、公网 IP、个人路径和私钥标记。可用项目外词表补查特定名称或口令。输出只列文件和类别。扫描不覆盖历史备份，也无法识别所有未标记的私人字符串。

## 发布打包

在 Apple Silicon 上运行 `./scripts/package_release.sh`。脚本重新构建应用，运行离线测试和隐私扫描，读取应用版本和架构，再解压验签并比对可执行文件。v1.0.0 对应的输出为 `build/HopBar-v1.0.0-arm64.zip` 和同目录下的 `.zip.sha256` 文件。脚本只在本地打包。

[CI](.github/workflows/ci.yml) 在推送和拉取请求时使用 [macOS ARM64 运行器](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) 检查构建、测试、架构、签名及隐私规则。

## English overview

HopBar is a native macOS menu-bar monitor for chained proxies in Clash Verge / mihomo. See [Releases](https://github.com/luxiaogen/HopBar/releases) for Apple Silicon packages and matching SHA-256 files. You can also build with `./scripts/build.sh` and open `build/HopBar.app`. On first launch, HopBar imports legacy settings into `~/.config/hopbar` if needed, leaving the original files and login item intact.

Choose a monitored node and group, then enter the expected exit IP and verify the endpoint. HopBar requires a successful node probe, a matching exit IP and at least one observed target connection, with every target connection using the resolved relay. An exit mismatch takes priority over idle traffic. Both `--selftest` and `--chain-check` return zero only on full verification.

New settings disable automatic repair and failover. Upgrades ignore the old automatic repair flag and retain your failover preference. Read-only diagnostics disable both actions regardless of preferences. Live checks contact the configured test and IP echo services. Use `./scripts/test.sh` for offline tests and privacy checks. Review diagnostic output before sharing.

## License

[MIT](LICENSE) © 2026 luxiaogen
