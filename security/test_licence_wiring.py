import collections, pathlib, unittest
from unittest import mock

import audit
import test_packaging


class DmgLicenceTests(test_packaging.ScriptTests):
    def test_dmg_fails_without_licence(self):
        (self.root / 'LICENSE').unlink()
        (self.root / 'scripts/build_app.sh').write_text('exit 9\n')
        result = self.run_script('make_dmg.sh', SIGN_ID='-')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn('LICENSE is missing', result.stderr)


class AuditWiringTests(unittest.TestCase):
    def test_app_and_dmg_without_licence_are_reported(self):
        review = audit.Review.__new__(audit.Review)
        review.counts, review.issues = collections.Counter(), collections.Counter()
        nothing = lambda *a, **k: None
        for name in ('tree', 'secrets', 'network', 'file'):
            setattr(review, name, nothing)
        review.manifest = lambda *a: None
        absent = pathlib.Path('/nonexistent/Tunluk.app')
        with mock.patch.object(audit, 'run', return_value=b''), \
             mock.patch.object(audit.network_audit, 'audit_app', return_value=[]):
            review.artifacts(absent, pathlib.Path('/nonexistent/Tunluk.dmg'))
        self.assertIn(('app', 'license'), review.issues)
        self.assertIn(('dmg', 'license'), review.issues)


# Do not re-run the inherited tests.
for name in [n for n in dir(test_packaging.ScriptTests) if n.startswith('test_')]:
    setattr(DmgLicenceTests, name, None)

if __name__ == '__main__':
    unittest.main()
