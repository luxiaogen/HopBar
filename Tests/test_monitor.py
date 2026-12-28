"""Exercise the actual CLI with a temporary home, Unix controller and local IP echo."""
import http.server
import json
import os
from pathlib import Path
import socketserver
import subprocess
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'build/HopBar.app/Contents/MacOS/HopBar'
IP = '192.0.2.40'
CONN = {'metadata': {'destinationIP': IP, 'destinationPort': '1080', 'type': 'Inner'},
        'chains': ['relay']}


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        case = self.server.case
        case.requests.append((self.command, self.path))
        code = 200
        if self.path == '/version':
            body = {'version': 'mock'}
        elif self.path == '/proxies':
            body = {'proxies': case.proxies}
        elif self.path == '/connections':
            body, code = {'connections': case.connections}, case.connections_code
        elif self.path.startswith('/proxies/exit/delay?'):
            if case.delays:
                case.delay = case.delays.pop(0)
            body = {'delay': case.delay}
        elif '/delay?' in self.path:
            body = {'delay': case.front_delay}
            if case.next_relays:
                case.proxies['nested']['now'] = case.next_relays.pop(0)
        elif self.path == 'http://echo.invalid/ip':
            body, code = case.echo, case.echo_code
            if case.next_echo:
                case.echo = case.next_echo
        else:
            body, code = {}, 404
        self.send_response(code)
        self.end_headers()
        self.wfile.write((body if isinstance(body, str) else json.dumps(body)).encode())

    do_PUT = do_POST = do_DELETE = do_GET


