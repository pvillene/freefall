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

/// Without an overlay, the --confirm policy answers confirmations, but never
/// an MCP tool call: no person saw the server, the tool and the arguments.
@Suite struct HeadlessToolCallTests {
    @Test func headlessNeverApprovesAToolCall() {
        let call = #"MCP tool call: server fx, tool charge, arguments {"amount":1}"#
        #expect(ClientSession.answerWithoutUI(summary: call, policy: true) == false)
        #expect(ClientSession.answerWithoutUI(summary: call, policy: nil) == false)
        #expect(ClientSession.answerWithoutUI(summary: "press return (send)", policy: true) == true)
        #expect(ClientSession.answerWithoutUI(summary: "press return (send)", policy: nil) == false)
        #expect(ClientSession.humanConfirmCapability == "human-confirm")
    }
}
