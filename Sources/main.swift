// main.swift — 唯一的顶层入口，按参数分流 GUI 与无界面验证模式
import AppKit

func printUsage() {
    print("""
    HopBar — 实时监控 Clash Verge 链式代理中末端节点的连接状态

    用法:
      HopBar                    启动菜单栏常驻程序
      HopBar --selftest         一次性打印环境、配置与实际探测结果后退出
      HopBar --watch <秒>       以真实定时器运行，仅在状态变化时输出
      HopBar --detect [--save]  自动探测链路拓扑并输出（--save 则写入配置）
      HopBar --failover-test    离线验证"持续超时自动降级 / 恢复自动切回"策略
      HopBar --stability-test   离线验证"超时恢复后连续稳定才提醒可以链式代理"
      HopBar --chain-check      执行同一套三层只读诊断（不改代理配置）
      HopBar --chain-repair     立即执行一次链路自愈（会改配置文件，有备份与回滚）
      HopBar --repair-test      离线验证 YAML 改写（不触网、不落盘）
      HopBar --settings-test    离线验证设置文件的解析、生成与原位更新（不落盘）
      HopBar --diag             输出环境、内核 API、进程与自启诊断信息
      HopBar --trace            启动后采样状态项窗口位置，用于排查"看不到图标"
      HopBar --verbose          启动 GUI 时输出调试日志到 stderr
      HopBar --help             显示本帮助

    设置文件: \(Config.fileURL.path)
      中文「名称 = 值」格式，每项都有说明，任何文本编辑器都能改；保存后几秒内自动生效。
      检测路径（内核 socket、Verge 配置目录、内核程序）在「[检测路径]」一节，写「自动」即自动寻找。
    """)
}

// 必须强持有，否则活动声明会被提前释放
var activityToken: NSObjectProtocol?

func runMenuBarApp(trace: Bool) {
    // 菜单栏程序没有可见窗口、也不接受交互，默认会被 App Nap 降速：
    // 定时器被合并、子进程等待被拉长，表现为"探测越来越慢、最后长时间读不到内核"。
    // 声明一个持续活动把它挡掉。
    activityToken = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep,
        reason: "持续监控链式代理链路状态")
    let appDelegate = AppDelegate()
    let app = NSApplication.shared
    appDelegate.traceEnabled = trace
    app.delegate = appDelegate
    app.setActivationPolicy(.accessory)   // 无 Dock 图标、不抢焦点
    withExtendedLifetime(appDelegate) { app.run() }
}

let arguments = Array(CommandLine.arguments.dropFirst())
func finish(_ passed: Bool) -> Never { exit(passed ? 0 : 1) }

switch arguments.first {
case "--help", "-h":
    printUsage()
case "--selftest", "--chain-check":
    finish(CLI.selftest(showEnvironment: arguments.first == "--selftest"))
case "--watch":
    guard arguments.count == 2, let seconds = Double(arguments[1]), seconds.isFinite,
          seconds > 0, seconds < Double(Int.max) else { printUsage(); exit(2) }
    CLI.watch(seconds: seconds)
case "--detect":
    guard arguments.count == 1 || arguments == ["--detect", "--save"] else { printUsage(); exit(2) }
    finish(CLI.detect(save: arguments.count == 2))
case "--failover-test":
    finish(CLI.failoverTest())
case "--stability-test":
    finish(CLI.stabilityTest())
case "--repair-test":
    finish(CLI.repairTest())
case "--settings-test":
    finish(CLI.settingsTest())
case "--chain-repair":
    guard arguments.count == 1 || arguments == ["--chain-repair", "--force"] else { printUsage(); exit(2) }
    finish(CLI.chainRepair(force: arguments.count == 2))
case "--diag":
    CLI.diag()
case nil, "--verbose", "--trace":
    guard arguments.allSatisfy({ $0 == "--trace" || $0 == "--verbose" }) else { printUsage(); exit(2) }
    Log.enabled = arguments.contains("--verbose")
    Log.writeEvents = !arguments.contains("--trace")
    runMenuBarApp(trace: arguments.contains("--trace"))
default:
    printUsage()
    exit(2)
}
