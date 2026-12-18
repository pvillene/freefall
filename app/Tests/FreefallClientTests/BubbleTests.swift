import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import FreefallClient
@testable import FreefallCore

/// Speech bubbles: settings, pages, pace, and Live text that keeps growing.
struct BubbleTests {
    typealias Bubble = BuddyModel.Bubble
    static let frame = 1.0 / 60

    /// Steps a bubble frame by frame until it is gone; returns every page
    /// shown, in order, and how long it stayed up.
    func play(_ b: inout Bubble, limit: Double = 120) -> (pages: [String], seconds: Double) {
        var pages: [String] = [b.page], t = 0.0
        while !b.expired && t < limit {
            b.step(Self.frame)
            t += Self.frame
            if b.page != pages.last { pages.append(b.page) }
        }
        return (pages, t)
    }

    static let long = "I found three flights to Lisbon on Friday. The cheapest leaves at 7:40 and costs 89 euros, with one bag. "
        + "The direct one at 12:15 costs 142 euros. The last one, at 19:05, has a stop in Madrid. "
        + "Do you want me to book the cheapest one?"

    @Test func settingsAreClampedAndHaveReadableDefaults() {
        let d = BubbleSettings()
        #expect(d.size == 15 && d.family == "system" && d.pace == .normal)
        #expect(BubbleSettings(size: 4).size == 11)
        #expect(BubbleSettings(size: 99).size == 24)
        #expect(BubbleSettings(size: .nan).size == 15)
        #expect(BubbleSettings(family: "  ").family == "system")
        #expect(BubbleSettings(family: "Avenir Next").family == "Avenir Next")
        // Bigger text: a wider bubble, fewer characters per page.
        #expect(BubbleSettings(size: 22).textWidth > d.textWidth)
        #expect(BubbleSettings(size: 22).pageChars < BubbleSettings(size: 12).pageChars)
        #expect(BubbleSettings(size: 24).textWidth <= 380)
    }

    @Test func paceSetsTypingSpeedAndReadingTime() {
        let page = "Found Jev. One result, in your contacts, with a phone number."
        let slow = BubbleSettings(pace: .slow), fast = BubbleSettings(pace: .fast)
        #expect(slow.pace.charsPerSecond < BubbleSettings().pace.charsPerSecond)
        #expect(fast.pace.charsPerSecond > BubbleSettings().pace.charsPerSecond)
        #expect(slow.holdSeconds(page) > fast.holdSeconds(page))
        #expect(fast.holdSeconds("Done.") >= 2)  // never a flash, even short and fast
        var a = Bubble(text: page, style: .say, settings: slow)
        var b = Bubble(text: page, style: .say, settings: fast)
        #expect(play(&a).seconds > play(&b).seconds)
    }

