"""Local release review. Findings and missing coverage both block release."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from collections import Counter
import network_audit

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, stderr=subprocess.PIPE)


def git(*args):
    return run('git', '--no-replace-objects', *args)


def rules(path=None):
    if path is None:
        path = ROOT / os.fsdecode(git('rev-parse', '--git-common-dir').rstrip()) / 'info/preflight-deny'
    result = []
    for line in path.read_bytes().splitlines():
        if not line.strip():
            continue
        raw = line.removeprefix(b't:')
        pat = raw.removeprefix(b'i:')
        if not pat or b'[:' in pat:
            raise ValueError()
        result.append((raw != line, re.compile(pat, re.I if pat != raw else 0)))
    if not result:
        raise ValueError()
    return result


CHECKS = {
    'home': rb'/(?:Users|home)/(?!Shared\b)[^/\s\0"\'()\[\]]+',
    'email': rb'[\w.+-]+@[\w.-]+\.[a-z]{2,}',
    'key': rb'-----BEGIN (?:[A-Z]+ )?PRIVATE KEY-----|gh[pousr]_[A-Za-z0-9]{36}',
    'annotation': rb'easter[ _-]?egg|signed[ ]by |made[ ]by |co-authored-by[:]|for the[ ]curious|gizli[ ]mesaj',
    'invisible': '\u200b|\u202e|\u2066|\u2067|\u2068'.encode(),
    'metadata': rb'GPS[L]atitude|GPS[L]ongitude|dc[:]creator|photoshop[:]AuthorsPosition',
}
# Deliberate credits. Only these exact texts are exempt, from the annotation and email rules.
CREDITS = re.compile(rb'Made[ ]by AliK(?=[.",\\\x00])', re.I)
# Retired credits survive only in Git history; current files and packages must not carry them.
OLD_CREDITS = re.compile(rb'Made[ ]by JK(?=[.",\\\x00])|Signed[ ]by JK(?= )|For the[ ]curious minds who look(?= )'
                         rb'|this little Easter[ ]egg(?= )|Made[ ]by Ali[ ]K[.](?=")|made[ ]by a graphic designer(?=,)', re.I)
# Exact public identities, exempt only as commit author, committer or co-author lines.
NOREPLY = (rb'(?:159707948[+]jackal53@users[.]noreply[.]github[.]com'
           rb'|297073279[+]AeroCrafter@users[.]noreply[.]github[.]com)')
IDENTITY = re.compile(rb'^((?:author|committer) [^<>\n]*<)(' + NOREPLY + rb')(?=> \d+ [+-]\d{4}$)', re.M)
TRAILER = re.compile(rb'^Co-Authored-By[:] (?:Claude (?:Opus 5[.][56]|Sonnet 5[.][56]) <noreply@anthropic[.]com>'
                     rb'|AeroCrafter <297073279[+]AeroCrafter@users[.]noreply[.]github[.]com>)$', re.I | re.M)
# The owner's README wording, exempt only as this exact sentence in that file.
README_CREDIT = (b'Tunluk was made ' b'by a graphic designer, working with Claude, who wanted every window '
                 b'to land exactly where it was meant to.')


def commit_payload(data):
    head, gap, message = data.partition(b'\n\n')
    head = IDENTITY.sub(lambda m: m[1] + b' ' * len(m[2]), head)
    return TRAILER.sub(lambda m: b' ' * len(m[0]), head + gap + message)


CHECKS = {name: re.compile(pattern, re.I) for name, pattern in CHECKS.items()}


class Review:
    def __init__(self, deny=None):
        self.rules = rules(deny)
        self.counts = Counter()
        self.issues = Counter()

    def scan(self, scope, label, data):
        self.counts[scope] += 1
        # Finder metadata and UTF-16 text hide ASCII behind zero bytes.
        if label.endswith(b'.DS_Store') or data[:2] in (b'\xff\xfe', b'\xfe\xff'):
            data = data.replace(b'\0', b'')
        binary = b'\0' in data
        token = hashlib.sha256(label).hexdigest()[:10]
        patterns = list(CHECKS.items())
        for i, (text_only, pattern) in enumerate(self.rules):
            if not (binary and text_only):
                patterns.append(('private-%d' % (i+1), pattern))
        for name, pattern in patterns:
            if binary and name == 'invisible':
                continue
            payload = data
            if name in ('annotation', 'email'):
                if scope == 'commit':
                    payload = commit_payload(payload)
                blank = lambda m: b' ' * len(m.group())
                payload = CREDITS.sub(blank, payload)
                if scope == 'current' and label == b'README.md':
                    payload = payload.replace(README_CREDIT, b' ' * len(README_CREDIT))
                if scope in ('history', 'commit'):
                    payload = OLD_CREDITS.sub(blank, payload)
            # Retina asset name embedded by tiffutil. Keep all other matches.
            if name == 'email':
                payload = re.sub(rb'(?<![\w.+-])background@2x[.]png(?![\w.-])', b' '*17, payload)
            match = pattern.search(payload)
            if match:
                self.issues[scope, name] += 1
                if self.issues[scope, name] <= 3:
                    line = '-' if binary else data.count(b'\n', 0, match.start()) + 1
                    print('REVIEW', scope, name, token, line)

    def file(self, scope, base, name):
        self.scan(scope+'-path', name, name)
        path = base / os.fsdecode(name)
        if path.is_symlink():
            target = os.readlink(path)
            self.scan(scope+'-link', name, os.fsencode(target))
            if not (scope == 'dmg' and target == '/Applications'):
                self.issues[scope, 'link'] += 1
            return
        if not path.is_file():
            raise ValueError()
        self.scan(scope, name, path.read_bytes())
        if scope in ('app', 'dmg', 'image'):
            self.attributes(scope+'-xattr', name, path)

    def attributes(self, scope, label, path):
        # Raw values: the xattr -l hex dump splits strings across lines.
        for key in run('xattr', path).splitlines():
            self.scan(scope, label, key + b'=' + bytes.fromhex(run('xattr', '-px', os.fsdecode(key), path).decode()))

    def network(self, scope, findings):
        for item in findings:
            self.issues[scope, 'network-'+item.rule] += 1
            print('NETWORK', scope, item.risk, '%s:%s' % (item.path, item.line), item.rule, '-', item.reason)

    def sources(self):
        if Path(os.fsdecode(git('rev-parse', '--show-toplevel').rstrip())).resolve() != ROOT.resolve():
            raise ValueError()
        if git('rev-parse', '--is-shallow-repository').strip() != b'false':
            raise ValueError()
        for name in git('ls-files', '-z', '--cached', '--others', '--exclude-standard').split(b'\0')[:-1]:
            self.file('current', ROOT, name)
        names, seen = set(), set()
        for commit in git('rev-list', 'HEAD').splitlines():
            self.scan('commit', commit, git('cat-file', 'commit', commit))
            for item in git('ls-tree', '-rz', commit).split(b'\0')[:-1]:
                meta, name = item.split(b'\t', 1)
                _, kind, oid = meta.split()
                if kind != b'blob':
                    raise ValueError()
                if name not in names:
                    self.scan('history-path', name, name)
                    names.add(name)
                if oid not in seen:
                    self.scan('history', oid, git('cat-file', 'blob', oid))
                    seen.add(oid)

    def tree(self, scope, base):
        if base.is_symlink() or not base.is_dir():
            raise ValueError()
        def visit(folder):
            relative = os.fsencode(folder.relative_to(base))
            self.attributes(scope+'-dir-xattr', relative, folder)
            self.scan(scope+'-dir-path', relative, relative)
            for path in folder.iterdir():
                name = os.fsencode(path.relative_to(base))
                if path.is_symlink() or not path.is_dir():
                    self.file(scope, base, name)
                else:
                    visit(path)
        visit(base)
        if not self.counts[scope]:
            raise ValueError()

    @staticmethod
    def manifest(base):
        if base.is_symlink() or not base.is_dir():
            raise ValueError()
        files = {}
        def visit(folder):
            for path in folder.iterdir():
                if path.is_symlink() or not (path.is_dir() or path.is_file()):
                    raise ValueError()
                if path.is_dir():
                    visit(path)
                else:
                    files[path.relative_to(base)] = hashlib.sha256(path.read_bytes()).digest()
        visit(base)
        if not files:
            raise ValueError()
        return files

    def distribution(self, app, scope):
        info = subprocess.run(['codesign', '-dvvv', app], capture_output=True, check=True).stderr
        if b'Authority=Developer ID Application:' not in info:
            self.issues[scope, 'developer-id'] += 1
        if not re.search(rb'flags=0x[0-9a-f]+\([^)]*runtime', info):
            self.issues[scope, 'runtime'] += 1
        try:
            run('spctl', '--assess', '--type', 'execute', app)
        except subprocess.CalledProcessError:
            self.issues[scope, 'gatekeeper'] += 1

    def licence(self, scope, path):
        source = ROOT / 'LICENSE'
        if (path.is_symlink() or not path.is_file() or not source.is_file()
                or path.read_bytes() != source.read_bytes()):
            self.issues[scope, 'license'] += 1

    def artifacts(self, app, dmg, public=False):
        self.tree('app', app)
        self.licence('app', app / 'Contents/Resources/LICENSE')
        try:
            run('codesign', '--verify', '--deep', '--strict', app)
        except subprocess.CalledProcessError:
            self.issues['app', 'signature'] += 1
        self.secrets(app)
        self.network('app', network_audit.audit_app(app))
        if public:
            self.distribution(app, 'app')
        if dmg:
            if dmg.is_symlink():
                raise ValueError()
            self.file('image', dmg.parent, os.fsencode(dmg.name))
            # Never recursively delete a mount point on detach failure.
            mount = Path(tempfile.mkdtemp())
            try:
                run('hdiutil', 'attach', '-readonly', '-nobrowse', '-mountpoint', mount, dmg)
                try:
                    expected = {app.name, 'Applications', '.background', '.DS_Store', '.fseventsd', '.Trashes'}
                    link = mount / 'Applications'
                    bg = mount / '.background'
                    if (any(p.name not in expected for p in mount.iterdir())
                            or not link.is_symlink() or os.readlink(link) != '/Applications'
                            or bg.is_symlink() or not bg.is_dir()
                            or {p.name for p in bg.iterdir()} != {'background.tiff'}
                            or not (bg / 'background.tiff').is_file()
                            or (bg / 'background.tiff').is_symlink()
                            or any(p.suffix.lower() == '.app' and p != mount / app.name
                                   for p in mount.rglob('*'))):
                        self.issues['dmg', 'unexpected-layout'] += 1
                    self.licence('dmg', mount / app.name / 'Contents/Resources/LICENSE')
                    self.tree('dmg', mount)
                    self.secrets(mount)
                    self.network('dmg', network_audit.audit_app(mount / app.name))
                    if self.manifest(app) != self.manifest(mount / app.name):
                        self.issues['dmg', 'contents-mismatch'] += 1
                    if public:
                        self.distribution(mount / app.name, 'dmg')
                    run('codesign', '--verify', '--deep', '--strict', mount / app.name)
                finally:
                    run('hdiutil', 'detach', mount)
            finally:
                mount.rmdir()
        else:
            print('SKIP DMG (app-only scope)')

    def secrets(self, target=None):
        tool = shutil.which('gitleaks')
        if not tool:
            print('INCOMPLETE gitleaks unavailable')
            self.issues['coverage', 'gitleaks'] += 1
            return
        for args in ([('git', '--log-opts=HEAD'), ('dir',)] if target is None else [('dir',)]):
            result = subprocess.run([tool, *args, '--redact', '--exit-code=42', target or '.'],
                                    cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if result.returncode == 42:
                self.issues['gitleaks', args[0]] += 1
            elif result.returncode:
                raise ValueError()
            else:
                print('PASS gitleaks', args[0])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', type=Path, default=ROOT / 'build/Tunluk.app')
    parser.add_argument('--dmg', type=Path)
    parser.add_argument('--package-only', action='store_true', help='Exclude Git and source review, enforce distribution checks')
    parser.add_argument('--public', action='store_true', help='Require Developer ID, hardened runtime and Gatekeeper')
    parser.add_argument('--deny', type=Path, help='External private rule file for package-only review')
    args = parser.parse_args()
    if args.deny and not args.package_only:
        parser.error('--deny requires --package-only')
    stage = 'rules'
    try:
        review = Review(args.deny)
        if not args.package_only:
            stage = 'sources'
            review.sources()
            stage = 'network'
            review.network('current', network_audit.audit_tree(ROOT))
            stage = 'gitleaks'
            review.secrets()
        else:
            print('PACKAGE ONLY: sources and history excluded')
        stage = 'artifacts'
        review.artifacts(args.app.absolute(), args.dmg.absolute() if args.dmg else None, args.public or args.package_only)
        print('SCANNED', dict(review.counts))
        for key, count in sorted(review.issues.items()):
            print('BLOCK', *key, count)
        if review.issues:
            return 1
        print('PASS automated checks only')
        return 0
    except Exception as error:
        print('INCOMPLETE', stage, type(error).__name__)
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
