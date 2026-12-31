"""Source checks: app-layer call sites that XCTest cannot reach still go through the TunlukCore decisions."""
import pathlib
import re
import unittest

SOURCES = pathlib.Path(__file__).resolve().parent.parent / 'Sources/Tunluk'


def body(name, signature):
    """The braces-matched body that follows `signature`, with whitespace collapsed."""
    text = re.sub(r'//[^\n]*', '', (SOURCES / name).read_text())
    start = text.index('{', text.index(signature))
    depth = 0
    for end in range(start, len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return ' '.join(text[start:end + 1].split())
    raise ValueError(signature)


class TapWiringTests(unittest.TestCase):
    def test_keyboard_tap_reenables_only_while_trusted(self):
        handle = body('KeyboardTilingController.swift', 'func handle(')
        self.assertIn('if InputTapPolicy.mayReenable(trusted: Permissions.isTrusted) { '
                      'if let port { CGEvent.tapEnable(tap: port, enable: true) } } else { remove()', handle)
        self.assertEqual(handle.count('enable: true'), 1)

    def test_scroll_tap_reenables_only_while_trusted(self):
        handle = body('MiddleScrollController.swift', 'func handle(')
        self.assertIn('if !InputTapPolicy.mayReenable(trusted: Permissions.isTrusted) { remove()', handle)
        self.assertIn('} else if let port { CGEvent.tapEnable(tap: port, enable: true) }', handle)
        self.assertEqual(handle.count('enable: true'), 1)

    def test_keyboard_tap_is_installed_only_when_wanted(self):
        sync = body('AppDelegate.swift', 'func syncWithPermission(')
        self.assertIn('let wantsKeys = InputTapPolicy.keyboardWanted(enabled: settings.enabled, '
                      'setting: settings.keyboardTiling, trusted: trusted, '
                      'setupPending: OnboardingWindowController.shared.isNeeded)', sync)
        self.assertIn('if wantsKeys { keyboardTiling?.start() } else { keyboardTiling?.stop() }', sync)
        self.assertEqual((SOURCES / 'AppDelegate.swift').read_text().count('keyboardTiling?.start()'), 1)


class CallSiteWiringTests(unittest.TestCase):
    def test_uninstall_asks_whether_the_app_can_be_moved(self):
        self.assertEqual(body('Uninstaller.swift', 'func canMoveToTrash('),
                         '{ Trashability(app: target.url).movable }')

    def test_setting_writes_go_through_the_recorded_path(self):
        self.assertIn('try SystemSettingRestore.write(id, written, store: Store())',
                      body('System.swift', 'func track('))
        for signature, name in (('func setTiledMargins(', 'tiledMargins'), ('func setCornerRadius(', 'cornerRadius')):
            setter = body('System.swift', signature)
            self.assertIn(f'try track(.{name},', setter)
            self.assertNotIn('rawSet', setter)

    def test_gate_is_rechecked_after_the_sharing_query(self):
        name = 'WindowSwitcherPreview.swift'
        validation = body(name, 'func validate(')
        self.assertIn('let allowedIDs = await Self.capturable([id]) guard !Task.isCancelled, '
                      'generation == gate.generation, allowed(), !gate.isBlocked(id) else { return false }',
                      validation)
        self.assertIn('guard allowedIDs.contains(id) else { block([id]); return false }', validation)
        selected = body(name, 'func captureSelected(')
        check = 'guard await cache.validate(id, generation: generation) else { return nil }'
        self.assertLess(selected.index(check), selected.index('SCScreenshotManager.captureImage'))
        self.assertGreater(selected.rindex(check), selected.index('await trimmed(raw)'))
        batch = body(name, 'func capture(cache:')
        self.assertIn('cache.block(ids.subtracting(wanted))', batch)
        self.assertIn('guard await cache.validate(window.windowID, generation: generation) '
                      'else { continue } update(window.windowID', batch)
        self.assertIn('self.checkSharing()', body(name, 'func allowed('))
        self.assertIn('self.block(ids.subtracting(allowed))', body(name, 'func checkSharing('))
        self.assertIn('self.overlay?.hide()', body(name, 'func block('))
        self.assertNotIn('shared.image(for:', body('WindowSwitcher.swift', 'func scheduleOverlay('))
        self.assertIn('let wanted = await capturable(ids) guard !Task.isCancelled, '
                      'generation == cache.gate.generation, cache.allowed() else { return }',
                      body(name, 'func capture(cache:'))


if __name__ == '__main__':
    unittest.main()
