"""Source guard for startup and onboarding completion, without triggering TCC."""
from pathlib import Path
import unittest


SOURCE = Path(__file__).resolve().parents[1] / "Sources" / "Tunluk"


class PermissionStartupTests(unittest.TestCase):
    def test_launch_and_setup_completion_only_observe_trust(self):
        delegate = (SOURCE / "AppDelegate.swift").read_text()
        self.assertIn("Permissions.isTrusted", delegate)
        self.assertNotRegex(delegate, r"PermissionHelper|registerAccessibility|openAccessibilitySettings|"
                                      r"AXIsProcessTrustedWithOptions|TunlukRequestControl")

    def test_shortcut_retry_requires_trust_and_keeps_fallback(self):
        switcher = (SOURCE / "WindowSwitcher.swift").read_text()
        retry = switcher.split("private func retryShortcut()", 1)[1].split("private func setShortcutStatus", 1)[0]
        self.assertIn("let mayInstallTap = shortcut.usesEventTap && Permissions.isTrusted", retry)
        self.assertIn("if !mayInstallTap { commandTap.remove() }", retry)
        self.assertIn("if mayInstallTap, commandTap.install()", retry)
        self.assertEqual(switcher.count("commandTap.install()"), 1)
        self.assertIn("mainHotkeys.retry(", retry)
        self.assertIn("windowSwitcher?.checkCommandTapHealth()", (SOURCE / "AppDelegate.swift").read_text())
        disabled = switcher.split("case .tapDisabledByTimeout, .tapDisabledByUserInput:", 1)[1].split("case .keyDown:", 1)[0]
        self.assertNotIn("CGEvent.tapEnable", disabled)
        self.assertIn("onHealthChanged?()", disabled)

    def test_explicit_accessibility_requests_remain_available(self):
        self.assertIn("Permissions.openAccessibilitySettings()", (SOURCE / "SettingsWindow.swift").read_text())
        system = (SOURCE / "System.swift").read_text()
        self.assertIn("PermissionHelper.shared.request(.accessibility)", system)
        helper = (SOURCE / "PermissionHelper.swift").read_text()
        self.assertIn("private func registerAccessibility()", helper)
        self.assertIn("if !Permissions.isTrusted { registerAccessibility() }", helper)
        for name in ("OnboardingWindow", "MenuBarController"):
            self.assertIn("PermissionHelper.shared.request(.accessibility",
                          (SOURCE / (name + ".swift")).read_text())


if __name__ == "__main__":
    unittest.main()
