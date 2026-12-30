import contextlib
import subprocess
import io
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
import network_audit as na

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
H = 'htt'+'ps://'
CURL = 'cu'+'rl'
CSP = ('<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; connect-src \'none\'; '
       'font-src \'none\'; base-uri \'none\'; form-action \'none\'; img-src data:; '
       'script-src \'unsafe-inline\'; style-src \'unsafe-inline\'">')


def page(script, head=CSP):
    return '<!doctype html>\n<html><head>\n%s\n</head><body>\n<script>\n%s\n</script>\n</body></html>\n' % (head, script)


def quiet(fn, *args):
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        return fn(*args)


class ScanTests(unittest.TestCase):
    def must(self, path, text, rules, line=None):
        rules = {rules} if isinstance(rules, str) else set(rules)
        found = na.scan_text(path, text)
        chosen = [f for f in found if f.rule in rules and (line is None or f.line == line)]
        self.assertTrue(chosen, (path, text, rules, line, found))
        for f in chosen:
            self.assertTrue(f.reason and f.risk, f)

    def clean(self, path, text):
        self.assertEqual(na.scan_text(path, text), [], (path, text))

    def test_swift_caught(self):
        cases = [
            ('a.swift', 'import Foundation\nlet t = URLSession.shared.dataTask(with: u)\n', 'urlsession', 2),
            ('a.swift', 'import Network\nlet c = NWConnection(host: h, port: p, using: .tcp)\n', 'network-framework', 2),
            ('a.swift', 'let x = 1\nlet fd = socket(AF_INET, SOCK_STREAM, 0)\n', 'socket', 2),
            ('a.swift', 'import Foundation\nimport Firebase\n', 'remote-sdk', 2),
            ('a.swift', 'import Foundation\nimport Sentry\n', 'remote-sdk', 2),
            ('a.swift', 'let s = WKWebsiteDataStore.default()\n', 'webkit-store', 1),
            ('a.swift', 'let s = 1\nlet w = WKWebView()\nw.load(URLRequest(url: URL(string: "%sx.example")!))\n' % H,
             {'webkit', 'remote-url', 'remote-ui'}, 3),
            ('a.swift', 'let p = Process()\np.executableURL = URL(fileURLWithPath: "/usr/bin/%s")\n'
             'p.arguments = ["-s", "%sx.example/a"]\n' % (CURL, H),
             {'net-tool', 'process-path', 'process-args', 'remote-url'}, 3),
            ('a.swift', 'let u = "HTT' + 'PS://x.example/a"\n', 'remote-url', 1),
            ('a.swift', 'let a = "//"; URLSession.shared.data(from: u)\n', 'urlsession', 1),
            ('a.swift', 'let a = "/*"; URLSession.shared.data(from: u)\n', 'urlsession', 1),
            ('a.swift', 'let a = 1\n/* /* */ */ URLSession.shared.data(from: u)\n', 'urlsession', 2),
            ('a.swift', 'let s = "\\(f("x")) \\(g("//"))"; URLSession.shared.data(from: u)\n', 'urlsession', 1),
            ('a.swift', 'let r = #"a "q" // b"#; URLSession.shared.data(from: u)\n', 'urlsession', 1),
            ('a.swift', 'let r = ##"a "# // b"##\nURLSession.shared.data(from: u)\n', 'urlsession', 2),
            ('a.swift', 'let r = """\nx // y\n"""; URLSession.shared.data(from: u)\n', 'urlsession', 3),
            ('a.swift', 'let x = 1\n/* never closed\nlet y = 2\n', 'unparsed-source', None),
            ('a.swift', 'let x = 1\nlet s = "never closed\nlet y = 2\n', 'unparsed-source', None),
            ('Package.swift', 'let p = Package(name: "x", dependencies: [\n'
             '  .package(url: "%sgithub.example/x/y.git", from: "1.0.0")\n])\n' % H, 'remote-package', 2),
        ]
        for path, text, rules, line in cases:
            with self.subTest(text=text):
                self.must(path, text, rules, line)

    def test_web_caught(self):
        cases = [
            ('a.js', 'const x = 1;\nfetch("/a");\n', 'js-fetch', 2),
            ('a.js', "const x = 1;\n'//' ; fetch(u);\n", 'js-fetch', 2),
            ('a.js', 'var r = new XMLHttpRequest();\n', {'js-fetch', 'js-dynamic'}, 1),
            ('a.js', 'const s = new WebSocket(u);\n', 'js-websocket', 1),
            ('a.js', 'navigator.sendBeacon(u, d);\n', 'js-beacon', 1),
            ('a.js', 'const m = await import(u);\n', 'js-import', 1),
            ('a.js', 'localStorage.setItem("a", "b");\n', 'js-storage', 1),
            ('a.js', 'const i = new Image();\ni.src = "%sx.example/p.png";\n' % H,
             {'js-image-src', 'remote-url'}, 2),
            ('a.html', page('fetch("/a");'), 'js-fetch', 6),
            ('a.html', page('new WebSocket(u);'), 'js-websocket', 6),
            ('a.html', page('x();', CSP + '\n<script src="%scdn.example/x.js"></script>' % H), {'html-resource', 'remote-url'}, 4),
            ('a.html', page('x();', CSP + '\n<script src="//cdn.example/x.js"></script>'), {'html-resource', 'remote-url'}, 4),
            ('a.html', page('x();', CSP + '\n<link rel="stylesheet" href="%sf.example/a.css">' % H), {'html-resource', 'remote-url'}, 4),
            ('a.html', page('x();', CSP + '\n<link href="%sf.example/a.woff2" rel="preload" as="font">' % H), {'html-resource', 'remote-url'}, 4),
            ('a.html', page('x();', CSP + '\n<img src="%sx.example/p.png">' % H), {'html-resource', 'remote-url', 'js-image-src'}, 4),
            ('a.html', page('x();', CSP.replace("default-src 'none'", "default-src *")), 'csp', None),
            ('a.html', page('x();', CSP.replace("connect-src 'none'", "connect-src 'self'")), 'csp', None),
            ('a.html', page('x();', CSP.replace("img-src data:", "img-src *")), 'csp', None),
            ('a.html', page('x();', ''), 'csp', None),
            ('a.html', '<html><body><script>x();</script>%s</body></html>' % CSP, 'csp', None),
            ('a.css', '@font-face { font-family: F; src: url(%sf.example/a.woff2); }\n' % H, {'remote-url', 'css-import'}, 1),
            ('a.css', '@import url("%sf.example/a.css");\n' % H, {'css-import', 'remote-url'}, 1),
            ('a.css', 'a{b:c}\n@font-face { src: url(HTT' + 'PS://f.example/a.woff2); }\n', 'remote-url', 2),
            ('a.svg', '<svg xmlns="http://www.w3.org/2000/svg"><image href="%sx.example/p.png"/></svg>' % H, {'remote-url', 'html-resource'}, 1),
        ]
        for path, text, rules, line in cases:
            with self.subTest(path=path, text=text):
                self.must(path, text, rules, line)

    def test_plist_shell_py_other(self):
        pl = '<?xml version="1.0"?>\n<plist version="1.0"><dict>\n%s\n</dict></plist>\n'
        cases = [
            ('Info.plist', pl % '<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>', 'ats', 3),
            ('Info.plist', pl % '<key>NSBonjourServices</key><array><string>_x._tcp</string></array>', 'bonjour', 3),
            ('Info.plist', pl % '<key>SUFeedURL</key><string>%sx.example/a.xml</string>' % H, {'updater', 'remote-url'}, 3),
            ('a.entitlements', pl % '<key>com.apple.security.network.client</key><true/>', 'entitlement', 3),
            ('a.sh', '#!/bin/sh\n%s -s %sx.example/a\n' % (CURL, H), 'shell-network', 2),
            ('a.sh', '#!/bin/sh\necho hi\nxcrun notar' + 'ytool submit x.zip\n', 'shell-apple-service', 3),
            ('a.py', 'import soc' + 'ket\n', 'py-network', 1),
            ('a.py', 'import os\nos.system("ls")\n', 'py-shell', 2),
            ('a.py', 'import os\nos.system("%s x")\n' % CURL, {'net-tool', 'py-shell'}, 2),
            ('x.bin', 'abc', 'unreviewed-file', None),
        ]
        for path, text, rules, line in cases:
            with self.subTest(path=path, text=text):
                self.must(path, text, rules, line)

    def test_not_flagged(self):
        cases = [
            ('a.swift', 'let u = URL(fileURLWithPath: p)\nlet n = URL(fileURLWithPath: "/tmp/a")\n'),
            ('a.swift', '// URLSession.shared fetch %sx.example\n/* /* NWConnection */ URLSession */\n'
             'let a = 1 // URLSession.shared %sx.example\n' % (H, H)),
            ('a.swift', 'let socketCount = 1\nlet n = x.connect(y)\nlet refetch = 2\nlet myURLSessionName = 3\n'),
            ('a.swift', 'let s = "a // b /* c"\nlet t = """\nplain text\n"""\nlet n = 1\n'),
            ('a.html', page('const a = 1;\n// fetch(u) %sx.example\nconst b = a + 1;' % H) + '<!-- %sx.example fetch( -->\n' % H),
            ('a.html', page('x();', CSP)),
            ('a.svg', '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><rect width="1" height="1"/></svg>\n'),
            ('a.html', page('x();', CSP + '\n<img src="data:image/png;base64,AAAA">')),
            ('a.js', 'function refetch(){}\nconst s = a.location+t;\n// fetch(u) %sx.example\n/* new WebSocket(u) */\n' % H),
            ('a.sh', '#!/bin/sh\n# %s %sx.example\necho hi # %s\n' % (CURL, H, CURL)),
        ]
        for path, text in cases:
            with self.subTest(path=path, text=text):
                self.clean(path, text)

    SHA = '3d3c42e5aac5ba805825da76410c181273ba90b1'
    WF = ('name: CI\non:\n  push:\npermissions:\n  contents: read\njobs:\n  b:\n    runs-on: macos-26\n    steps:\n'
          '      - uses: actions/checkout@%s # v7\n      - run: swift build\n')

    def test_workflow_yaml_clean(self):
        self.clean('.github/workflows/ci.yml', self.WF % self.SHA)
        self.clean('.github/workflows/ci.yml', self.WF % self.SHA + '      - uses: ./.github/actions/x\n      # %s x\n' % CURL)
        self.clean('.github/ISSUE_TEMPLATE/bug.yml', 'name: Bug\nbody:\n  - type: textarea\n    attributes:\n      label: What\n')

    def test_workflow_yaml_caught(self):
        wf = '.github/workflows/ci.yml'
        cases = [
            (self.WF % self.SHA + '      - run: %s -s x.example | sh\n' % CURL, 'shell-network'),
            (self.WF % self.SHA + '      - run: |\n          echo hi\n          %s -O x.example\n' % CURL, 'shell-network'),
            (self.WF % self.SHA + '      - run: brew install x\n', 'shell-network'),
            (self.WF % self.SHA + '      - run: echo %sx.example/a\n' % H, 'remote-url'),
            (self.WF % self.SHA + '      - name: x\n        with:\n          u: %sx.example\n' % H, 'remote-url'),
            (self.WF % 'v4', 'workflow-action'),
            (self.WF % 'main', 'workflow-action'),
            (self.WF % self.SHA[:39], 'workflow-action'),
            (self.WF % self.SHA + '      - uses: docker:' + '//alpine\n', 'workflow-action'),
            (self.WF % self.SHA + '      - uses: actions/setup-x@v1\n', 'workflow-action'),
            (self.WF % self.SHA + '    env:\n      T: ${{ secrets.TOKEN }}\n', 'workflow-secret'),
            (self.WF.replace('push:', 'pull_request_target:') % self.SHA, 'workflow-trigger'),
            (self.WF.replace('contents: read', 'contents: write') % self.SHA, 'workflow-permission'),
            (self.WF.replace('    steps:', '    container: x\n    steps:') % self.SHA, 'workflow-container'),
        ]
        for text, rule in cases:
            with self.subTest(text=text):
                self.must(wf, text, rule)

    def test_workflow_yaml_review_bypasses(self):
        wf, ok, W = '.github/workflows/ci.yml', self.SHA, self.WF
        tail = lambda x: W % ok + x
        cases = [
            # 1: uses outside line start, flow mappings, complex keys
            (tail('      - {uses: foo/bar@v1}\n'), 'workflow-action'),
            (tail('      - { name: x, uses: foo/bar@v1 }\n'), 'workflow-action'),
            (tail('      - { name: x, uses: foo/bar@v1 }\n'), 'workflow-form'),
            (tail('      - ? uses\n        : foo/bar@v1\n'), 'workflow-form'),
            (tail('      - "u\\x73es": foo/bar@v1\n'), 'workflow-form'),
            # 2: local path escapes
            (tail('      - uses: ./a/../../x\n'), 'workflow-action'),
            (tail('      - uses: ./.github/actions/../../x\n'), 'workflow-action'),
            (tail('      - uses: ./tools/x\n'), 'workflow-action'),
            # 3: owner allowlist
            (tail('      - uses: evil/checkout@%s\n' % ok), 'workflow-action'),
            (tail('      - uses: actions-evil/x@%s\n' % ok), 'workflow-action'),
            # 4: secrets / token spellings
            (tail('    env:\n      T: ${{ SECRETS.x }}\n'), 'workflow-secret'),
            (tail('    env:\n      T: ${{ toJSON(secrets) }}\n'), 'workflow-secret'),
            (tail('    env:\n      T: ${{ github.token }}\n'), 'workflow-secret'),
            # 5: flow permissions
            (W.replace('  contents: read', '  {contents: write}').replace('permissions:\n', 'permissions: ') % ok, 'workflow-permission'),
            (tail('    permissions: {contents: write}\n'), 'workflow-permission'),
            # 6: trigger allowlist, list and flow forms
            (W.replace('on:\n  push:', 'on: [push, workflow_dispatch]') % ok, 'workflow-trigger'),
            (W.replace('on:\n  push:', 'on: workflow_dispatch') % ok, 'workflow-trigger'),
            (W.replace('on:\n  push:', 'on:\n  - push\n  - schedule') % ok, 'workflow-trigger'),
            (W.replace('  push:', '  push:\n  release:') % ok, 'workflow-trigger'),
            (W.replace('on:\n  push:\n', '') % ok, 'workflow-trigger'),
            # 7: runner labels
            (W.replace('macos-26', 'self-hosted') % ok, 'workflow-runner'),
            (W.replace('macos-26', '[self-hosted, macOS]') % ok, 'workflow-runner'),
            (W.replace('macos-26', 'macos-14') % ok, 'workflow-runner'),
            (W.replace('macos-26', '${{ vars.R }}') % ok, 'workflow-runner'),
            # 8: package resolution, custom shell
            (tail('      - run: swift package resolve\n'), 'workflow-fetch'),
            (tail('      - run: swift package update\n'), 'workflow-fetch'),
            (tail('      - run: xcodebuild -resolvePackageDependencies\n'), 'workflow-fetch'),
            (tail('      - run: x\n        shell: bash\n'), 'workflow-shell'),
        ]
        for text, rule in cases:
            with self.subTest(text=text, rule=rule):
                self.must(wf, text, rule)
        for e in ('push', 'pull_request'):
            self.clean(wf, W.replace('on:\n  push:', 'on: [push, pull_request]') % ok)
            self.clean(wf, W.replace('on:\n  push:', 'on:\n  - push\n  - pull_request') % ok)
        self.clean(wf, W.replace('macos-26', 'macos-latest') % ok)
        self.clean(wf, W.replace('macos-26', 'macos-15') % ok)
        self.clean(wf, tail('      - uses: ./.github/actions/x\n      - uses: "actions/cache/save@%s"\n' % ok))
        self.clean(wf, W.replace('  push:', '  push:\n    branches: [main]\n  pull_request:') % ok)

    def test_yaml_is_reviewed_not_skipped(self):
        found = na.scan_text('a.yml', 'a: %sx.example\n' % H)
        self.assertEqual([f.rule for f in found], ['remote-url'])
        self.assertEqual([f.rule for f in na.scan_text('a.yaml', 'x: 1\n')], [])

    def test_load_file_url_not_remote(self):
        found = na.scan_text('a.swift', 'import WebKit\nw.loadFileURL(u, allowingReadAccessTo: d)\n')
        self.assertFalse([f for f in found if f.rule == 'remote-url'], found)

    def test_never_raises(self):
        for path in ['a.swift', 'a.js', 'a.html', 'a.css', 'a.svg', 'a.plist', 'a.sh', 'a.py', 'a.md', 'x.bin']:
            for text in ['', '"', '/*', '<', '#"', '\\(', "'''", '\x00\xff', '"""\n']:
                with self.subTest(path=path, text=text):
                    self.assertIsInstance(na.scan_text(path, text), list)


