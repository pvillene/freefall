import AppKit
import SwiftUI

/// How speech bubbles look and pace (Settings > General > Speech bubbles).
public struct BubbleSettings: Equatable, Sendable {
    /// Built-in families and their names in Settings; any other value is an
    /// installed font family name.
    public static let builtInFamilies: [(id: String, title: String)] = [
        ("system", "System"), ("rounded", "Rounded"), ("serif", "Serif"), ("monospaced", "Monospaced"),
    ]
    public static let sizes: ClosedRange<Double> = 11...24
    public static let defaultSize = 15.0, defaultFamily = "system"

    public enum Pace: String, CaseIterable, Sendable {
        case slow, normal, fast
        /// Characters typed per second.
        public var charsPerSecond: Double { self == .slow ? 18 : self == .fast ? 55 : 30 }
        /// Reading speed, words per minute: how long a page stays up.
        public var wordsPerMinute: Double { self == .slow ? 150 : self == .fast ? 280 : 200 }
    }

    public var size: Double
    public var family: String
    public var pace: Pace

    public init(size: Double = BubbleSettings.defaultSize, family: String = BubbleSettings.defaultFamily, pace: Pace = .normal) {
        self.size = min(Self.sizes.upperBound, max(Self.sizes.lowerBound, size.isFinite ? size : Self.defaultSize))
        let f = family.trimmingCharacters(in: .whitespaces)
        self.family = f.isEmpty ? Self.defaultFamily : f
        self.pace = pace
    }

    var font: Font { Font(metrics.font) }
    var lineSpacing: CGFloat { CGFloat(size * Theme.Bubble.lineSpacing) }

    /// Width of the text column: grows with the size, but slower, so bigger
    /// text holds fewer words per line and per page.
    var textWidth: CGFloat {
        min(Theme.Bubble.maxWidth, (Theme.Bubble.baseWidth + Theme.Bubble.widthPerPoint * CGFloat(size)).rounded())
    }

    /// Height of a full page of text (`Theme.Bubble.lines` lines).
    var pageHeight: CGFloat { metrics.pageHeight }

    /// Characters one page holds: a first guess from the average glyph width
    /// (in em); `fits` measures the real thing.
    var pageChars: Int {
        let em = family == "monospaced" ? 0.62 : 0.53
        return max(40, Int(Double(textWidth) / (size * em)) * Theme.Bubble.lines)
    }

    /// Whether `text` fits on one page, measured with the real font.
    func fits(_ text: String) -> Bool { measure(text) <= pageHeight + 1 }

    func measure(_ text: String) -> CGFloat {
        Self.height(of: text, font: metrics.font, lineSpacing: lineSpacing, width: textWidth)
    }

    static func height(of text: String, font: NSFont, lineSpacing: CGFloat, width: CGFloat) -> CGFloat {
        let para = NSMutableParagraphStyle()
        para.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: para])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading]).height
    }

    /// Seconds a fully typed page stays up before the next page or the fade.
    /// Reading starts while it types, so half the typing time counts.
    public func holdSeconds(_ page: String) -> Double {
        let words = Double(page.split(whereSeparator: \.isWhitespace).count)
        let typing = Double(page.count) / pace.charsPerSecond
        return max(2.0, 0.6 + words * 60 / pace.wordsPerMinute - typing / 2)
    }

    // MARK: - Font and page height, looked up once per size and family

    struct Metrics {
        let font: NSFont
        let pageHeight: CGFloat
    }

    private struct MetricsKey: Hashable { let size: Double, family: String }
    private static let metricsLock = NSLock()
    nonisolated(unsafe) private static var metricsCache: [MetricsKey: Metrics] = [:]

    var metrics: Metrics {
        let key = MetricsKey(size: size, family: family)
        Self.metricsLock.lock()
        defer { Self.metricsLock.unlock() }
        if let m = Self.metricsCache[key] { return m }
        let font = Self.resolveFont(size: size, family: family)
        let reference = Array(repeating: "Ag", count: Theme.Bubble.lines).joined(separator: "\n")
        let m = Metrics(font: font, pageHeight: ceil(Self.height(of: reference, font: font, lineSpacing: lineSpacing, width: textWidth)))
        Self.metricsCache[key] = m
        return m
    }

    /// The font the bubble draws and measures with. An installed family is
    /// looked up by family name (medium weight when it has one); a family that
    /// is gone falls back to the system font.
    static func resolveFont(size: Double, family: String) -> NSFont {
        let system = NSFont.systemFont(ofSize: size, weight: .medium)
        func design(_ d: NSFontDescriptor.SystemDesign) -> NSFont {
            system.fontDescriptor.withDesign(d).flatMap { NSFont(descriptor: $0, size: size) } ?? system
        }
        switch family {
        case "system": return system
        case "rounded": return design(.rounded)
        case "serif": return design(.serif)
        case "monospaced": return design(.monospaced)
        default:
            return NSFontManager.shared.font(withFamily: family, traits: [], weight: 6, size: size)
                ?? NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) ?? system
        }
    }
}

