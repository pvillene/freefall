import Testing

@testable import FreefallApp

/// The confirmations toggle says what it does in both states, as the brain
/// does it (src/freefall/safety/gate.py ordered_verdict): off never means
/// "never asks", since quitting, closing and tool calls still ask.
@Suite struct ConfirmationWordingTests {
    @Test func offStillNamesWhatAsks() {
        let off = SettingsView.confirmRiskyNote(false)
        #expect(off.contains("Quitting an app or closing a window still asks"))
        #expect(off.contains("every tool call"))
        #expect(!off.lowercased().contains("never asks"))
        #expect(SettingsView.confirmRiskyNote(true).contains("recommended"))
    }

    /// "Never ask" names what still asks, and that macOS prompts are not Freefall's.
    @Test func neverAskNamesItsExceptions() {
        let e = SettingsView.neverAskExceptions
        #expect(e.contains("changes Freefall's own settings (a best-effort check)"))
        #expect(e.contains("tool calls in Live mode, in tasks started by another app or not by you, or carrying values hidden from the model"))
        #expect(e.contains("Clicks and keys that other apps send through Freefall (MCP) run without asking"))
        #expect(e.contains("Dangerous commands are always refused"))
        #expect(e.contains("macOS permission prompts are not Freefall's"))
    }
}
