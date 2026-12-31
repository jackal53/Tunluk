"""Translation completeness, wording and UI-consistency checks over the Swift sources."""
import re
import unittest
from pathlib import Path

SOURCES = Path(__file__).resolve().parents[1] / "Sources" / "Tunluk"
# Words that read the same in every language: a number followed by one of these needs no translation.
UNITS = {"pt"}
# `L(en, tr)` in MenuBarController takes its texts from these zone tuples and calls.
ZONE_TEXT = r'(?:\(\.\w+, |zoneItem\(\.\w+, )"([^"]*)", "[^"]*"\)'
RUNTIME_CALLS = ["en"]


def without_interpolations(value):
    while "\\(" in value:
        start = value.index("\\(")
        value = value[:start] + value[skip_group(value, start + 1):]
    return value


def runtime_keys():
    return set(re.findall(ZONE_TEXT, source("MenuBarController.swift")))


def source(name):
    return (SOURCES / name).read_text(encoding="utf-8")


def skip_string(text, i):
    """`text[i]` opens a Swift string literal; returns the index after its closing quote."""
    quote = '"""' if text.startswith('"""', i) else '"'
    i += len(quote)
    while not text.startswith(quote, i):
        if text.startswith("\\(", i):
            i = skip_group(text, i + 1)
        elif text[i] == "\\":
            i += 2
        else:
            i += 1
    return i + len(quote)


def skip_group(text, i, arguments=None):
    """`text[i]` is an opening bracket; returns the index after the matching one.
    With `arguments`, collects the top-level comma separated parts."""
    depth, start = 0, i + 1
    while i < len(text):
        c = text[i]
        if c == '"':
            i = skip_string(text, i)
            continue
        if text.startswith("//", i):
            i = text.index("\n", i)
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                if arguments is not None:
                    arguments.append(text[start:i].strip())
                return i + 1
        elif c == "," and depth == 1 and arguments is not None:
            arguments.append(text[start:i].strip())
            start = i + 1
        i += 1
    raise ValueError("unbalanced brackets")


def literal(expression):
    """Content of `expression` when it is exactly one string literal, else None."""
    if expression.startswith('"') and skip_string(expression, 0) == len(expression):
        return expression[1:-1]
    return None


def calls(text):
    """Yields (line, arguments) for every L(...) call, including calls nested in interpolations."""
    code = re.sub(r"(?m)^\s*//.*$", "", text)
    for match in re.finditer(r"(?<![\w.])L\(", code):
        if code[:match.start()].rstrip().endswith("func"):
            continue
        arguments = []
        skip_group(code, match.end() - 1, arguments)
        yield code.count("\n", 0, match.start()) + 1, arguments


def dictionary():
    pairs = re.findall(r'(?m)^\s*("(?:[^"\\]|\\.)*")\s*:\s*("(?:[^"\\]|\\.)*"),?\s*$',
                       source("SimplifiedChinese.swift"))
    return [(key[1:-1], value[1:-1]) for key, value in pairs]


def all_calls():
    for path in sorted(SOURCES.glob("*.swift")):
        for line, arguments in calls(path.read_text(encoding="utf-8")):
            yield f"{path.name}:{line}", arguments


