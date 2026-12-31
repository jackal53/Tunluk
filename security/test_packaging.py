"""Licence packaging, release gates and release-audit identity rules."""
import contextlib
import io
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import audit

REPO = Path(__file__).resolve().parents[1]
# Split so that this file does not trip the audit it tests.
AT = '@'
OWNER = '159707948+jackal53' + AT + 'users.noreply.github.com'
HELPER = '297073279+AeroCrafter' + AT + 'users.noreply.github.com'
CLAUDE = 'Co-Authored' + '-By: Claude Opus 5.5 <noreply' + AT + 'anthropic.com>'
PAIR = 'Co-authored' + '-by: AeroCrafter <' + HELPER + '>'
STRANGER = 'someone' + AT + 'example.invalid'
OLD_CREDIT = 'Made ' + 'by JK.'


def temporary(case):
    folder = tempfile.TemporaryDirectory()
    case.addCleanup(folder.cleanup)
    return Path(folder.name).resolve()


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.root = temporary(self)
        override = patch.object(audit, 'ROOT', self.root)
        override.start()
        self.addCleanup(override.stop)
        audit.git('init', '-q')
        (self.root / '.git/info/preflight-deny').write_bytes(b't:i:CanaryName\n')

    def commit(self, text, message='change', email=OWNER):
        (self.root / 'sample').write_text(text)
        audit.git('add', 'sample')
        audit.git('-c', 'user.name=AliK', '-c', 'user.email=' + email,
                  '-c', 'commit.gpgsign=false', 'commit', '-qm', message)

    def issues(self):
        review = audit.Review()
        with contextlib.redirect_stdout(io.StringIO()):
            review.sources()
        return dict(review.issues)

    def test_known_identities_pass(self):
        self.commit('one', 'change\n\n' + CLAUDE + '\n' + PAIR)
        self.commit('two', email=HELPER)
        self.assertEqual(self.issues(), {})

    def test_old_credit_passes_in_history_only(self):
        self.commit(OLD_CREDIT)
        self.commit('clean')
        self.assertEqual(self.issues(), {})
        self.commit(OLD_CREDIT)
        self.assertEqual(self.issues(), {('current', 'annotation'): 1})

    def test_current_private_email_key_and_identity_block(self):
        self.commit('clean')
        for text, rule in [(STRANGER, 'email'), (OWNER, 'email'), (CLAUDE, 'annotation'),
                           ('-----BEGIN ' + 'PRIVATE KEY-----', 'key')]:
            with self.subTest(rule=rule, text=text[:8]):
                (self.root / 'loose').write_text(text)
                self.assertEqual(self.issues().get(('current', rule)), 1)

    def test_unknown_commit_identities_block(self):
        self.commit('one', email=STRANGER)
        self.commit('two', 'change\n\n' + CLAUDE.replace('Opus 5.5', 'Someone'))
        self.commit('three', 'write to ' + OWNER)
        issues = self.issues()
        self.assertEqual(issues[('commit', 'email')], 3)
        self.assertEqual(issues[('commit', 'annotation')], 1)

    def test_private_words_still_apply_to_trailers(self):
        self.commit('one', 'change\n\nCanaryName\n' + CLAUDE)
        self.assertEqual(self.issues(), {('commit', 'private-1'): 1})

    def test_only_the_exact_readme_sentence_is_exempt(self):
        sentence = audit.README_CREDIT.decode()
        (self.root / 'README.md').write_text(sentence)
        self.commit('clean')
        self.assertEqual(self.issues(), {})
        for name, text in [('README.md', sentence.replace('graphic', 'web')),
                           ('README.md', sentence + ' Made ' + 'by someone.'),
                           ('NOTES.md', sentence)]:
            with self.subTest(name=name, text=text[-20:]):
                (self.root / 'README.md').write_text('clean')
                (self.root / name).write_text(text)
                self.assertEqual(self.issues().get(('current', 'annotation')), 1)
                (self.root / name).write_text('clean')

    def test_package_rejects_old_credit_and_missing_licence(self):
        review = audit.Review()
        (self.root / 'LICENSE').write_text('terms')
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('app', b'binary', OLD_CREDIT.encode() + b'\0')
        review.licence('app', self.root / 'absent')
        (self.root / 'copy').write_text('other terms')
        review.licence('dmg', self.root / 'copy')
        review.licence('image', self.root / 'LICENSE')
        self.assertEqual(dict(review.issues), {('app', 'annotation'): 1, ('app', 'license'): 1,
                                               ('dmg', 'license'): 1})