class Monitor(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(dir='/private/tmp')
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.home = Path(cls.tmp.name)
        cls.env = dict(os.environ, HOME=cls.tmp.name, CFFIXED_USER_HOME=cls.tmp.name)
        cls.settings = cls.home / '.config/hopbar/settings.conf'
        cls.settings.parent.mkdir(parents=True)
        # Abort before diagnostics if Foundation did not adopt the temporary home.
        help_text = subprocess.check_output([BIN, '--help'], text=True, env=cls.env)
        home_line = next(s for s in help_text.splitlines() if 'settings.conf' in s)
        if Path(home_line.split()[-1]).resolve() != cls.settings:
            raise RuntimeError('Test home was not selected')
        cls.sock = cls.home / 'controller.sock'
        cls.api = socketserver.UnixStreamServer(str(cls.sock), Handler)
        cls.proxy = http.server.HTTPServer(('127.0.0.1', 0), Handler)
        for server in (cls.api, cls.proxy):
            threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True).start()
            cls.addClassCleanup(server.server_close)
            cls.addClassCleanup(server.shutdown)

    def setUp(self):
        self.api.case = self.proxy.case = self
        self.requests = []
        self.proxies = {
            'exit': {'type': 'Socks5', 'dialer-proxy': 'front'},
            'front': {'type': 'Selector', 'now': 'nested', 'all': ['nested']},
            'nested': {'type': 'URLTest', 'now': 'relay', 'all': ['relay']},
            'relay': {'type': 'Socks5'},
            'main': {'type': 'Selector', 'now': 'exit', 'all': ['exit', 'relay']},
        }
        self.connections = [CONN]
        self.echo = IP
        self.connections_code = self.echo_code = 200
        self.delay = 60
        self.delays = []
        self.front_delay = 17
        self.next_relays = []
        self.next_echo = None
        self.yaml = self.home / 'clash-verge.yaml'
        self.yaml.write_text('proxies:\n- name: exit\n  type: socks5\n')
        self.configure()

    def configure(self, node='exit', expected=IP, endpoint=IP + ':1080', port=None):
        port = self.proxy.server_port if port is None else port
        self.settings.write_text(f"""内核socket = {self.sock}
Verge配置目录 = {self.home}
内核程序 = {self.home}/absent
被监控节点 = {node}
前置节点 = relay
代理组 = main
家宽socket地址 = {endpoint}
期望出口IP = {expected}
出口校验地址 = http://echo.invalid/ip
本地代理端口 = {port}
延迟测试地址 = http://echo.invalid/delay
连续失败判定次数 = 1
链路自愈 = 是
允许链路自愈 = 是
自动降级 = 是
降级备用节点 = relay
降级触发秒 = 5
探测间隔秒 = 1
""")

    def cli(self, *args, code=0):
        before = (self.yaml.read_bytes(), self.yaml.stat().st_mtime_ns, self.settings.read_bytes())
        r = subprocess.run([BIN, *args], text=True, capture_output=True, env=self.env, timeout=28)
        self.assertEqual(r.returncode, code, r.stdout + r.stderr)
        self.assertEqual(before, (self.yaml.read_bytes(), self.yaml.stat().st_mtime_ns, self.settings.read_bytes()))
        self.assertTrue(all(method == 'GET' for method, _ in self.requests), self.requests)
        self.assertFalse((self.settings.parent / 'failover.json').exists())
        return r.stdout

    def status(self, label, detail):
        for cmd in ('--selftest', '--chain-check'):
            self.requests.clear()
            out = self.cli(cmd, code=0 if label == '链路已验证' else 1)
            self.assertIn('结论：' + label, out)
            self.assertIn(detail, out)
            self.assertEqual(self.requests.count(('GET', '/connections')), 1)
            if label != '链路已验证':
                self.assertNotIn('链路已验证', out)

    def delay_requests(self, node):
        return [path for _, path in self.requests if path.startswith(f'/proxies/{node}/delay?')]

    def test_nested(self):
        self.status('链路已验证', '经前置 1/1')
        self.assertFalse(self.delay_requests('relay'))

    def test_missing_front_delay_is_filled_once(self):
        out = self.cli('--watch', '3')
        self.assertIn('本机→前置 17ms', out)
        self.assertGreaterEqual(len(self.delay_requests('exit')), 2)
        self.assertEqual(len(self.delay_requests('relay')), 1)
        self.assertIn('timeout=2000&', self.delay_requests('relay')[0])
        self.assertEqual(self.requests.count(('GET', 'http://echo.invalid/ip')), 1)

    def test_front_history_avoids_probe(self):
        self.proxies['relay']['history'] = [{'delay': 32}, {'delay': 21}]
        out = self.cli('--watch', '2')
        self.assertIn('本机→前置 21ms', out)
        self.assertFalse(self.delay_requests('relay'))

    def test_failed_front_fill_backs_off_without_affecting_status(self):
        self.proxies['relay']['history'] = [{'delay': 0}]
        self.front_delay = 0
        out = self.cli('--watch', '3')
        self.assertIn('链路已验证', out)
        self.assertNotIn('本机→前置', out)
        self.assertGreaterEqual(len(self.delay_requests('exit')), 2)
        self.assertEqual(len(self.delay_requests('relay')), 1)

    def test_front_fill_tracks_the_selected_leaf(self):
        self.proxies['other'] = {'type': 'Socks5'}
        self.proxies['nested']['all'].append('other')
        self.next_relays = ['other', 'relay']
        self.cli('--watch', '4')
        self.assertGreaterEqual(len(self.delay_requests('exit')), 3)
        self.assertEqual(len(self.delay_requests('relay')), 1)
        self.assertEqual(len(self.delay_requests('other')), 1)

    def test_single(self):
        self.proxies['exit']['dialer-proxy'] = 'relay'
        self.status('链路已验证', '实际前置：relay')

    def test_discovered_node_uses_one_sample(self):
        self.configure(node='', endpoint='')
        self.status('链路已验证', '经前置 1/1')

    def test_endpoint_discovery_and_count_use_same_relay(self):
        self.configure(endpoint='')
        self.connections = [dict(CONN, chains=['front', 'relay'])]
        self.status('链路已验证', '经前置 1/1')

    def test_direct_is_not_a_relay(self):
        self.proxies['relay']['type'] = 'Direct'
        self.status('链路待验证', '待观测')
        self.cli('--watch', '1')
        self.assertFalse(self.delay_requests('relay'))

    def test_shared_front_needs_explicit_endpoint(self):
        self.proxies['other'] = {'type': 'Socks5', 'dialer-proxy': 'relay'}
        self.configure(endpoint='')
        self.status('链路待验证', '待观测')
        self.assertNotIn('家宽socket地址 = ' + IP, self.cli('--detect'))

    def test_missing_group(self):
        del self.proxies['main']
        self.status('链路待验证', '无法确认代理组')
        self.assertNotIn(('GET', 'http://echo.invalid/ip'), self.requests)

    def test_recheck_after_delay_failure(self):
        # A real exit failure still needs a fresh relay diagnosis despite the recent fill.
        self.delays = [60, 0, 60]
        self.next_echo = '198.51.100.23'
        out = self.cli('--watch', '4')
        self.assertIn('链路已验证', out)
        self.assertIn('超时', out)
        self.assertIn('前置节点正常（17ms）', out)
        self.assertEqual(len(self.delay_requests('relay')), 2)
        self.assertIn('出口异常', out)
        self.assertEqual(self.requests.count(('GET', 'http://echo.invalid/ip')), 2)

    def test_idle(self):
        self.connections = []
        self.status('链路空闲', '空闲（经前置 0/0）')

    def test_unreadable(self):
        self.connections_code = 503
        self.status('链路待验证', '连接表读取失败')

    def test_mismatch_beats_idle_and_failure(self):
        self.echo = '198.51.100.23'
        self.connections.append(dict(CONN, chains=['exit']))
        self.status('出口异常', '经前置 1/2')
        self.connections = []
        self.status('出口异常', '出口 IP：不匹配')
        self.connections_code = 503
        self.status('出口异常', '连接表读取失败')

    def test_echo_http_error_with_matching_ip(self):
        self.echo_code = 503
        self.status('出口校验失败', '出口 IP：校验失败')

    def test_first_failed_check_never_green(self):
        self.settings.write_text(self.settings.read_text().replace('判定次数 = 1', '判定次数 = 2'))
        self.echo = 'invalid response ' + IP
        self.status('出口待验证', '出口 IP：校验失败')

    def test_missing_expected_ip_and_disabled_port(self):
        self.configure(expected='')
        self.status('出口待验证', '出口 IP：未核验')
        self.configure(port=0)
        self.status('出口待验证', '出口 IP：未核验')

    def test_partial_observation(self):
        self.connections.append(dict(CONN, chains=['exit']))
        self.status('链路异常', '经前置 1/2')

    def test_group_not_selected(self):
        self.proxies['main']['now'] = 'relay'
        self.status('未监控', '出口 IP：未核验')
        self.cli('--watch', '2')
        self.assertFalse(self.delay_requests('relay'))
        self.assertNotIn(('GET', 'http://echo.invalid/ip'), self.requests)

    def test_skipped_background_failure_does_not_repeat_front_diagnosis(self):
        self.proxies['main']['now'] = 'relay'
        self.delay = 0
        self.cli('--watch', '3')
        self.assertGreaterEqual(self.requests.count(('GET', '/connections')), 2)
        self.assertEqual(len(self.delay_requests('exit')), 1)
        self.assertEqual(len(self.delay_requests('relay')), 1)

    def test_ambiguous_node_does_not_overwrite(self):
        self.proxies['alternative'] = self.proxies['exit']
        self.configure(node='')
        self.assertIn('多个链式节点', self.cli('--detect', '--save', code=1))
        self.assertIn('多个链式节点', self.cli('--selftest', code=1))
        self.configure()
        self.assertIn('被监控节点 = exit', self.cli('--detect'))

    def test_legacy_settings_read_only_then_save(self):
        old = self.home / '.config/virnetcard'
        old.mkdir(exist_ok=True)
        self.addCleanup((old / 'settings.conf').unlink)
        legacy = old / 'settings.conf'
        self.settings.rename(legacy)
        original = '# Keep this comment\n' + legacy.read_text()
        legacy.write_text(original)
        stamp = legacy.stat().st_mtime_ns
        result = subprocess.check_output([BIN, '--selftest'], env=self.env, text=True, timeout=28)
        self.assertIn('链路已验证', result)
        self.assertFalse(self.settings.exists())
        subprocess.check_call([BIN, '--detect', '--save'], env=self.env, stdout=subprocess.DEVNULL, timeout=10)
        self.assertIn('# Keep this comment', self.settings.read_text())
        self.assertEqual((legacy.read_text(), legacy.stat().st_mtime_ns), (original, stamp))
        self.configure(expected='')
        self.status('出口待验证', '出口 IP：未核验')

    def test_legacy_json_is_preserved(self):
        legacy = self.home / '.config/virnetcard/config.json'
        legacy.parent.mkdir(exist_ok=True)
        self.addCleanup(legacy.unlink)
        original = json.dumps(dict(chainNode='exit', proxyGroup='main', mihomoSocket=str(self.sock),
                                   expectedExitIPs=[IP], chainAutoRepair=True))
        legacy.write_text(original)
        self.settings.unlink()
        subprocess.check_call([BIN, '--detect', '--save'], env=self.env, stdout=subprocess.DEVNULL, timeout=10)
        self.assertIn('期望出口IP = ' + IP, self.settings.read_text())
        self.assertIn('允许链路自愈 = 否', self.settings.read_text())
        self.assertEqual(legacy.read_text(), original)

    def test_discovery_single_and_ambiguous_endpoints(self):
        self.configure(node='', expected='', endpoint='')
        self.assertIn('被监控节点 = exit', self.cli('--detect'))
        self.assertIn('家宽socket地址 = ' + IP, self.cli('--detect'))
        self.connections.append(dict(CONN, metadata=dict(CONN['metadata'], destinationPort=8000)))
        self.assertNotIn('家宽socket地址 = ' + IP, self.cli('--detect'))

    def test_cycle(self):
        self.proxies['nested']['now'] = 'front'
        self.status('链路待验证', '待观测')

    def test_read_only_even_with_repair_enabled(self):
        del self.proxies['exit']['dialer-proxy']
        self.status('观察中', '未生效')
        self.assertIn('观察中', self.cli('--watch', '2'))
        self.assertFalse(self.delay_requests('relay'))
        self.cli('--diag')

    def test_read_only_through_failover_deadline(self):
        self.delay = 0
        self.status('超时', '节点可达性：探测失败')
        self.cli('--watch', '7')
        self.assertGreaterEqual(self.requests.count(('GET', '/connections')), 6)

    def test_invalid_cli(self):
        self.cli('--watch', 'nan', code=2)
        self.cli('--chain-repair', '--diag', code=2)
        self.cli('--unknown', code=2)