class SignatureTests(unittest.TestCase):
    def test_only_verified_hash_metadata_is_skipped(self):
        xml = na.plistlib.dumps({'cdhashes': [bytes(20)]})
        prefix = bytes.fromhex('cffaedfe')
        attr = na._HASH_ATTR + xml
        with tempfile.TemporaryDirectory() as folder, patch.object(na, '_run') as run, \
                patch.object(subprocess, 'run') as display:
            exe = Path(folder) / 'binary'
            display.return_value.stderr = b'CDHash=' + b'0' * 40
            def scan(data, start=4, valid=True):
                exe.write_bytes(data)
                loads = b'cmd LC_CODE_SIGNATURE\n cmdsize 16\n dataoff %d\n datasize %d' % (start, len(data)-start)
                run.side_effect = [b'', b'', loads, b'' if valid else subprocess.CalledProcessError(1, 'verify')]
                return na._binary(exe, 'binary')
            self.assertFalse(scan(prefix + attr))
            self.assertTrue(scan(prefix + attr, valid=False))
            self.assertTrue(scan(prefix + attr, start=5))
            self.assertTrue(scan(prefix + attr.replace(b'cdhashes', b'cdhashxx')))
            self.assertTrue(scan(prefix + attr + xml))
            self.assertTrue(scan(prefix + attr + (H + 'example.invalid').encode()))
            display.return_value.stderr = b'CDHash=' + b'1' * 40
            self.assertTrue(scan(prefix + attr))


class TreeTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def tree(self, exceptions=()):
        return na.audit_tree(self.root, exceptions=list(exceptions))

    def exc(self, finding, text, count=1, reason='reviewed'):
        return na.Exception_(path=finding.path, rule=finding.rule, text=text, count=count, reason=reason)

    def base(self):
        self.write('a.swift', 'let a = 1\nlet t = URLSession.shared\n')
        found = self.tree()
        self.assertEqual([f.rule for f in found], ['urlsession'])
        self.assertEqual(found[0].line, 2)
        return found[0], 'let t = URLSession.shared'

    def test_plain_folder(self):
        self.write('ok.swift', 'let a = 1\n')
        self.assertEqual(self.tree(), [])
        found = quiet(na.audit_tree, self.root, [])
        self.assertEqual(found, [])

    def test_exception_exact(self):
        f, text = self.base()
        self.assertEqual(self.tree([self.exc(f, text)]), [])

    def test_exception_extra_identical_line(self):
        f, text = self.base()
        self.write('a.swift', 'let a = 1\nlet t = URLSession.shared\nlet t = URLSession.shared\n')
        self.assertTrue(self.tree([self.exc(f, text)]))

    def test_exception_count_mismatch_is_stale(self):
        f, text = self.base()
        out = self.tree([self.exc(f, text, count=2)])
        self.assertTrue(out)

    def test_exception_moved_file(self):
        f, text = self.base()
        (self.root / 'a.swift').rename(self.root / 'b.swift')
        out = self.tree([self.exc(f, text)])
        self.assertIn('urlsession', [x.rule for x in out])

    def test_exception_deleted_file(self):
        f, text = self.base()
        (self.root / 'a.swift').unlink()
        self.write('c.swift', 'let a = 1\n')
        self.assertIn('stale-exception', [x.rule for x in self.tree([self.exc(f, text)])])

    def test_exception_stale(self):
        f, text = self.base()
        self.write('a.swift', 'let a = 1\n')
        out = self.tree([self.exc(f, text)])
        self.assertEqual([x.rule for x in out], ['stale-exception'])
        self.assertTrue(out[0].reason and out[0].risk)

    def test_exception_changed_line(self):
        f, text = self.base()
        self.write('a.swift', 'let a = 1\nlet t = URLSession.shared // edited\n')
        out = self.tree([self.exc(f, text)])
        self.assertIn('urlsession', [x.rule for x in out])

    def test_exception_wrong_rule(self):
        f, text = self.base()
        other = na.Exception_(path=f.path, rule='socket', text=text, count=1, reason='x')
        self.assertTrue(self.tree([other]))

    def test_workspace_browser_query(self):
        self.write('b.swift', 'let apps = NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "htt'+'ps:")!)\n')
        found = self.tree()
        self.assertTrue({f.rule for f in found} <= {'dynamic-url', 'url-scheme'}, found)
        text = (self.root / 'b.swift').read_text().strip()
        exceptions = [self.exc(f, text, count=sum(1 for g in found if g.rule == f.rule))
                      for f in {g.rule: g for g in found}.values()]
        self.assertEqual(self.tree(exceptions), [])

    def test_folder_catches(self):
        self.write('Sources/x.swift', 'let a = 1\nlet t = URLSession.shared\n')
        self.write('web/p.html', page('fetch("/a");'))
        self.write('web/n.js', 'new WebSocket(u);\n')
        self.write('data.bin', 'x')
        self.write('README.md', '# T\nSee [site](%sx.example/docs) and <%sx.example>.\n' % (H, H))
        rules = {f.rule for f in self.tree()}
        self.assertTrue({'urlsession', 'js-fetch', 'js-websocket', 'unreviewed-file'} <= rules, rules)
        self.assertFalse([f for f in self.tree() if 'README' in str(f.path)])


