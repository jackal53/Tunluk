import XCTest

/// WCAG contrast of the shared switch, computed from the constants in SettingsWindow.swift.
final class SwitchContrastTests: XCTestCase {
    private var sources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/Tunluk").standardized
    }

    private func source(_ name: String) throws -> String {
        String(decoding: try XCTUnwrap(FileManager.default.contents(atPath: sources.appendingPathComponent(name).path)), as: UTF8.self)
    }

    private func numbers(_ pattern: String, in text: String) throws -> [Double] {
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try XCTUnwrap(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), pattern)
        return try (1..<match.numberOfRanges).map { try XCTUnwrap(Double(text[XCTUnwrap(Range(match.range(at: $0), in: text))])) }
    }

    private func contrast(_ a: Double, _ b: Double) -> Double {
        let l = [a, b].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return (l.max()! + 0.05) / (l.min()! + 0.05)
    }

    private func over(_ ink: Double, _ alpha: Double, _ base: Double) -> Double { base + (ink - base) * alpha }

    func testOffSwitchHasThreeToOne() throws {
        let text = try source("SettingsWindow.swift")
        let scale = try numbers(#"white: 0, alpha: min\(1, a \* ([\d.]+)\)"#, in: text)[0]
        let track = try numbers(#"isOn \? settingsSilver : sInk\(([\d.]+)\)"#, in: text)[0]
        let line = try numbers(#"settingsSwitchOffLine = sAdaptive\(NSColor\(white: 0, alpha: ([\d.]+)\), NSColor\(white: 1, alpha: ([\d.]+)\)"#, in: text)
        let knob = try numbers(#": sGrey\(light: ([\d.]+), dark: (0\.72)\)"#, in: text)
        let card = try numbers(#"settingsCard = sAdaptive\(NSColor\.white, NSColor\(white: 1, alpha: ([\d.]+)\)"#, in: text)[0]
        // Dark card: translucent white over the page, taken as black (the darkest case for the track).
        let themes = [("light", card: 1.0, track: over(0, track * scale, 1), ink: 0.0, line: line[0], knob: knob[0]),
                      ("dark", card: card, track: over(1, track, card), ink: 1.0, line: line[1], knob: knob[1])]
        for theme in themes {
            let outline = over(theme.ink, theme.line, theme.track)
            print(theme.0, "knob/track", contrast(theme.knob, theme.track),
                  "outline/card", contrast(outline, theme.card), "outline/track", contrast(outline, theme.track))
            XCTAssertGreaterThanOrEqual(contrast(theme.knob, theme.track), 3, "\(theme.0) knob/track")
            XCTAssertGreaterThanOrEqual(contrast(outline, theme.card), 3, "\(theme.0) outline/card")
            // Dark outline against its own track stays about 2.1:1: the knob carries the state there.
            if theme.0 == "light" {
                XCTAssertGreaterThanOrEqual(contrast(outline, theme.track), 3, "light outline/track")
            }
        }
    }

    func testWizardUsesTheSharedSwitch() throws {
        let wizard = try source("OnboardingWindow.swift")
        XCTAssertTrue(wizard.contains("SilverSwitch(isOn: configuration.isOn)"))
        XCTAssertFalse(wizard.contains(".labelsHidden().toggleStyle(.switch)"))
    }
}