class ScriptTests(unittest.TestCase):
    """Runs the real scripts in a scratch tree with stand-ins for the build tools."""

    def setUp(self):
        self.root = temporary(self)
        for folder in ('scripts', 'bin', 'products', 'Resources/icon', 'Resources/intro'):
            (self.root / folder).mkdir(parents=True)
        for name in ('products/Tunluk', 'Resources/AppIcon.icns', 'Resources/icon/tunluk-icon.png',
                     'Resources/intro/intro.html', 'Resources/Info.plist', 'LICENSE'):
            (self.root / name).write_text(name)
        self.tool('swift', 'case "$*" in *--show-bin-path*) echo "%s";; *) echo built;; esac' % (self.root / 'products'))
        # Signing must see the licence, otherwise it is not covered by the seal.
        self.tool('codesign', '[ -f build/Tunluk.app/Contents/Resources/LICENSE ]')
        self.tool('pgrep', 'exit 1')
        self.tool('xattr', 'exit 0')
        self.sdk('27.3')

    def tool(self, name, body):
        path = self.root / 'bin' / name
        path.write_text('#!/bin/sh\n' + body + '\n')
        path.chmod(0o755)

    def sdk(self, version):
        # Only the default-SDK query that swift build itself uses is answered.
        self.tool('xcrun', '[ "$*" = --show-sdk-version ] && echo ' + version)

    def run_script(self, name, **extra):
        target = self.root / 'scripts' / name
        if not target.exists():
            shutil.copy(REPO / 'scripts' / name, target)
        env = {k: v for k, v in os.environ.items() if k != 'SIGN_ID'}
        env.update(PATH=str(self.root / 'bin') + os.pathsep + env['PATH'], **extra)
        return subprocess.run(['bash', str(target)], env=env, capture_output=True, text=True, timeout=60)

    def test_app_carries_licence_before_signing(self):
        result = self.run_script('build_app.sh', SIGN_ID='-')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / 'build/Tunluk.app/Contents/Resources/LICENSE').read_text(), 'LICENSE')

    def test_app_build_fails_without_licence(self):
        (self.root / 'LICENSE').unlink()
        result = self.run_script('build_app.sh', SIGN_ID='-')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('LICENSE is missing', result.stderr)

    def test_dmg_needs_an_explicit_signing_choice(self):
        (self.root / 'scripts/build_app.sh').write_text('touch built; exit 9\n')
        result = self.run_script('make_dmg.sh')
        self.assertEqual(result.returncode, 1)
        self.assertIn('Set SIGN_ID', result.stderr)
        self.assertFalse((self.root / 'built').exists())

    def test_release_gate_rejects_old_sdk(self):
        for version in ('27.2', '26.5'):
            self.sdk(version)
            result = self.run_script('preflight.sh')
            self.assertEqual(result.returncode, 1)
            self.assertIn('27.3 or newer is required (found %s)' % version, result.stderr)


    def test_release_gate_accepts_new_sdk(self):
        (self.root / 'security').mkdir()
        (self.root / 'security/audit.py').write_text('print("audit ran")')
        for version in ('27.3', '28.0'):
            self.sdk(version)
            result = self.run_script('preflight.sh')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn('audit ran', result.stdout)


class VersionTests(unittest.TestCase):
    def test_plist_matches_changelog(self):
        info = plistlib.loads((REPO / 'Resources/Info.plist').read_bytes())
        heading = '## %s (build %s)' % (info['CFBundleShortVersionString'], info['CFBundleVersion'])
        first = next(line for line in (REPO / 'CHANGELOG.md').read_text().splitlines() if line.startswith('## '))
        self.assertTrue(first.startswith(heading), first)


if __name__ == '__main__':
    unittest.main()