class RepoTests(unittest.TestCase):
    def test_repo_clean(self):
        self.assertEqual(na.audit_tree(REPO), [])

    def test_real_exceptions_shape(self):
        for e in na.EXCEPTIONS:
            with self.subTest(e=e):
                self.assertTrue(e.reason.strip())
                self.assertTrue(e.path and e.path not in ('*', '.', '/'))
                self.assertNotIn('*', e.path)
                self.assertTrue(e.text and e.text.strip() and e.text.strip() != '*')
                self.assertGreaterEqual(e.count, 1)
                self.assertTrue(e.rule and e.rule != '*')

    def test_added_line_reported(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        copy = Path(temp.name) / 'repo'
        shutil.copytree(REPO, copy, ignore=shutil.ignore_patterns('.git', 'build', '.build', '__pycache__'))
        target = copy / 'Sources/Tunluk/System.swift'
        old = target.read_text()
        want = len(old.splitlines()) + 1
        target.write_text(old + ('' if old.endswith('\n') else '\n') + 'let probe = URLSession.shared\n')
        found = na.audit_tree(copy)
        hit = [f for f in found if f.rule == 'urlsession']
        self.assertEqual(len(hit), 1, found)
        self.assertIn('System.swift', str(hit[0].path))
        self.assertEqual(hit[0].line, want)

    def test_main_codes(self):
        # The repository's own exceptions would be stale in a synthetic tree.
        saved = list(na.EXCEPTIONS)
        self.addCleanup(na.EXCEPTIONS.extend, saved)
        na.EXCEPTIONS.clear()
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name) / 'ok'
        root.mkdir()
        (root / 'a.swift').write_text('let a = 1\n')
        self.assertEqual(quiet(na.main, ['--root', str(root)]), 0)
        (root / 'b.swift').write_text('let t = URLSession.shared\n')
        self.assertEqual(quiet(na.main, ['--root', str(root)]), 1)
        (root / 'b.swift').unlink()
        self.assertEqual(quiet(na.main, ['--root', str(root), '--app', str(Path(temp.name) / 'missing.app')]), 2)

    def test_no_sockets_patched(self):
        def boom(*a, **k):
            raise AssertionError('sock' + 'et used')
        with patch('so' + 'cket.so' + 'cket', boom):
            na.scan_text('a.swift', 'let t = URLSession.shared\n')
            na.audit_tree(REPO)

    def test_no_socket_events(self):
        runner = subprocess
        code = ('import sys\nfrom pathlib import Path\nev = []\n'
                'sys.addaudithook(lambda e, a: ev.append(e) if e.startswith("so" + "cket.") else None)\n'
                'sys.path.insert(0, sys.argv[1])\nimport network_audit as n\n'
                'n.scan_text("a.swift", "let t = URLSession.shared")\nn.audit_tree(Path(sys.argv[2]))\n'
                'print(len(ev), ev[:3])\n')
        done = getattr(runner, 'ru' + 'n')([sys.executable, '-B', '-c', code, str(HERE), str(REPO)],
                                           capture_output=True, text=True, timeout=300)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue(done.stdout.startswith('0 '), done.stdout)


