import Foundation
import Testing

@testable import FreefallClient
@testable import FreefallCore

/// "Allow & remember" on the confirmation pill: shown only when the brain
/// offers it (an MCP tool call it may stop asking for), it counts only as a
/// yes from the user (same 0.5 s settle and injected-input rules as Now), and
/// it is sent as confirm.reply remember true. "Never ask" goes out in
/// session.create only when on.
@Suite struct RememberPillTests {
    final class Box: @unchecked Sendable {
        var t = 100.0
        var injected: String?
        var replies: [(String, Bool, Bool)] = []
    }

    func model(remember: Bool) -> (BuddyModel, Box) {
        let m = BuddyModel()
        let b = Box()
        m.clock = { b.t }
        m.injectedReason = { b.injected }
        m.onConfirmReply = { id, ok, rem in b.replies.append((id, ok, rem)) }
        m.requestConfirm(id: "c1", summary: "MCP tool call: server fx, tool rate, arguments {}", countdown: 10, remember: remember)
        return (m, b)
    }

    @Test func threeAnswersOnlyWhenOffered() {
        // "Always allow" in the middle: the right-hand slot stays a one-time yes, as Now is.
        #expect(ConfirmPill.buttonTitles(remember: true) == ["Deny", "Always allow", "Allow once"])
        #expect(ConfirmPill.buttonTitles(remember: false) == ["Cancel", "Now"])
        #expect(model(remember: true).0.confirm?.rememberable == true)
        #expect(model(remember: false).0.confirm?.rememberable == false)
    }

    @Test func rememberCountsOnlyAsTheUsersYes() {
        let (m, b) = model(remember: true)
        b.t = 100.2
        m.answerConfirm(true, source: .click, remember: true)  // too soon: ignored
        #expect(b.replies.isEmpty && m.confirm != nil)
        b.t = 101
        b.injected = "the event was posted by Freefall"
        m.answerConfirm(true, source: .click, remember: true)  // Freefall's own input: ignored
        #expect(b.replies.isEmpty)
        b.injected = nil
        m.answerConfirm(true, source: .click, remember: true)
        #expect(b.replies.count == 1 && b.replies[0] == ("c1", true, true))
    }

    @Test func rememberNotOfferedIsAPlainYesAndANoNeverRemembers() {
        let (m, b) = model(remember: false)
        b.t = 101
        m.answerConfirm(true, source: .click, remember: true)
        #expect(b.replies.count == 1 && b.replies[0] == ("c1", true, false))
        let (n, c) = model(remember: true)
        c.t = 101
        n.answerConfirm(false, remember: true)
        #expect(c.replies.count == 1 && c.replies[0] == ("c1", false, false))
    }

    @Test func wireFieldsAreSentOnlyWhenTheyMeanSomething() throws {
        func keys(_ v: some Encodable) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any] ?? [:]
        }
        #expect(try keys(ConfirmReply(confirmID: "1", approved: true, remember: true))["remember"] as? Bool == true)
        #expect(try keys(ConfirmReply(confirmID: "1", approved: true))["remember"] == nil)
        #expect(try keys(ConfirmReply(confirmID: "1", approved: false, remember: true))["remember"] == nil)
        let on = SessionCreate(displays: [], mode: .background, inputBackend: "x", confirmNone: true)
        let off = SessionCreate(displays: [], mode: .background, inputBackend: "x")
        #expect(try keys(on)["confirm_none"] as? Bool == true && keys(off)["confirm_none"] == nil)
        let req = try JSONDecoder().decode(ConfirmRequest.self, from: Data(#"{"confirm_id": "1", "summary": "s", "countdown_s": 9, "remember": true}"#.utf8))
        #expect(req.remember == true)
    }
}
