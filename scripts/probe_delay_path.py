"""对照实验：在指定节点上测试延迟，观察指定对端的连接数变化。"""
import argparse
import json
import subprocess
import threading
import time
import urllib.parse

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--socket", required=True)
parser.add_argument("--host", required=True)
parser.add_argument("--port", required=True, type=int)
parser.add_argument("--front", required=True, help="前置实际节点")
parser.add_argument("--node", required=True, help="被监控节点")
parser.add_argument("--test-url", required=True, help="用户控制的延迟测试地址")
options = parser.parse_args()
SOCK, HOME_IP, FRONT = options.socket, options.host, options.front
BLACKHOLE = options.test_url
TIMEOUT_MS = 3000
CONCURRENCY = 3
TRACE_SEC = 9.0
SAMPLE_INTERVAL = 0.05


def curl(args, timeout=12):
    try:
        return subprocess.run(["/usr/bin/curl", "-q", "--noproxy", "*"] + args, capture_output=True,
                              text=True, timeout=timeout).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def chain_home_count():
    """统计目标 IP 和端口匹配且链路包含实际前置的连接。"""
    try:
        d = json.loads(curl(["-s", "-m", "3", "--unix-socket", SOCK,
                             "http://localhost/connections"]))
    except json.JSONDecodeError:
        return -1
    n = 0
    for c in d.get("connections", []):
        md = c.get("metadata") or {}
        dest = "%s:%s" % (md.get("destinationIP"), md.get("destinationPort"))
        if FRONT in (c.get("chains") or []) and dest == f"{HOME_IP}:{options.port}":
            n += 1
    return n


def trace(label, node, concurrency, seconds):
    """在 seconds 内持续采样连接数；中途并发发起 concurrency 次黑洞延迟测试。"""
    series = []
    stop = threading.Event()

    def sampler():
        while not stop.is_set():
            series.append((time.time(), chain_home_count()))
            time.sleep(SAMPLE_INTERVAL)

    def stimulus():
        enc = urllib.parse.quote(node, safe="")
        url = urllib.parse.quote(BLACKHOLE, safe="")
        threads = []
        for _ in range(concurrency):
            def one():
                curl(["-s", "-m", "10", "--unix-socket", SOCK,
                      "http://localhost/proxies/%s/delay?timeout=%d&url=%s"
                      % (enc, TIMEOUT_MS, url)])
            t = threading.Thread(target=one, daemon=True)
            t.start()
            threads.append(t)

    t = threading.Thread(target=sampler, daemon=True)
    t.start()
    time.sleep(3.0)                      # 前 3 秒为基线
    t0 = time.time()
    if node is not None:
        stimulus()                        # 第 3 秒起施加刺激
    time.sleep(seconds - 3.0)
    stop.set()
    t.join(timeout=3)

    base = [v for ts, v in series if ts < t0 and v >= 0]
    stim = [v for ts, v in series if ts >= t0 and v >= 0]
    if not base or not stim:
        print("  采样失败")
        return None, None, None
    base_max = max(base)
    stim_max = max(stim)
    above = sum(1 for v in stim if v >= base_max + 2)
    plateau_sec = above * SAMPLE_INTERVAL
    print("  %s" % label)
    print("    基线(前3s)：min=%d max=%d 均值=%.1f" % (min(base), base_max, sum(base) / len(base)))
    print("    刺激(后%ds)：min=%d max=%d 均值=%.1f"
          % (int(seconds - 3), min(stim), stim_max, sum(stim) / len(stim)))
    print("    超出基线上限 ≥2 条 的持续时间 ≈ %.2f 秒（预期约 %.1f 秒）"
          % (plateau_sec, TIMEOUT_MS / 1000.0))
    print("    时间序列：" + " ".join(str(v) for v in
                                     [x for _, x in series])[:220])
    print()
    return base_max, stim_max, plateau_sec


def main():
    print(f"被计数对象：经前置节点连接到 {HOME_IP}:{options.port}")
    print("并发黑洞测试：%d 路，timeout=%dms，URL=%s" % (CONCURRENCY, TIMEOUT_MS, BLACKHOLE))
    print()

    print("[对照组] 对前置节点做并发黑洞测试")
    b1, s1, p1 = trace("对照组", FRONT, CONCURRENCY, TRACE_SEC)
    time.sleep(2)

    print("[实验组] 对 末端节点 做并发黑洞测试")
    b2, s2, p2 = trace("实验组", options.node, CONCURRENCY, TRACE_SEC)
    time.sleep(2)

    print("[空白组] 不做测试，纯基线（验证前 3 秒基线是否稳定）")
    b3, s3, p3 = trace("空白组", None, 0, TRACE_SEC)

    if None in (b1, s1, p1, b2, s2, p2, b3, s3, p3):
        raise SystemExit("采样失败，无法比较")
    print("=" * 62)
    print("%-22s %10s %10s %12s" % ("组", "基线上限", "刺激峰值", "平台期(秒)"))
    print("%-22s %10s %10s %12s" % ("对照·前置节点", b1, s1, "%.2f" % p1))
    print("%-22s %10s %10s %12s" % ("实验·末端节点", b2, s2, "%.2f" % p2))
    print("%-22s %10s %10s %12s" % ("空白", b3, s3, "%.2f" % p3))
    print()
    if s2 - b2 >= 2 and p2 >= TIMEOUT_MS / 1000.0 * 0.5 and (s1 - b1) < 2:
        print("判定：✅ 决定性证据 —— 末端节点 的延迟测试确实沿 dialer-proxy 建立了")
        print("      到 %s 的连接（并发 %d 路产生约 %d 条、持续约 %.1f 秒的平台期），"
              % (HOME_IP, CONCURRENCY, s2 - b2, p2))
        print("      而对前置节点做同样测试则无此现象。")
    elif s2 - b2 < 2:
        raise SystemExit("判定：未观测到足够的目标连接增长，无法验证前置路径。")
    else:
        raise SystemExit("判定：信号不完全，请结合序列人工判读。")


main()
