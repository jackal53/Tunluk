import contextlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import audit


class ReviewTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        override = patch.object(audit, 'ROOT', self.root)
        override.start()
        self.addCleanup(override.stop)
        audit.git('init', '-q')
        self.rules = self.root / '.git/info/preflight-deny'
        self.rules.write_bytes(b't:i:CanaryName\n')

    def test_history(self):
        path = self.root / 'sample'
        for text in ['canaryname', 'clean']:
            path.write_text(text)
            audit.git('add', 'sample')
            audit.git('-c', 'user.name=Sample', '-c', 'user.email=sample@'+'example.invalid',
                      'commit', '-qm', text)
        review = audit.Review()
        with contextlib.redirect_stdout(io.StringIO()) as out:
            review.sources()
        self.assertNotIn('canaryname', out.getvalue().lower())
        self.assertEqual(review.issues['history', 'private-1'], 1)
        self.assertEqual(review.issues['commit', 'private-1'], 1)
        self.assertEqual(review.issues['current', 'private-1'], 0)

    def test_missing(self):
        self.rules.unlink()
        with self.assertRaises(FileNotFoundError):
            audit.Review()

    def test_annotation(self):
        review = audit.Review()
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('sample', b'file', b'// Easter '+b'egg')
        self.assertEqual(review.issues['sample', 'annotation'], 1)


    def test_package(self):
        review = audit.Review(self.rules)
        review.scan('app', b'file', b'Made '+b'by AliK.\0'+bytes.fromhex('e2808b'))
        self.assertFalse(review.issues)
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('app', b'file', b'Made '+b'by AliK.\0Easter '+b'egg')
        self.assertEqual(review.issues['app', 'annotation'], 1)

    def test_credits(self):
        review = audit.Review(self.rules)
        credit = b'Co-Authored'+b'-By: Claude Sonnet 5.5 <noreply'+b'@anthropic.com>'
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('history', b'file', b'// Signed '+b'by JK       |')
            self.assertFalse(review.issues)
            review.scan('commit', b'a', credit)
            self.assertEqual(review.issues['commit', 'annotation'], 0)
            review.scan('commit', b'b', credit.replace(b'Claude Sonnet 5.5', b'Someone'))
            review.scan('current', b'file', b'Signed '+b'by JKL ')
            review.scan('current', b'credit', credit)
            self.assertEqual(review.issues['current', 'email'], 1)
        self.assertEqual(review.issues['commit', 'annotation'], 1)
        self.assertEqual(review.issues['current', 'annotation'], 2)

    def test_hidden_text(self):
        review = audit.Review(self.rules)
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('dmg', b'.DS_Store', 'canaryname'.encode('utf-16-be'))
            review.scan('app', b'file', b'\0/Us'+b'ers/sample\0')
            path = self.root / 'sample'
            path.write_text('clean')
            audit.run('xattr', '-w', 'note', 'x'*12+'canaryname', path)
            review.attributes('image', b'sample', path)
        self.assertEqual(review.issues['dmg', 'private-1'], 1)
        self.assertEqual(review.issues['app', 'home'], 1)
        self.assertEqual(review.issues['image', 'private-1'], 1)

    def test_network(self):
        review = audit.Review(self.rules)
        item = audit.network_audit.Finding('a.swift', 3, 'sample', 'HIGH', 'reason')
        with contextlib.redirect_stdout(io.StringIO()) as out:
            review.network('current', [item])
        self.assertEqual(review.issues['current', 'network-sample'], 1)
        self.assertIn('a.swift:3', out.getvalue())

    def test_asset_name(self):
        review = audit.Review(self.rules)
        review.scan('dmg', b'file', b'background@2x.png')
        self.assertFalse(review.issues)
        with contextlib.redirect_stdout(io.StringIO()):
            review.scan('dmg', b'file', b'background@2x.png user'+b'@example.invalid')
        self.assertEqual(review.issues['dmg', 'email'], 1)

    def test_manifest(self):
        folder = self.root / 'artifact'
        folder.mkdir()
        file = folder / 'sample'
        file.write_bytes(b'a')
        snapshot = audit.Review.manifest(folder)
        file.write_bytes(b'b')
        self.assertNotEqual(snapshot, audit.Review.manifest(folder))

    def test_nested(self):
        nested = self.root / 'nested'
        nested.mkdir()
        with patch.object(audit, 'ROOT', nested):
            with self.assertRaises(ValueError):
                audit.Review(self.rules).sources()


if __name__ == '__main__':
    unittest.main()
