import Foundation
import Testing
@testable import FreefallCore

/// Settings > Context: the arguments Settings passes to the brain's
/// `context --json` command, how its answer is read back, and how the last
/// planner turn is summed up (src/freefall/context_prefs.py is the other side;
/// tests/test_context_and_trust.py checks it).
@Suite struct ContextSettingsTests {
    @Test func runsTheBrainsContextCommand() {
        #expect(ContextSettings.showArguments == ["-m", "freefall.cli", "context", "--json", "show"])
        #expect(ContextSettings.sectionArguments("elements", on: false).suffix(3) == ["section", "elements", "off"])
        #expect(ContextSettings.sectionArguments("memory", on: true).suffix(3) == ["section", "memory", "on"])
        // "--" first, so instructions that start with "-" are text, not options.
        #expect(ContextSettings.instructionsArguments("  -be brief\n").suffix(3) == ["instructions", "--", "-be brief"])
        #expect(ContextSettings.instructionsArguments("   ").suffix(2) == ["instructions", "--"])  // clears them
        #expect(ContextSettings.whenArguments(.firstTurn, everyN: 4).suffix(2) == ["when", "first_turn"])
        #expect(ContextSettings.whenArguments(.everyNTurns, everyN: 4).suffix(3) == ["when", "every_n_turns", "4"])
        #expect(ContextSettings.resetArguments.last == "reset")
    }

    @Test func readsTheBrainsAnswer() throws {
        let out = """
        a warning first
        {"ok": true, "error": null, "prefs": {"sections": {"transcript": true, "elements": false}, "instructions": "Reply in French", "instructions_when": "every_n_turns", "instructions_every_n": 4}, "sections": [{"key": "elements", "label": "Accessibility elements", "detail": "d"}], "locked": [{"label": "Screenshots", "detail": "d"}], "limits": {"instructions_chars": 2000, "every_n": [2, 20], "when": ["every_turn", "first_turn", "every_n_turns"]}}
        """
        let a = try #require(ContextSettings.parse(Data(out.utf8)))
        #expect(a.ok && a.prefs.instructions == "Reply in French")
        #expect(a.prefs.instructionsWhen == .everyNTurns && a.prefs.instructionsEveryN == 4)
        #expect(!a.prefs.on("elements") && a.prefs.on("transcript"))
        #expect(a.prefs.on("cursor"))  // a section the brain did not name is sent
        #expect(a.locked.map(\.label) == ["Screenshots"])
        #expect(a.limits.everyNRange == 2...20)
        #expect(ContextSettings.parse(Data("no json".utf8)) == nil)
    }

    @Test func defaultsSendEverything() {
        let p = ContextSettings.empty.prefs
        #expect(p.instructions.isEmpty && p.instructionsWhen == .everyTurn)
        #expect(["transcript", "elements", "memory"].allSatisfy { p.on($0) })
    }

    @Test func summaryNamesImagesAndWhatWasLeftOut() {
        let sections = [ContextSettings.Section(key: "elements", label: "Accessibility elements", detail: "")]
        let c = ContextSent(turn: 2, system: "s", text: "t",
                            images: [.init(width: 1280, height: 800, bytes: 81_234)],
                            excluded: ["elements", "cursor"], instructions: false)
        let line = ContextSettings.summary(c, sections: sections)
        #expect(line.hasPrefix("Turn 2 · 1 image (1280×800, 79 KB)"))
        #expect(line.contains("left out: Accessibility elements, cursor"))
        #expect(line.contains("your instructions not in this turn"))
    }

    @Test func liveStartIsLabelledAndNeverListsMedia() throws {
        let json = #"{"source": "live", "turn": 1, "system": "You are Freefall", "text": "Live mode streams continuously", "images": [], "excluded": [], "instructions": true}"#
        let c = try JSONDecoder().decode(ContextSent.self, from: Data(json.utf8))
        let line = ContextSettings.summary(c, sections: [])
        #expect(line.hasPrefix("Live session start") && line.contains("not shown") && line.contains("your instructions included"))
        // An older brain sends no source: a planner turn.
        let old = #"{"turn": 3, "system": "s", "text": "t", "images": [], "excluded": [], "instructions": false}"#
        #expect(try JSONDecoder().decode(ContextSent.self, from: Data(old.utf8)).source == nil)
    }

    /// The preview is not everything that leaves the Mac, and says so.
    @Test func previewStatesItsLimits() {
        let all = ContextSettings.previewLimits.joined(separator: " ")
        #expect(all.contains("Images are listed by size only"))
        #expect(all.contains("neither shown nor kept"))
        #expect(all.contains("safety check"))
        #expect(all.contains("speech-to-text"))
    }
}