    /// The old bubble typed everything in under 0.9 s and was gone ~3 s later.
    @Test func shortTextTypesOnSmoothlyAndStaysUpToRead() {
        var b = Bubble(text: "Found Jev. One result.", style: .say)
        #expect(b.shown.isEmpty)
        var counts: [Int] = []
        for _ in 0..<30 {
            b.step(Self.frame)
            counts.append(b.shown.count)
        }
        // Grows a character or so at a time, never jumps or goes back.
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 <= 2 })
        #expect(b.shown.count < b.page.count)
        var rest = b
        let (pages, seconds) = play(&rest)
        #expect(pages == ["Found Jev. One result."])
        #expect(seconds > 2.5 && seconds < 6)
        #expect(rest.expired && rest.opacity == 0)
    }

    @Test func longTextComesAsSeveralPagesCutAtSentenceEnds() {
        var b = Bubble(text: Self.long, style: .say)
        #expect(b.hasMore)
        let (pages, _) = play(&b)
        #expect(pages.count >= 2)
        let max = BubbleSettings().pageChars
        #expect(pages.allSatisfy { $0.count <= max })
        #expect(pages.dropLast().allSatisfy { $0.hasSuffix(".") || $0.hasSuffix("?") })
        // Nothing lost, nothing repeated.
        #expect(pages.joined(separator: " ") == Self.long)
        #expect(b.pageIndex == pages.count - 1)
    }

    @Test func bigTextMakesMorePages() {
        var small = Bubble(text: Self.long, style: .say, settings: BubbleSettings(size: 12, pace: .fast))
        var big = Bubble(text: Self.long, style: .say, settings: BubbleSettings(size: 22, pace: .fast))
        #expect(play(&big).pages.count > play(&small).pages.count)
    }

    @Test func pageCutFallsBackToWordsAndNeverShrinksWhatIsShown() {
        let words = String(repeating: "word ", count: 40)
        let end = Bubble.firstPageEnd(Substring(words), max: 50, atLeast: 0)
        #expect(end <= 50 && Array(words)[end] == " ")
        // Already typed past every word end before 50: cut later, not under the reader.
        let typed = Bubble.firstPageEnd(Substring(words), max: 50, atLeast: 48)
        #expect(typed >= 48)
        // One endless word: cut at the limit.
        #expect(Bubble.firstPageEnd(Substring(String(repeating: "x", count: 90)), max: 50, atLeast: 0) == 50)
        #expect(Bubble.firstPageEnd("short", max: 50, atLeast: 0) == 5)
    }

    @Test func continuationReadsGrowingAndSlidingText() {
        #expect(Bubble.continuation(of: "Hello", with: "Hello there") == "Hello there")
        #expect(Bubble.continuation(of: "Hello", with: "Hello") == "Hello")
        #expect(Bubble.continuation(of: "Hello there", with: "Something else") == nil)
        // The brain keeps only the last 400 characters: the window slides.
        let turn = String((0..<200).map { "w\($0)" }.joined(separator: " "))
        let old = String(turn.prefix(500).suffix(400)), new = String(turn.prefix(530).suffix(400))
        let merged = Bubble.continuation(of: old, with: new)
        #expect(merged == String(turn.prefix(530).suffix(430)))
        #expect(Bubble.continuation(of: "", with: "Hi") == "Hi")
    }

    @Test func transcriptShowsTheLatestWordsAtOnce() {
        let long = (1...80).map { "word\($0)" }.joined(separator: " ")
        let b = Bubble(text: long, style: .transcript)
        #expect(b.shown == b.page)
        #expect(b.page.hasPrefix("…") && b.page.hasSuffix("word80"))
        #expect(b.page.count <= BubbleSettings().pageChars + 1)
        #expect(!b.expired)
    }

    @Test func reduceMotionShowsTheWholePageAtOnce() {
        var b = Bubble(text: "Found Jev. One result.", style: .say)
        b.instant = true
        b.step(Self.frame)
        #expect(b.shown == b.page)
    }

    // MARK: - The model, as Live drives it

    /// Live sends the whole turn so far, every few words. Each update used to
    /// start a new bubble that typed again from the first letter.
    @Test func liveUpdatesExtendTheBubbleInsteadOfRestartingIt() {
        let m = BuddyModel()
        var t = 100.0
        m.clock = { t }
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds * 60) { t += Self.frame; m.advance(pointer: .zero, now: t) }
        }
        m.say("Sure. I opened your calendar", live: true)
        run(0.5)
        let before = m.bubble!.shown.count
        #expect(before > 0)
        m.say("Sure. I opened your calendar and moved the design review", live: true)
        #expect(m.bubble!.shown.count == before)  // nothing retyped
        #expect(m.bubble!.full.hasSuffix("design review"))
        run(0.2)
        #expect(m.bubble!.shown.count > before)
        // A different turn is a new bubble.
        m.say("Anything else?", live: true)
        #expect(m.bubble!.full == "Anything else?" && m.bubble!.shown.isEmpty)
    }

    @Test func turnThatGrowsAfterItsBubbleFadedShowsOnlyTheNewWords() {
        let m = BuddyModel()
        var t = 100.0
        m.clock = { t }
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds * 60) { t += Self.frame; m.advance(pointer: .zero, now: t) }
        }
        m.say("Moved the review to Thursday.", live: true)
        run(10)
        #expect(m.bubble == nil)
        m.say("Moved the review to Thursday.", live: true)  // the final copy of the same turn
        #expect(m.bubble == nil)
        m.say("Moved the review to Thursday. I told the four people invited.", live: true)
        #expect(m.bubble?.page == "I told the four people invited.")
        // Much later, the same words are a new speech, shown in full.
        run(20)
        m.say("Moved the review to Thursday.", live: true)
        #expect(m.bubble?.page == "Moved the review to Thursday.")
    }

    @Test func settingsChangeReachesTheBubbleOnScreen() {
        let m = BuddyModel()
        m.say("Hello")
        m.bubbleSettings = BubbleSettings(size: 20, family: "serif", pace: .slow)
        #expect(m.bubble?.settings == m.bubbleSettings)
        m.say("Another one")
        #expect(m.bubble?.settings.size == 20)
    }

    /// A plain `say` (not Live) always shows its text in full, even repeated.
    @Test func plainSayNeverMergesOrDrops() {
        let m = BuddyModel()
        var t = 100.0
        m.clock = { t }
        m.say("Done.")
        for _ in 0..<600 { t += Self.frame; m.advance(pointer: .zero, now: t) }
        #expect(m.bubble == nil)
        m.say("Done.")
        #expect(m.bubble?.page == "Done.")
        m.say("Done. Opened Safari.")
        #expect(m.bubble?.page == "Done. Opened Safari." && m.bubble!.shown.isEmpty)
    }

    /// User words over an answer still being given (no interruption) are not
    /// shown, and the answer goes on growing without typing again.
    @Test func userWordsOverAnOpenAnswerDoNotRestartIt() {
        let m = BuddyModel()
        var t = 100.0
        m.clock = { t }
        m.say("I moved the review to Thursday.", live: true)
        for _ in 0..<30 { t += Self.frame; m.advance(pointer: .zero, now: t) }
        let typed = m.bubble!.shown.count
        m.transcript("wait", live: true)
        #expect(m.bubble?.style == .say)
        m.say("I moved the review to Thursday. And told everyone.", live: true)
        #expect(m.bubble?.page == "I moved the review to Thursday. And told everyone.")
        #expect(m.bubble!.shown.count == typed)  // nothing retyped
    }

    /// Wide glyphs hold far fewer characters per line than the estimate: the
    /// page is measured, so nothing is cut off and nothing is lost.
    @Test func wideTextIsMeasuredSoNothingIsLost() {
        let cjk = String(repeating: "東京の天気は晴れです。", count: 20)
        var b = Bubble(text: cjk, style: .say, settings: BubbleSettings(pace: .fast))
        let (pages, _) = play(&b, limit: 600)
        #expect(pages.count > 2)
        #expect(pages.allSatisfy { BubbleSettings().fits($0) })
        #expect(pages.joined() == cjk)
    }

    @Test func resizingRecutsThePageOnScreen() {
        let m = BuddyModel()
        m.say(Self.long)
        let small = m.bubble!.page
        m.bubbleSettings = BubbleSettings(size: 24)
        #expect(m.bubble!.page.count < small.count)
        #expect(m.bubbleSettings.fits(m.bubble!.page))
    }

    @Test func abbreviationIsNotASentenceEnd() {
        let text = "Bring a few things, e.g. a charger and a pen, and the printed tickets for the train tomorrow morning ok"
        let end = Bubble.firstPageEnd(Substring(text), max: 60, atLeast: 0)
        #expect(!String(text.prefix(end)).hasSuffix("e.g."))
    }

    /// New words during the end fade bring the bubble back without a jump.
    @Test func growingDuringFadeEasesBackIn() {
        var b = Bubble(text: "Moved the review.", style: .say)
        b.live = true
        while b.fading == nil { b.step(Self.frame) }
        for _ in 0..<6 { b.step(Self.frame) }
        let faded = b.opacity
        #expect(faded < 1)
        b.extend(to: "Moved the review. Told everyone.")
        #expect(abs(b.opacity - faded) < 0.05)
        #expect(b.fading == nil)
    }

    // MARK: - Second review: regressions

    /// A model whose clock and frames the test drives.
    final class Rig {
        let m = BuddyModel()
        var t = 100.0
        init() { m.clock = { [unowned self] in self.t } }
        func run(_ seconds: Double) {
            for _ in 0..<Int(seconds * 60) { t += BubbleTests.frame; m.advance(pointer: .zero, now: t) }
        }
        /// Runs until no bubble is left; every page shown, in order.
        func pages(limit: Double = 300) -> [String] {
            var out: [String] = []
            var left = limit
            while let b = m.bubble, left > 0 {
                if out.last != b.page { out.append(b.page) }
                run(0.05)
                left -= 0.05
            }
            return out
        }
    }

    /// A Live answer of several pages replaced by a notice on its first page:
    /// when the turn goes on, the pages the reader never saw still come.
    @Test func liveAnswerReplacedMidTurnLosesNoPage() {
        let r = Rig()
        r.m.say(Self.long, live: true)
        r.run(1)  // part of the first page typed
        let seen = r.m.bubble!.shownCount
        #expect(r.m.bubble!.hasMore && seen > 0)
        r.m.say("Reconnecting.")  // a notice, not Live
        r.run(0.5)
        r.m.say(Self.long + " OK.", live: true)
        let pages = r.pages()
        // The notice stays up first (not wiped by the next Live words)...
        #expect(pages.first == "Reconnecting.")
        // ...then the answer, from where the reader stopped: nothing skipped, nothing repeated.
        let unseen = String(Self.long.dropFirst(seen)).trimmingCharacters(in: .whitespaces) + " OK."
        #expect(pages.dropFirst().joined(separator: " ") == unseen)
    }

    /// The size changes while a page fades out to the next one: the page may
    /// grow, its new words are typed, nothing is skipped.
    @Test func restyleDuringPageFadeLosesNothing() {
        var b = Bubble(text: Self.long, style: .say, settings: BubbleSettings(size: 20, pace: .fast))
        while b.fading == nil { b.step(Self.frame) }
        b.step(Self.frame)
        #expect(b.hasMore)
        let before = b.page
        b.restyle(BubbleSettings(size: 11, pace: .fast))  // smaller: more fits on the page
        #expect(b.page.count > before.count)
        #expect(b.fading == nil && !b.typed)  // back to typing the new words
        var pages = [String]()
        var c = b
        while !c.expired {
            if pages.last != c.page { pages.append(c.page) }
            c.step(Self.frame)
        }
        #expect(pages.joined(separator: " ") == Self.long)
    }

    /// Bigger text on a fully typed page: cut again so it still fits; the
    /// rest moves on to the next page.
    @Test func restyleBiggerKeepsThePageInsideTheBubble() {
        var b = Bubble(text: Self.long, style: .say, settings: BubbleSettings(size: 11, pace: .fast))
        while !b.typed { b.step(Self.frame) }
        b.restyle(BubbleSettings(size: 24, pace: .fast))
        #expect(BubbleSettings(size: 24).fits(b.page))
        var pages = [b.page]
        while !b.expired {
            b.step(Self.frame)
            if pages.last != b.page { pages.append(b.page) }
        }
        #expect(pages.joined(separator: " ") == Self.long)
    }

    /// Two Live turns that say the same, or the second starts like the first:
    /// each is shown in full (the turn ended in between).
    @Test func newLiveTurnIsNeverReadAsTheSequelOfTheLastOne() {
        let r = Rig()
        r.m.say("Done.", live: true)
        r.m.endLiveTurn()  // final text of the turn
        r.run(10)
        #expect(r.m.bubble == nil)
        r.m.say("Done.", live: true)
        #expect(r.m.bubble?.page == "Done." && r.m.bubble!.shown.isEmpty)
        r.m.endLiveTurn()
        r.m.say("Done. Moving it to Friday.", live: true)  // while "Done." is still up
        #expect(r.m.bubble?.page == "Done. Moving it to Friday." && r.m.bubble!.shown.isEmpty)
    }

    /// The agent's voice picked up by the microphone comes back as user words:
    /// they never replace the answer being given. A real interruption does.
    @Test func echoedWordsNeverReplaceTheAnswer() {
        let r = Rig()
        r.m.say("I moved the review to Thursday at three.", live: true)
        r.run(0.3)
        r.m.transcript("moved the review", live: true)
        #expect(r.m.bubble?.style == .say)
        r.m.say("I moved the review to Thursday at three. Anything else?", live: true)
        #expect(r.m.bubble?.style == .say && r.m.bubble!.full.hasSuffix("Anything else?"))
        r.m.endLiveTurn(interrupted: true)
        r.m.transcript("wait, Friday", live: true)
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "wait, Friday")
    }

    /// After the turn ends, the user's next words (sent once) wait until the
    /// answer has been typed and read, then come up by themselves.
    @Test func nextTurnWordsWaitForTheAnswerToFinish() {
        let r = Rig()
        r.m.say("Booked. See you Friday.", live: true)
        r.m.endLiveTurn()
        r.m.transcript("thanks", live: true)
        #expect(r.m.bubble?.style == .say)
        r.run(2)  // typed (under a second), still being read
        #expect(r.m.bubble?.style == .say)
        r.run(2)
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "thanks")
    }

    /// A tool call longer than the bubble inside one turn: the turn goes on
    /// with only its new words.
    @Test func longPauseInsideOneTurnContinuesIt() {
        let r = Rig()
        r.m.say("Let me check your calendar.", live: true)
        r.run(25)
        #expect(r.m.bubble == nil)
        r.m.say("Let me check your calendar. You are free on Friday.", live: true)
        #expect(r.m.bubble?.page == "You are free on Friday.")
    }

    /// The brain sends the final text again (window slid): nothing new, nothing shown again.
    @Test func finalCopyAfterTheWindowSlidChangesNothing() {
        let r = Rig()
        let turn = (0..<200).map { "w\($0)" }.joined(separator: " ")
        let window = { (n: Int) in String(turn.prefix(n).suffix(400)) }
        r.m.say(window(500), live: true)
        r.m.say(window(560), live: true)
        let full = r.m.bubble!.full
        r.m.say(window(560), live: true)  // final=True copy
        #expect(r.m.bubble!.full == full)
        // `say` trims the ends; the window ended on a space.
        #expect(full == String(turn.prefix(560).suffix(460)).trimmingCharacters(in: .whitespaces))
    }

    static let unicode = (0..<40).map { i in
        ["famille 👨‍👩‍👧‍👦", "drapeau 🇫🇷", "café", "cafe\u{301}", "東京", "x\u{00A0}y", "ok."][i % 7]
    }.joined(separator: " ")

    @Test func unicodePagesJoinBackToTheInput() {
        var b = Bubble(text: Self.unicode, style: .say, settings: BubbleSettings(pace: .fast))
        let (pages, _) = play(&b, limit: 600)
        #expect(pages.count > 1)
        #expect(pages.allSatisfy { BubbleSettings().fits($0) })
        #expect(pages.joined(separator: " ").unicodeScalars.elementsEqual(Self.unicode.unicodeScalars))
    }

    /// The brain cuts its window in code points, maybe inside an emoji or
    /// before a combining accent: the merge still lines up.
    @Test func continuationAcrossACutGrapheme() {
        let scalars = Array(Self.unicode.unicodeScalars)
        func s(_ r: Range<Int>) -> String { var v = String.UnicodeScalarView(); v.append(contentsOf: scalars[r]); return String(v) }
        for end in stride(from: 420, to: scalars.count - 40, by: 7) {
            let old = s((end - 400)..<end), new = s((end + 25 - 400)..<(end + 25))
            let merged = Bubble.continuation(of: old, with: new)
            #expect(merged.map { Array($0.unicodeScalars) } == Array(scalars[(end - 400)..<(end + 25)]), "end \(end)")
        }
    }

    @Test func transcriptTailWithoutSpaces() {
        let b = Bubble(text: String(repeating: "東", count: 300), style: .transcript)
        #expect(b.page.hasPrefix("…") && b.page.count == BubbleSettings().pageChars + 1)
    }

    /// The frame the overlay gives the bubble holds what SwiftUI really draws
    /// for the fullest page, at every size and font (not just the measure).
    @MainActor @Test func overlayFrameHoldsTheDrawnPage() {
        for size in [11.0, 15, 19, 24] {
            for family in BubbleSettings.builtInFamilies.map(\.id) {
                let s = BubbleSettings(size: size, family: family, pace: .fast)
                var b = Bubble(text: Self.long + " " + Self.long, style: .say, settings: s)
                while !b.typed { b.step(Self.frame) }
                let view = NSHostingView(rootView: SpeechBubble(bubble: b, time: 0, tailOnLeft: true))
                let drawn = view.fittingSize
                #expect(drawn.height <= SpeechBubble.height(s) + 2, "\(family) \(size): \(drawn.height) > \(SpeechBubble.height(s))")
                #expect(drawn.width <= SpeechBubble.width(s) + 1, "\(family) \(size)")
            }
        }
    }

    /// The user's words change many times a second while they talk: one
    /// bubble, fully visible, never fading in again.
    @Test func userWordsUpdateInPlaceWithoutBlinking() {
        let r = Rig()
        r.m.transcript("wai", live: true)
        r.run(0.5)
        #expect(r.m.bubble?.opacity == 1)
        for words in ["wait", "wait a", "wait a sec"] {
            r.m.transcript(words, live: true)
            #expect(r.m.bubble?.opacity == 1 && r.m.bubble?.page == words)
            r.run(0.1)
        }
    }

    /// The user's last words, said while the answer still had pages to show,
    /// come up once it has shown them (they are not dropped).
    @Test func userWordsHeldBehindTheAnswerComeUpAfterIt() throws {
        let r = Rig()
        r.m.say(Self.long, live: true)
        r.m.endLiveTurn()  // turn_complete while the bubble still has pages
        r.m.transcript("and on Saturday?", live: true)  // sent once
        #expect(r.m.bubble?.style == .say)
        var lastAnswer: Bubble?
        var typedAt: Double?
        for _ in 0..<(120 * 60) {
            if let b = r.m.bubble, b.style == .say {
                lastAnswer = b
                if !b.hasMore, b.typed, typedAt == nil { typedAt = r.t }
            }
            r.t += Self.frame
            r.m.advance(pointer: .zero, now: r.t)
            if r.m.bubble?.style == .transcript { break }
        }
        // The answer's last page was typed, then left up long enough to read.
        let a = try #require(lastAnswer)
        let typed = try #require(typedAt)
        #expect(a.pageIndex > 0 && !a.hasMore)
        #expect(r.t - typed >= a.settings.holdSeconds(a.page) - 0.05)
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "and on Saturday?")
    }

    /// A new answer starts: the words held behind the old one are behind it too.
    @Test func heldWordsGiveWayToTheNextAnswer() {
        let r = Rig()
        r.m.say("Booked.", live: true)
        r.m.transcript("thanks", live: true)
        r.m.endLiveTurn()
        r.m.say("You're welcome.", live: true)
        #expect(r.m.pendingTranscript == nil)
        for _ in 0..<600 {
            r.run(1.0 / 60)
            #expect(r.m.bubble?.style != .transcript)
        }
    }

    /// The microphone hears the agent while it answers: those words are never
    /// shown, not during the answer, not after it.
    @Test func echoHeardDuringTheAnswerNeverShows() {
        let r = Rig()
        r.m.say("I moved the review to Thursday.", live: true)
        r.m.transcript("moved the review", live: true)
        #expect(r.m.pendingTranscript == nil)
        r.m.endLiveTurn()
        for _ in 0..<(15 * 60) {
            r.run(1.0 / 60)
            #expect(r.m.bubble?.style != .transcript)
        }
    }

    /// The user barges in after the turn ended, while pages are still up:
    /// their words come up at once, and nothing stale flashes first.
    @Test func interruptAfterTurnEndLetsTheWordsThrough() {
        let r = Rig()
        r.m.say(Self.long, live: true)
        r.m.endLiveTurn()
        r.m.transcript("no wait", live: true)  // held: the answer has pages to show
        #expect(r.m.bubble?.style == .say && r.m.pendingTranscript == "no wait")
        r.m.endLiveTurn(interrupted: true)
        // Words heard after the turn ended are the user's: kept, and shown at once.
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "no wait")
        r.run(0.2)
        r.m.transcript("no wait, Friday", live: true)
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "no wait, Friday")
    }

    /// "stop", said in one go before the brain reports the interruption: no
    /// words come after it, yet it is shown.
    @Test func shortBargeInBeforeTheInterruptionIsShown() {
        let r = Rig()
        r.m.say(Self.long, live: true)
        r.run(0.5)
        r.m.transcript("stop", live: true)  // while the answer is live: not shown yet
        #expect(r.m.bubble?.style == .say)
        r.m.endLiveTurn(interrupted: true)
        #expect(r.m.bubble?.style == .transcript && r.m.bubble?.page == "stop")
    }

    /// The next Live words of the answer never wipe a notice: the answer goes
    /// on behind it, then comes back from where the reader stopped, still Live.
    @Test func noticeIsNotWipedByTheNextLiveWords() throws {
        let r = Rig()
        r.m.say("Let me check your calendar.", live: true)
        r.run(0.4)
        let seen = try #require(r.m.bubble).shownCount
        r.m.say("Connection lost.")
        r.m.say("Let me check your calendar. You are free on Friday.", live: true)
        #expect(r.m.bubble?.page == "Connection lost." && r.m.bubble?.notice == true)
        r.m.say("Let me check your calendar. You are free on Friday. And Saturday.", live: true)
        #expect(r.m.bubble?.page == "Connection lost.")
        var answer: BuddyModel.Bubble?
        for _ in 0..<(20 * 60) {
            r.run(1.0 / 60)
            if let b = r.m.bubble, !b.notice { answer = b; break }
        }
        let a = try #require(answer)
        #expect(a.live && a.full.hasSuffix("And Saturday.") && a.consumed >= seen - 1)
        #expect(a.page.hasSuffix("You are free on Friday. And Saturday."))
        // Still the same turn: more words extend it.
        r.m.say("Let me check your calendar. You are free on Friday. And Saturday. Book it?", live: true)
        #expect(r.m.bubble?.full.hasSuffix("Book it?") == true && r.m.bubble?.notice == false)
    }

    /// The turn ends while the notice is up: the rest of the answer still comes after it.
    @Test func answerFinishedBehindANoticeStillComes() throws {
        let r = Rig()
        r.m.say("Booked the 7:40 flight.", live: true)
        r.m.say("Connection lost.")
        r.m.say("Booked the 7:40 flight. Confirmation sent by email.", live: true)
        r.m.endLiveTurn()
        let pages = r.pages()
        #expect(pages.first == "Connection lost.")
        #expect(pages.last?.hasSuffix("Confirmation sent by email.") == true)
    }

    /// A new answer that starts while a notice is up waits for it, in full.
    @Test func newAnswerWaitsForTheNotice() {
        let r = Rig()
        r.m.say("Reconnected.")
        r.m.say("Hello again.", live: true)
        #expect(r.m.bubble?.page == "Reconnected.")
        #expect(r.pages() == ["Reconnected.", "Hello again."])
    }

    /// Limit kept on purpose: after the turn ended there is no reliable sign of
    /// echo, so words heard then are the user's: kept and shown after the answer.
    @Test func wordsAfterTheTurnEndAreKeptAsTheUsers() {
        let r = Rig()
        r.m.say("See you Friday.", live: true)
        r.m.endLiveTurn()
        r.m.transcript("see you Friday", live: true)  // echo or the user: cannot tell
        let pages = r.pages()
        #expect(pages == ["See you Friday.", "see you Friday"])
    }

    /// A notice (not Live) comes up: words held from before do not follow it.
    @Test func noticeDropsHeldWords() {
        let r = Rig()
        r.m.say(Self.long, live: true)
        r.m.endLiveTurn()
        r.m.transcript("and Saturday?", live: true)
        r.m.say("Connection lost.")
        #expect(r.m.pendingTranscript == nil)
    }
}