extension BuddyModel {
    /// A speech bubble. Long text is shown as several pages, one after the
    /// other, cut at sentence ends (else word ends) and measured to fit. Each
    /// page types on at the chosen pace, stays up long enough to read, then
    /// gives way to the next. Text that grows (Live sends the whole turn so
    /// far each time) extends the bubble instead of starting it again.
    /// Stepped by `BuddyModel.advance`.
    public struct Bubble: Equatable {
        public enum Style: Equatable { case transcript, say }

        public let style: Style
        public internal(set) var settings: BubbleSettings
        /// Everything received so far.
        public internal(set) var full: String
        /// Characters of `full` before the page on screen.
        var consumed = 0
        /// The page on screen, and whether text follows it.
        public internal(set) var page = ""
        public internal(set) var hasMore = false
        /// Pages shown before this one.
        public internal(set) var pageIndex = 0
        /// Characters of `page` typed so far.
        var revealed: Double = 0
        var hold: Double = 0
        var age: Double = 0
        /// Seconds into the fade out (page change or end), nil when not fading,
        /// and how long that fade lasts (fixed when it starts: no jump).
        var fading: Double?
        var fadeLength = Theme.Bubble.fadeOut
        /// Reduce Motion: no typing.
        var instant = false
        /// A Live turn still being spoken: later text of the turn continues it.
        var live = false
        /// The user cut this Live answer off: their words may replace it.
        var cutOff = false
        /// Freefall's own words (not Live): a Live answer waits behind it.
        var notice = false

        init(text: String, style: Style, settings: BubbleSettings = BubbleSettings(), skip: Int = 0) {
            self.style = style
            self.settings = settings
            self.full = text
            self.consumed = min(max(0, skip), text.count)
            layout()
        }

        /// What the view shows.
        public var shown: String { style == .say && !instant ? String(page.prefix(Int(revealed))) : page }
        var typed: Bool { instant || revealed >= Double(page.count) }
        /// Characters of `full` the reader has seen (earlier pages, and what is typed of this one).
        var shownCount: Int { consumed + shown.count }
        var expired: Bool { style == .say && !hasMore && (fading ?? 0) >= fadeLength }

        public var opacity: Double {
            let inOp = min(1, age / fadeInLength)
            guard let f = fading else { return inOp }
            return inOp * max(0, 1 - f / fadeLength)
        }

        var fadeInLength: Double { pageIndex == 0 ? Theme.Bubble.fadeIn : Theme.Bubble.pageFade }

        /// The text grew (or was sent again): keep typing from where it is.
        mutating func extend(to text: String) {
            guard text != full else { return }
            full = text
            relayout { $0.layout() }
        }

        /// Other text in the same bubble (the user's words as they change):
        /// laid out again, no fade in, no retyping.
        mutating func retext(_ text: String) {
            guard text != full else { return }
            full = text
            consumed = 0
            layout()
        }

        /// New size, font or pace: cut the page on screen again for it. The cut
        /// may fall before what is typed (bigger text): the rest goes to the
        /// next page, so nothing spills out of the bubble and nothing is lost.
        mutating func restyle(_ s: BubbleSettings) {
            guard s != settings else { return }
            settings = s
            relayout { $0.layout(atLeast: 0) }
        }

        /// Lays the page out again; if it grew while fading out, the new words
        /// would never be typed: stop the fade and ease back in from where it got.
        mutating func relayout(_ lay: (inout Bubble) -> Void) {
            let before = page
            lay(&self)
            guard page != before else { return }
            hold = 0
            if fading != nil, !typed {
                let op = opacity
                fading = nil
                age = op * fadeInLength
            }
        }

        mutating func step(_ dt: Double) {
            if style == .transcript {
                if age < Theme.Bubble.fadeIn { age += dt }  // then nothing changes: nothing to publish
                return
            }
            age += dt
            if instant { revealed = Double(page.count) }
            if let f = fading {
                fading = f + dt
                if hasMore, f + dt >= fadeLength { nextPage() }
                return
            }
            if !typed {
                revealed = min(Double(page.count), revealed + dt * settings.pace.charsPerSecond)
                return
            }
            hold += dt
            if hold >= settings.holdSeconds(page) {
                fading = 0
                fadeLength = hasMore ? Theme.Bubble.pageFade : Theme.Bubble.fadeOut
            }
        }