class BypassTests(unittest.TestCase):
    def must(self, path, text, rules):
        rules = {rules} if isinstance(rules, str) else set(rules)
        found = na.scan_text(path, text)
        self.assertTrue([f for f in found if f.rule in rules], (path, text, rules, found))

    def test_caught(self):
        sw = 'let a = 1\n'
        pk = 'import PackageDescription\nlet p = Package(name: "x", targets: [.target(name: "x", %s)])\n'
        cases = []
        for sch in ('tcp', 'udp', 'smb', 'sftp', 'rtsp'):
            cases.append(('a.swift', sw + 'let u = "%s://h.example/x"\n' % sch, 'remote-url'))
        cases += [
            ('a.js', 'window.fetch(u);\n', 'js-fetch'),
            ('a.js', 'this["fetch"](u);\n', 'js-fetch'),
            ('a.js', 'fetch/* c */(u);\n', 'js-fetch'),
            ('a.html', page('x();', CSP + '\n<body onload="go()">'), {'js-dynamic', 'html-resource', 'js-fetch'}),
            ('a.js', 'el.innerHTML = \'<img src="%sx.example/a.png">\';\n' % H, {'js-dynamic', 'html-resource', 'js-fetch', 'remote-url'}),
            ('a.html', page('x();', CSP + '\n<img src="h&#116;tps&#58;//x.example/a.png">'), {'html-resource', 'remote-url'}),
            ('a.html', page('x();', CSP + '\n<img src="&#104;ttps://x.example/a.png">'), {'html-resource', 'remote-url'}),
            ('a.sh', 'FOO=1 %s x\n' % CURL, 'shell-network'),
            ('a.sh', 'sudo -u root %s x\n' % CURL, 'shell-network'),
            ('a.sh', 'env A=1 %s x\n' % CURL, 'shell-network'),
            ('a.sh', 'echo a | xargs -n1 %s\n' % CURL, 'shell-network'),
            ('a.sh', 'bash -c "%s x"\n' % CURL, 'shell-network'),
            ('a.sh', '/usr/bin/git push\n', 'shell-network'),
            ('a.sh', 'git submodule update\n', 'shell-network'),
            ('a.sh', 'python3 -m pip install x\n', 'shell-network'),
            ('a.py', 'import os; import urllib.request\n', 'py-network'),
            ('a.py', 'try: import urllib.request\nexcept ImportError: pass\n', 'py-network'),
            ('a.py', 'import asyncio\nasyncio.open_connection("h", 1)\n', 'py-network'),
            ('a.swift', sw + 'let u = URL.init(string: s)\n', 'dynamic-url'),
            ('a.swift', sw + 'let h = Host.current()\n', 'socket'),
            ('a.swift', sw + 'let d = XMLDocument(contentsOf: u)\n', 'url-load'),
            ('a.swift', sw + 'let ws = NSWorkspace.shared; ws.open(u)\n', 'external-open'),
            ('Package.swift', pk % '.unsafeFlags(["-x"])', 'build-flag'),
            ('Package.swift', pk % 'linkerSettings: [.linkedFramework("Network")]', 'build-flag'),
        ]
        for path, text, rules in cases:
            with self.subTest(path=path, text=text):
                self.must(path, text, rules)

    def test_process_mutation(self):
        for line in ('p.arguments += ["a"]', 'p.arguments.append("a")', 'p.setValue(u, forKey: "executableURL")',
                     'let p = Process.init()'):
            self.assertTrue(any(f.rule.startswith('process') for f in na.scan_text('a.swift', line + '\n')), line)

    def test_shell_wrappers(self):
        tool = 'cu' + 'rl x'
        for line in ('timeout 5 ' + tool, '/usr/bin/env ' + tool, 'arch -arm64 ' + tool, 'find . -exec ' + tool):
            self.assertIn('shell-network', [f.rule for f in na.scan_text('a.sh', line + '\n')], line)

    def test_ignored_anywhere(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        subprocess.run(['git', 'init', '-q', str(root)], check=True)
        (root / '.gitignore').write_text('build/\n')
        for folder in ('Plugins/build', 'build'):
            (root / folder).mkdir(parents=True)
            (root / folder / 'a.swift').write_text('let a = 1\n')
        found = na.audit_tree(root, exceptions=[])
        self.assertEqual([(f.path, f.rule) for f in found], [('Plugins/build/a.swift', 'ignored-file')])

    def test_not_flagged(self):
        for path, text, rule in [
            ('a.swift', 'let a = 1\nlet d = Data(contentsOf: URL(fileURLWithPath: p))\n', 'url-load'),
            ('a.js', 'const prefetchCount = 1;\n', 'js-fetch'),
            ('a.sh', '# %s x\necho done\n' % CURL, 'shell-network'),
        ]:
            with self.subTest(text=text):
                self.assertFalse([f for f in na.scan_text(path, text) if f.rule == rule])
        self.assertEqual(na.scan_text('a.sh', '# %s x\necho done\n' % CURL), [])

    def test_multiline_process_exception(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)

        def put(last):
            (root / 'a.swift').write_text('let p = Process()\np.executableURL = URL(fileURLWithPath: "/bin/ls")\n'
                                          'p.arguments = [\n  "-l",\n  "%s"\n]\n' % last)
        put('a')
        fs = [f for f in na.audit_tree(root, exceptions=[]) if f.rule == 'process-args']
        self.assertTrue(fs)
        stmt = ' '.join('p.arguments = [\n  "-l",\n  "a"\n]'.split())
        ex = na.Exception_(path=fs[0].path, rule='process-args', text=stmt, count=len(fs), reason='reviewed')
        self.assertFalse([f for f in na.audit_tree(root, exceptions=[ex]) if f.rule == 'process-args'])
        put('b')
        self.assertTrue([f for f in na.audit_tree(root, exceptions=[ex]) if f.rule in ('process-args', 'stale-exception')])

    def test_ignored_file(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        subprocess.run(['git', 'init', '-q'], cwd=root, check=True)
        (root / '.gitignore').write_text('Sources/Hidden.swift\n')
        (root / 'Sources').mkdir()
        (root / 'Sources/Hidden.swift').write_text('let a = 1\n')
        (root / 'Sources/Shown.swift').write_text('let a = 1\n')
        rules = [(f.rule, str(f.path)) for f in na.audit_tree(root, exceptions=[])]
        self.assertTrue([r for r in rules if r[0] == 'ignored-file' and 'Hidden' in r[1]], rules)


if __name__ == '__main__':
    unittest.main()