/// The brain's Live events, through the session, to the bubble.
@MainActor @Suite struct LiveBubbleRoutingTests {
    func session() -> ClientSession {
        var cfg = SessionConfig()
        cfg.mode = .dryRun
        cfg.inputTap = false
        cfg.captureEnabled = false
        return ClientSession(config: cfg, overlay: OverlayController())
    }

    func send(_ s: ClientSession, _ type: String, _ data: JSONValue) { s.handle(Envelope(type: type, ts: 0, data: data)) }
    func agent(_ s: ClientSession, _ text: String, final: Bool = false) {
        send(s, EventType.liveTranscript, ["role": "agent", "text": .string(text), "final": .bool(final)])
    }

    @Test func finalTextEndsTheTurn() throws {
        let s = session()
        let m = try #require(s.overlay?.model)
        agent(s, "Done.")
        agent(s, "Done.", final: true)
        #expect(m.bubble?.live == false && m.lastSay == nil)
        agent(s, "Done. Moving it to Friday.")  // the next turn, while "Done." is still up
        #expect(m.bubble?.page == "Done. Moving it to Friday." && m.bubble!.shown.isEmpty)
    }

    @Test func growingTextExtendsTheBubble() throws {
        let s = session()
        let m = try #require(s.overlay?.model)
        agent(s, "Sure. I opened")
        agent(s, "Sure. I opened your calendar.")
        #expect(m.bubble?.full == "Sure. I opened your calendar." && m.bubble!.live)
    }

    @Test func interruptionLetsTheUserWordsThrough() throws {
        let s = session()
        let m = try #require(s.overlay?.model)
        agent(s, "I moved the review to Thursday at three.")
        send(s, EventType.liveTranscript, ["role": "user", "text": "wait"])
        #expect(m.bubble?.style == .say)  // echo, or not yet a barge-in
        send(s, EventType.liveActivity, ["who": "agent", "active": false, "interrupted": true])
        // The words that cut it off come up at once, though none follow.
        #expect(m.bubble?.style == .transcript && m.bubble?.page == "wait")
        send(s, EventType.liveTranscript, ["role": "user", "text": "wait, Friday"])
        #expect(m.bubble?.style == .transcript && m.bubble?.page == "wait, Friday")
    }

    @Test func liveOffEndsTheTurn() throws {
        let s = session()
        let m = try #require(s.overlay?.model)
        agent(s, "Checking.")
        send(s, EventType.liveState, ["on": false])
        #expect(m.bubble?.live == false)
    }
}