        mutating func nextPage() {
            consumed += page.count
            pageIndex += 1
            revealed = 0
            hold = 0
            age = 0
            fading = nil
            layout(atLeast: 0)
        }

        /// Cuts the page on screen from what follows `consumed`. `atLeast`:
        /// never shorter than this (default: what is already typed).
        mutating func layout(atLeast: Int? = nil) {
            consumed += full.dropFirst(consumed).prefix(while: Self.breaks).count
            let rest = Substring(full.dropFirst(consumed))
            if style == .transcript {
                page = Self.tail(rest, max: settings.pageChars)
                hasMore = false
                revealed = Double(page.count)
                return
            }
            let floor = Swift.max(1, atLeast ?? Int(revealed.rounded(.up)))
            var end = Self.firstPageEnd(rest, max: settings.pageChars, atLeast: floor)
            // Too tall for the real font (wide glyphs, CJK, emoji): cut earlier,
            // at a word end if there is one, never under `floor`.
            let chars = Array(rest)
            while end > floor, !settings.fits(String(chars[..<end])) {
                let space = (floor..<end).last { Self.breaks(chars[$0]) && $0 < end - 1 }
                end = space ?? Swift.max(floor, end - Swift.max(1, end / 10))
            }
            page = Self.trimBreaks(rest.prefix(end))
            hasMore = rest.dropFirst(end).contains { !Self.breaks($0) }
            revealed = min(revealed, Double(page.count))
        }

        /// A place a page may end: white space, but not a no-break space.
        static func breaks(_ c: Character) -> Bool { c.isWhitespace && !"\u{00A0}\u{2007}\u{202F}\u{2060}".contains(c) }

        /// Where the first page of `text` ends: at most `max` characters, at a
        /// sentence end past the first third of the page (else a word end), and
        /// never before `atLeast`. "e.g. word" is not a sentence end: the next
        /// word must not start in lower case.
        static func firstPageEnd(_ text: Substring, max: Int, atLeast: Int) -> Int {
            let chars = Array(text)
            guard chars.count > max else { return chars.count }
            let floor = Swift.max(atLeast, 1)
            let limit = Swift.max(max, floor)
            func ok(_ n: Int) -> Bool { n >= floor && n <= limit && n <= chars.count }
            var n = limit
            while n > max / 3 {
                if ok(n), ".!?…".contains(chars[n - 1]), n == chars.count || breaks(chars[n]),
                   !(chars[n...].first { !$0.isWhitespace }?.isLowercase ?? false) { return n }
                n -= 1
            }
            n = limit
            while n >= floor {
                if n < chars.count, breaks(chars[n]) { return n }
                n -= 1
            }
            return Swift.min(limit, chars.count)
        }

        /// `text` without the breaking white space at its ends (no-break spaces stay).
        static func trimBreaks(_ text: Substring) -> String {
            String(text.drop(while: breaks).reversed().drop(while: breaks).reversed())
        }

        /// The end of `text`, at most `max` characters, starting at a word.
        static func tail(_ text: Substring, max: Int) -> String {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard t.count > max else { return t }
            let end = t.suffix(max)
            let word = end.firstIndex(where: breaks).map { end[$0...] } ?? end
            return "…" + word.trimmingCharacters(in: .whitespaces)
        }

        /// `new` read as the same speech as `old`, grown: the merged text, or
        /// nil for a different speech. Handles a sender that only keeps the
        /// last N code points (the window slides, so `new` starts later, maybe
        /// inside an emoji): compared and joined by Unicode scalars, the unit
        /// the brain cuts in, so a cut grapheme still lines up.
        static func continuation(of old: String, with new: String) -> String? {
            if new == old { return old }
            let o = Array(old.unicodeScalars), n = Array(new.unicodeScalars)
            guard !o.isEmpty else { return new }
            // k: scalars of `old` before `new` starts. 0 is a plain prefix; a
            // slid window must overlap by at least 30 scalars.
            let minOverlap = Swift.min(30, o.count)
            for k in 0...(o.count - minOverlap) {
                let overlap = o.count - k
                guard overlap <= n.count, k == 0 || overlap >= minOverlap else { continue }
                if n[0..<overlap].elementsEqual(o[k...]) {
                    var v = String.UnicodeScalarView()
                    v.append(contentsOf: o)
                    v.append(contentsOf: n[overlap...])
                    return String(v)
                }
            }
            return nil
        }
    }
}