class TranslationTests(unittest.TestCase):
    def test_every_call_has_chinese(self):
        keys = {key for key, _ in dictionary()}
        missing = sorted(key for key in runtime_keys() - keys)
        self.assertGreaterEqual(len(runtime_keys()), 10, "zone menu texts were not found")
        for where, arguments in all_calls():
            if len(arguments) >= 3:
                continue
            key = literal(arguments[0])
            if key is None:
                if arguments[0] not in RUNTIME_CALLS:
                    missing.append(f"{where} {arguments[0]}")
                continue
            words = set(re.findall(r"[A-Za-z]+", without_interpolations(key))) - UNITS
            # An interpolated English text can never match a dictionary key.
            if words and ("\\(" in key or key not in keys):
                missing.append(f"{where} {arguments[0]}")
        self.assertEqual(missing, [], "no Chinese:\n" + "\n".join(missing))

    def test_no_unused_or_duplicate_keys(self):
        keys = [key for key, _ in dictionary()]
        self.assertGreater(len(keys), 100)
        self.assertEqual(len(keys), len(set(keys)), "duplicate keys")
        # The dictionary is only consulted by L() without an inline Chinese argument.
        used = {literal(arguments[0]) for _, arguments in all_calls() if len(arguments) == 2} | runtime_keys()
        self.assertEqual(sorted(set(keys) - used), [])
        lookups = [p.name for p in SOURCES.glob("*.swift")
                   if "simplifiedChinese[" in p.read_text(encoding="utf-8") and p.name != "Localization.swift"]
        self.assertEqual(lookups, [], "runtime key lookups would escape this check")


class WordingTests(unittest.TestCase):
    def strings(self):
        return "\n".join(a for _, arguments in all_calls() for a in arguments)

    def test_shortcut_help_names_the_held_keys(self):
        self.assertNotIn("Hold the shortcut and press Tab", self.strings())
        self.assertNotIn("Kısayolu basılı tutup Tab", self.strings())

    def test_permission_has_one_name(self):
        for old in ("window control", "pencere denetimi", "Pencere denetimi", "窗口控制"):
            self.assertNotIn(old, self.strings())

    def test_turkish_and_chinese_terms(self):
        for old in ("Ctrl", "Komut-Tab", "Ekran kenarında yapış\"", "拖动贴靠", "贴靠页面"):
            self.assertNotIn(old, self.strings())
        own = ["OnboardingWindow.swift", "Localization.swift", "SettingsWindow.swift"]
        for name in own:
            for _, arguments in calls(source(name)):
                if len(arguments) >= 3:
                    self.assertNotIn(" App", arguments[2], name)


def luminance(channel):
    return channel / 12.92 if channel <= 0.04045 else ((channel + 0.055) / 1.055) ** 2.4


def contrast(a, b):
    high, low = sorted((luminance(a), luminance(b)), reverse=True)
    return (high + 0.05) / (low + 0.05)


class AccessibilityTests(unittest.TestCase):
    def test_light_off_switch_has_three_to_one(self):
        text = source("SettingsWindow.swift")
        style = text[text.index("struct SilverSwitchStyle"):text.index("struct LineArtLogo")]
        ink_scale = float(re.search(r"white: 0, alpha: min\(1, a \* ([\d.]+)\)", text).group(1))
        track = 1 - float(re.search(r"isOn \? settingsSilver : sInk\(([\d.]+)\)", style).group(1)) * ink_scale
        outline = float(re.search(r"settingsSwitchOffLine = sAdaptive\(NSColor\(white: 0, alpha: ([\d.]+)\)", text).group(1))
        knob = float(re.search(r": sGrey\(light: ([\d.]+), dark: 0\.72\)", style).group(1))
        line = track * (1 - outline)   # the outline is drawn over the track
        for name, ratio in (("outline/card", contrast(line, 1)), ("outline/track", contrast(line, track)),
                            ("knob/track", contrast(knob, track))):
            self.assertGreaterEqual(ratio, 3, name)

    def test_cards_are_spoken_buttons(self):
        switcher = source("WindowSwitcher.swift")
        self.assertEqual(switcher.count(".modifier(cardAccessibility("), 3, "thumbnails, icons, titles")
        for needed in (".isSelected", ".isButton", "accessibilityAction"):
            self.assertIn(needed, switcher)
        assist = source("PlacementAssistController.swift")
        self.assertIn("setAccessibilityLabel(item.spokenLabel)", assist)
        self.assertIn("setAccessibilitySelected(selected)", assist)
        self.assertIn("guard NSWorkspace.shared.isVoiceOverEnabled", assist)


if __name__ == "__main__":
    unittest.main()
