import Foundation
import Testing

@testable import FreefallClient

/// An MCP tool call's confirmation is shown whole (wrapped), never cut to one
/// line. The prefix is what the brain writes for every `call` line
/// (src/freefall/commands.py describe_command; tests/test_mcp_slice.py checks
/// that side).
@Suite struct ToolCallPillTests {
    @Test func toolCallsAreShownWholeOtherLinesStayOneLine() {
        #expect(ConfirmPill.toolCallPrefix == "MCP tool call:")
        #expect(ConfirmPill.showsWhole(#"MCP tool call: server fx, tool rate, arguments {"a":1}"#))
        #expect(ConfirmPill.showsWhole(#"MCP tool call: server fx, tool rate, arguments {} (held: cmd)"#))
        #expect(!ConfirmPill.showsWhole("press return (send)"))
        #expect(!ConfirmPill.showsWhole("click 10 10 (button \"MCP tool call: fake\")"))
    }
}
