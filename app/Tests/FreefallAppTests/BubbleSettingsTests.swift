import Foundation
import Testing
import FreefallClient
@testable import FreefallApp

/// Settings > General > Speech bubbles: saved, read back, and handed to the overlay.
@Test func bubbleSettingsPersistAndReachTheOverlay() throws {
    let suite = "freefall.tests.bubbles.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }

    let s = AppState(store: store)
    #expect(s.bubbleSettings == BubbleSettings())
    #expect(s.overlay.model.bubbleSettings == BubbleSettings())

    s.bubbleSize = 19
    s.bubbleFont = "rounded"
    s.bubblePace = .slow
    #expect(s.overlay.model.bubbleSettings == BubbleSettings(size: 19, family: "rounded", pace: .slow))

    let again = AppState(store: store)
    #expect(again.bubbleSettings == BubbleSettings(size: 19, family: "rounded", pace: .slow))
    #expect(again.overlay.model.bubbleSettings == again.bubbleSettings)
}

/// A hand-edited or old value never breaks the bubble.
@Test func bubbleSettingsSurviveBadStoredValues() throws {
    let suite = "freefall.tests.bubbles.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    store.set(200.0, forKey: "bubbleSize")
    store.set("", forKey: "bubbleFont")
    store.set("warp", forKey: "bubblePace")
    let s = AppState(store: store)
    #expect(s.bubbleSettings == BubbleSettings(size: 24, family: "system", pace: .normal))
}
