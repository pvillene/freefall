import Foundation
import Testing

@testable import FreefallClient
@testable import FreefallCore

/// Settings > Context: only the app (a client with an overlay) asks the brain
/// for each turn's context, and a `context.sent` event reaches its handler.
@Suite struct ContextViewClientTests {
    @Test func onlyTheAppAsksToSeeTheContext() {
        let cfg = SessionConfig()
        #expect(ClientSession.contextViewCapability == "context.view")
        #expect(!ClientSession(config: cfg).capabilities.contains("context.view"))  // freefall-client, no overlay
        #expect(ClientSession(config: cfg, overlay: OverlayController()).capabilities.contains("context.view"))
    }

    @Test func contextSentReachesTheHandler() throws {
        let s = ClientSession(config: SessionConfig())
        var got: [ContextSent] = []
        s.events.contextSent = { got.append($0) }
        let text = #"{"type": "context.sent", "id": "e1", "session": "s1", "ts": 1.0, "data": {"turn": 1, "system": "rules", "text": "Task: x", "images": [{"width": 10, "height": 8, "bytes": 99}], "excluded": ["elements"], "instructions": true}}"#
        s.handle(try Envelope.decode(text))
        #expect(got.count == 1 && got[0].text == "Task: x" && got[0].excluded == ["elements"] && got[0].instructions)
    }
}
