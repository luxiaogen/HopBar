"""Exercise the release scripts only in disposable directories."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class Release(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir='/private/tmp')
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / 'project'
        self.home = Path(tmp.name) / 'home'
        self.apps = self.home / 'Applications'
        self.apps.mkdir(parents=True)
        self.env = dict(os.environ, HOME=str(self.home))
        self.env.pop('HOPBAR_PRIVATE_TERMS', None)
        for folder in ('Sources', 'Tests', 'scripts', 'Resources', 'assets', '.github/workflows'):
            (self.root / folder).mkdir(parents=True)
        for file in ('install.sh', 'check_privacy.sh'):
            shutil.copy(ROOT / 'scripts' / file, self.root / 'scripts')
        # Stop before any installation even if a path is erroneously accepted.
        build = self.root / 'scripts/build.sh'
        build.write_text('#!/bin/bash\nexit 77\n')
        build.chmod(0o755)

    def run_script(self, script, **kwargs):
        return subprocess.run([self.root / 'scripts' / script], env=dict(self.env, **kwargs),
                              capture_output=True, text=True, timeout=10)

    def test_unsafe_destinations(self):
        for dest in ('', '/', str(self.apps), str(self.apps / 'Other.app'), str(self.apps / 'VirNetCard.app'),
                     str(self.home / 'HopBar.app'), str(self.apps) + '/../Applications/HopBar.app'):
            with self.subTest(dest=dest):
                self.assertEqual(self.run_script('install.sh', DEST=dest).returncode, 2)
        self.assertEqual(self.run_script('install.sh', DEST=str(self.apps / 'HopBar.app')).returncode, 77)

    def test_bundle_identity(self):
        contents = ROOT / 'build/HopBar.app/Contents'
        info = plistlib.loads((contents / 'Info.plist').read_bytes())
        for key in ('CFBundleName', 'CFBundleDisplayName', 'CFBundleExecutable'):
            self.assertEqual(info[key], 'HopBar')
        self.assertEqual(info['CFBundleIdentifier'], 'com.luxiaogen.hopbar')
        self.assertTrue(os.access(contents / 'MacOS/HopBar', os.X_OK))

    def test_symlink_and_wrong_bundle(self):
        dest = self.apps / 'HopBar.app'
        dest.symlink_to(self.root)
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 2)
        dest.unlink()
        exe = dest / 'Contents/MacOS/HopBar'
        exe.parent.mkdir(parents=True)
        exe.write_text('sentinel')
        exe.chmod(0o755)
        (dest / 'Contents/Info.plist').write_text(
            '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>invalid.app</string></dict></plist>')
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 2)
        self.assertEqual(exe.read_text(), 'sentinel')

    def test_bundle_id_alone_cannot_authorize_replacement(self):
        dest = self.apps / 'HopBar.app'
        exe = dest / 'Contents/MacOS/HopBar'
        exe.mkdir(parents=True)
        info = dest / 'Contents/Info.plist'
        info.write_text('<plist version="1.0"><dict><key>CFBundleIdentifier</key>'
                        '<string>com.luxiaogen.hopbar</string></dict></plist>')
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 2)
        exe.rmdir()
        exe.symlink_to(self.root / 'scripts/build.sh')
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 2)
        exe.unlink()
        exe.write_text('sentinel')
        exe.chmod(0o755)
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 77)
        info.rename(self.home / 'outside.plist')
        info.symlink_to(self.home / 'outside.plist')
        self.assertEqual(self.run_script('install.sh', DEST=str(dest)).returncode, 2)

    def test_scan_fails_without_disclosing_values(self):
        (self.root / 'README.md').touch()
        (self.root / '.gitignore').touch()
        (self.root / 'LICENSE').touch()
        exe = self.root / 'build/HopBar.app/Contents/MacOS/HopBar'
        exe.parent.mkdir(parents=True)
        exe.write_bytes(b'\0binary\0')
        icon = self.root / 'Resources/AppIcon.icns'
        compressed = b'\x91' + b'::a' + b'\xff'
        icon.write_bytes(compressed)
        self.assertEqual(self.run_script('check_privacy.sh').returncode, 0)
        for address in (b'.'.join([b'8'] * 4), b'2600' + b'::1', b'::' + b'808:808'):
            with self.subTest(address=address):
                icon.write_bytes(compressed + b'\0' + address + b'\0')
                issue = self.run_script('check_privacy.sh')
                self.assertEqual(issue.returncode, 1)
                self.assertIn('公网 IP', issue.stdout)
                self.assertNotIn(address.decode(), issue.stdout + issue.stderr)
        icon.unlink()
        marker = 'generated-' + self.home.parent.name
        private = self.home / 'terms'
        private.write_text(marker)
        exe.write_bytes(b'\0' + marker.encode() + b'\0')
        issue = self.run_script('check_privacy.sh', HOPBAR_PRIVATE_TERMS=str(private))
        self.assertEqual(issue.returncode, 1)
        self.assertIn('本地词表', issue.stdout)
        self.assertNotIn(marker, issue.stdout + issue.stderr)
        (self.root / 'Sources/fixture').write_text('password' + ': ' + marker)
        issue = self.run_script('check_privacy.sh')
        self.assertEqual(issue.returncode, 1)
        self.assertIn('凭据字段', issue.stdout)
        self.assertNotIn(marker, issue.stdout + issue.stderr)
        (self.root / 'Sources/fixture').write_text('password' + ': "!@' + marker + '"')
        self.assertEqual(self.run_script('check_privacy.sh').returncode, 1)
