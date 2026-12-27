#!/bin/bash
# Scan the release inputs and the exact bundle, never print matched text.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import ipaddress
import os
from pathlib import Path
import re
import sys

bundle = Path('build/HopBar.app')
executable = bundle / 'Contents/MacOS/HopBar'
if not executable.is_file():
    sys.exit('缺少应用可执行文件，请先构建')
terms = []
if 'HOPBAR_PRIVATE_TERMS' in os.environ:
    path = Path(os.environ['HOPBAR_PRIVATE_TERMS']).resolve()
    if Path.cwd() in path.parents or not path.is_file():
        sys.exit('词表必须在项目外且可读')
    terms = [line.strip() for line in path.read_text().splitlines() if line.strip()]
    if not terms:
        sys.exit('本地词表为空')

rules = {
    '个人路径': rb'/(?:Users|home)/[^/\s\x00]+/|/users/[0-9]+/[^/\s\x00]+\.sock',
    '凭据字段': rb'''(?i)(?<!\w)(?:username|password|passwd|api[_-]?key|access[_-]?token|secret)["']?[ \t]*[:=][ \t]*["']?[^\s"'\x00,]{3,}''',
    '带认证的地址': rb'(?i)(?:socks5h?|https?)://[^/\s\x00:@]+:[^/\s\x00@]+@',
    '私钥': rb'-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----',
}
ipv4 = re.compile(rb'(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])')
ipv6 = re.compile(rb'(?<![\da-fA-F:])(?:[\da-fA-F]{0,4}:){2,7}[\da-fA-F]{0,4}(?![\da-fA-F:])')
ipv4_compatible = ipaddress.IPv6Network('::/96')
def public_ip(data):
    for pat in (ipv4, ipv6):
        for m in pat.finditer(data):
            try:
                ip = ipaddress.ip_address(m.group().decode('ascii'))
            except ValueError:
                continue
            # In ::/96, check the embedded IPv4 address (RFC 4291).
            # Short sequences in compressed icons can otherwise look public.
            if ip in ipv4_compatible:
                ip = ipaddress.IPv4Address(int(ip))
            if ip.is_global:
                return True
    return False

def contains(data, term):
    # Very short node names can be substrings of vendor IDs or machine instructions.
    for enc in ('utf-8', 'utf-16le'):
        value = term.encode(enc)
        if len(term) > 3 and value in data:
            return True
        if len(term) <= 3 and (b'\0' + value + b'\0' in data or
                re.search(rb'''(?:^|[\s"'=:/])''' + re.escape(value) + rb'''(?:$|[\s"',:/])''', data)):
            return True
    return False

roots = [Path(d) for d in ('Sources', 'scripts', 'Tests', 'Resources', 'assets', '.github')]
files = [Path('README.md'), Path('.gitignore'), Path('LICENSE')]
for root in roots:
    if not root.is_dir():
        sys.exit('缺少发布目录 ' + str(root))
    files.extend(p for p in root.rglob('*') if p.is_file() and p.name != '.DS_Store' and '__pycache__' not in p.parts)
failed = 0
for label, paths in [('源码、文档与资源', files), ('App', [p for p in bundle.rglob('*') if p.is_file()])]:
    bad = 0
    for file in sorted(paths):
        data = file.read_bytes()
        hits = [name for name, pat in rules.items() if re.search(pat, data)]
        if public_ip(data):
            hits.append('公网 IP')
        if any(contains(data, term) for term in terms):
            hits.append('本地词表')
        if hits:
            print(file, ' / '.join(hits))
            bad += 1
    print(f'{label} {len(paths)} 个文件，命中 {bad} 个')
    failed += bad
print(f'外部词表 {len(terms)} 项')
sys.exit(1 if failed else 0)
PY
