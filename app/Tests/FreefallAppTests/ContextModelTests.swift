import Foundation
import Testing
import FreefallCore
@testable import FreefallApp

    private let answer = #"{"ok": true, "error": null, "prefs": {"sections": {"transcript": true}, "instructions": "Reply in French", "instructions_when": "every_turn", "instructions_every_n": 3}, "sections": [{"key": "transcript", "label": "Conversation", "detail": "d"}], "locked": [], "limits": {"instructions_chars": 2000, "every_n": [2, 20]}}"#

@Test @MainActor func contextModelTransitions() throws {
    let good = try #require(ContextSettings.parse(Data(answer.utf8)))
    var bad = good
    bad.ok = false
    let model = ContextModel(appPath: "/nonexistent")
    model.apply(bad, why: "read failed")
    #expect(!model.loaded)
    #expect(model.error == "read failed")
    #expect(ContextSettings.canReset(answer: model.answer, working: false))
    model.apply(good, why: nil)
    #expect(model.loaded)
    model.apply(bad, why: "read failed")
    #expect(!model.loaded)
    model.apply(good, why: nil)
    #expect(model.loaded && model.error == nil)
    model.apply(nil, why: "missing")
    #expect(!model.loaded && model.error == "missing")
    var empty = good
    empty.sections = []
    model.apply(empty, why: nil)
    #expect(!model.loaded)
    #expect(model.error == "Context response contained no sections.")
    model.apply(good, why: nil)
    #expect(model.loaded && model.error == nil)
}
