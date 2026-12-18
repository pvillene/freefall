import AppKit
import Combine
import FreefallCore
import QuartzCore
import SwiftUI

/// State of the companion and everything around it (label pill, bubble,
/// confirmation pill, ink). Positions are Quartz global points. Advanced at
/// 60 Hz by `OverlayController`; views read `pose` and the published fields.
public final class BuddyModel: ObservableObject {
    public struct Pose: Equatable {
        public var tip: CGPoint = .zero
        public var tilt: Double = 0
        public var scale: Double = 1
        public var breath: Double = 0  // 0...1
        public var trail: [TrailDot] = []
        public var shake: CGFloat = 0
        public var time: Double = 0
    }

    public struct TrailDot: Equatable, Identifiable {
        public var id: Int
        public var point: CGPoint
        public var size: CGFloat
        public var alpha: Double
    }

    public struct Confirm: Equatable {
        public var id: String
        public var summary: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        /// The brain offers "Allow & remember" (an MCP tool call it may stop asking for).
        public var rememberable = false
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    /// A drawing on the overlay. Shapes: circle, rect (inspect), highlight,
    /// arrow (from `rect.origin` to `end`), label (a bubble next to `rect`),
    /// text. Fades out over its last `fade` seconds.
    public struct Ink: Identifiable, Equatable {
        public var id = UUID()
        public var shape: String
        public var rect: CGRect  // global points
        public var color: Color
        public var until: Double
        public var text: String?
        /// Arrow head, global points.
        public var end: CGPoint?
        /// Draw only inside these rects (the target app's windows, global
        /// points); nil draws anywhere.
        public var clip: [CGRect]?
        public var fade: Double = 0.8

        public func opacity(at t: Double) -> Double {
            guard fade > 0 else { return t < until ? 1 : 0 }
            return max(0, min(1, (until - t) / fade))
        }
    }

    /// How long Guide ink and points stay up (seconds), fading at the end.
    public static let guideInkSeconds = 6.0

    @Published public var state: BuddyState = .idle
    @Published public var labelText: String = ""
    @Published public private(set) var pose = Pose()
    @Published public var bubble: Bubble?
    /// Size, font and pace of speech bubbles (Settings > General).
    @Published public var bubbleSettings = BubbleSettings() {
        didSet { bubble?.restyle(bubbleSettings) }
    }
    /// The Live answer whose bubble went (faded, or replaced) while its turn
    /// was still open: all its text, how much of it the reader saw, and when.
    /// Its next words continue from there instead of typing it all again.
    /// Cleared when the turn ends (`endLiveTurn`).
    var lastSay: (text: String, shown: Int, gone: Double)?
    /// The rest of an answer that a notice covered while its turn ended:
    /// shown, not as Live, once the notice has gone.
    var deferredAnswer: (text: String, shown: Int)?
    /// The user's latest Live words heard while an answer was being given.
    /// Not shown then (it is usually the agent's own voice); shown if the
    /// user turns out to have cut the answer off (`endLiveTurn(interrupted:)`),
    /// since a short barge-in ("stop") may send no words after that.
    var droppedTranscript: String?
    /// How long a gone bubble still counts as the same turn, should the end
    /// of the turn never arrive (seconds; long enough for a slow tool call).
    static let continuationWindow = 60.0
    /// The user's latest Live words, held while an answer still has text to
    /// show; they come up as soon as it has shown it all.
    var pendingTranscript: String?
    @Published public var confirm: Confirm?
    @Published public var micLevel: Double = 0
    @Published public var ink: [Ink] = []
    @Published public var visible = true
    @Published public private(set) var burstStart: Double?
    @Published public private(set) var ripple: (point: CGPoint, time: Double)? {
        didSet {}
    }

    public var followPointer = true
    /// Global frame of the visible pill (for click routing), set by the view.
    public var pillRect: CGRect?
    public var onStop: (() -> Void)?
    public var onConfirm: ((String, Bool) -> Void)?
    /// (id, approved, remember); set by ClientSession. Without it, onConfirm.
    public var onConfirmReply: ((String, Bool, Bool) -> Void)?

    var flight: Flight?
    var landing: [(Double, () -> Void)] = []
    var velocity = CGPoint.zero
    var lastAdvance: Double = 0
    var lastStateChange: Double = 0
    var errorStart: Double?
    var stateReset: Double?
    var rawLevel: Double = 0

    public init() {
        let p = Displays.pointer
        pose.tip = CGPoint(x: p.x + Theme.Buddy.restOffset.width, y: p.y + Theme.Buddy.restOffset.height)
    }

    public static var now: Double { CACurrentMediaTime() }

    // MARK: - Commands from the session

    public func setLabel(_ label: String, detail: String? = nil) {
        let s = BuddyState(label: label)
        set(state: s, text: s == .working ? String((detail ?? label).prefix(28)) : (s == .idle ? "" : label))
    }

    public func set(state s: BuddyState, text: String? = nil) {
        let changed = s != state
        state = s
        labelText = text ?? s.word
        if changed {
            lastStateChange = Self.now
            Announcer.shared.announce("Freefall is \(labelText.isEmpty ? "idle" : labelText)")
        }
        errorStart = s == .error ? Self.now : nil
        if s == .done { burstStart = Self.now }
        stateReset = (s == .error || s == .done) ? Self.now + 4 : nil
        if s != .waiting, let c = confirm {
            // Never drop a pending confirmation silently: the brain is blocked
            // on the reply. Leaving the waiting state answers no.
            confirm = nil
            cancelPreview()  // the previewed line will not run
            reply(c.id, false, false)
        }
    }

    /// A few plain words on the pill: 40 characters at most, never cut mid-word.
    public func showError(_ text: String) { set(state: .error, text: CompanionNotice.fit(text)) }

    /// Speak `text` in a new bubble.
    ///
    /// `live`: the text is the whole Live turn so far, sent again as it
    /// grows. Text that continues the bubble on screen extends it (no
    /// retyping from the start); text that continues one that went (faded,
    /// or replaced by a notice) shows only what the reader has not seen.
    public func say(_ text: String, live: Bool = false) { show(text, style: .say, live: live) }

    /// The user's words. Live: not over an answer the agent is still giving
    /// (or still has pages of), unless the user cut it off: what arrives
    /// then is the agent's own voice picked up by the microphone.
    public func transcript(_ text: String, live: Bool = false) { show(text, style: .transcript, live: live) }

    /// The Live turn ended (its final text came, the user interrupted it, or
    /// Live stopped): the next Live text is a new answer, never its sequel.
    /// Interrupted: the user cut the answer off (even one whose turn had
    /// already ended but still has pages up): their words may now replace it.
    ///
    /// There is no reliable sign of echo once the turn has ended (the voice
    /// may still be playing, and the client cannot tell its own voice from
    /// the user's), so words heard after this are kept as the user's.
    public func endLiveTurn(interrupted: Bool = false) {
        // The user's words from before this: kept for an interruption, where
        // they are what cut the answer off.
        let dropped = droppedTranscript ?? pendingTranscript
        droppedTranscript = nil
        // An answer a notice covered: its unseen rest still comes after the notice.
        if !interrupted, bubble?.notice == true, let l = lastSay, l.text.count > l.shown {
            deferredAnswer = (l.text, l.shown)
        } else if interrupted {
            deferredAnswer = nil
        }
        lastSay = nil
        pendingTranscript = nil
        guard var b = bubble, b.style == .say, b.live || interrupted else { return }
        b.live = false
        if interrupted {
            b.cutOff = true
            bubble = b
            // The words that cut it off, if they all came before this.
            if let words = dropped { show(words, style: .transcript, live: true) }
            return
        }
        bubble = b
    }

    func show(_ text: String, style: Bubble.Style, live: Bool) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if live, style == .transcript, let b = bubble, holdsTranscript(b) {
            // While the answer is still being given, what the microphone hears
            // is the agent's own voice: dropped. After it, the user's next
            // words wait until the answer has been shown and read.
            if b.live { droppedTranscript = t } else { pendingTranscript = t }
            return
        }
        pendingTranscript = nil  // something newer to show than those words
        if style == .transcript { droppedTranscript = nil }
        // The user's words grow or change: same bubble, no fade in again.
        if var b = bubble, style == .transcript, b.style == .transcript {
            b.retext(t)
            bubble = b
            return
        }
        if var b = bubble, live, b.style == style, b.live, let merged = Bubble.continuation(of: b.full, with: t) {
            b.extend(to: merged)
            bubble = b
            return
        }
        // A notice is up: the Live answer goes on behind it, and comes back
        // (from where the reader stopped) once the notice has gone.
        if live, style == .say, let b = bubble, b.notice {
            if let last = lastSay, let merged = Bubble.continuation(of: last.text, with: t) {
                lastSay = (merged, last.shown, clock())
            } else {
                lastSay = (t, 0, clock())  // a new answer, nothing of it seen yet
                deferredAnswer = nil
            }
            return
        }
        // A Live answer replaced mid-turn: remember what the reader saw of it.
        if let b = bubble, b.style == .say, b.live {
            lastSay = (b.full, b.shownCount, clock())
        }
        guard live else {
            var n = makeBubble(t, style: style)
            n.notice = style == .say
            bubble = n
            return
        }
        if style == .say, let last = lastSay, clock() - last.gone < Self.continuationWindow,
           let merged = Bubble.continuation(of: last.text, with: t) {
            if merged.count <= last.shown { return }  // nothing the reader has not seen
            bubble = makeBubble(merged, style: style, skip: last.shown, live: true)
            lastSay = nil
            return
        }
        bubble = makeBubble(t, style: style, live: live && style == .say)
    }

    /// The notice went: bring back the answer it covered, from where the
    /// reader stopped (still Live if its turn is still open).
    func resumeAfterNotice(now t: Double) {
        if let d = deferredAnswer {
            deferredAnswer = nil
            bubble = makeBubble(d.text, style: .say, skip: d.shown)
        } else if let l = lastSay, l.text.count > l.shown, t - l.gone < Self.continuationWindow {
            lastSay = nil
            bubble = makeBubble(l.text, style: .say, skip: l.shown, live: true)
        }
    }

    /// Whether the user's Live words wait behind this bubble: an answer the
    /// user did not cut off, still being given, or not yet shown and read
    /// (until its last page starts to fade).
    func holdsTranscript(_ b: Bubble) -> Bool {
        b.style == .say && !b.cutOff && (b.live || b.hasMore || b.fading == nil)
    }

    func makeBubble(_ text: String, style: Bubble.Style, skip: Int = 0, live: Bool = false) -> Bubble {
        var b = Bubble(text: text, style: style, settings: bubbleSettings, skip: skip)
        b.instant = Theme.Motion.reduce
        b.live = live
        return b
    }

    /// Who answered the confirmation pill; logged with every approval.
    public enum ConfirmSource: String, Sendable {
        case click, key
        case accessibility = "accessibility action"
        case program  // Freefall itself: a time-out, a state change, a demo
    }

    /// No approval counts in the first `approveSettle` seconds of a pill: an
    /// input already on its way (a Return from the agent's typed line, a
    /// click near where the pill appears) cannot press it.
    public static let approveSettle = 0.5
    var clock: () -> Double = { BuddyModel.now }
    /// Why the input being handled now cannot be the user's (it was posted
    /// by Freefall, or the executor is acting), or nil.
    var injectedReason: () -> String? = { BuddyModel.liveInjectedReason() }
    /// Local log lines (approvals and ignored approvals, with their source).
    public var onLog: ((String) -> Void)?

    static func liveInjectedReason() -> String? {
        if let e = (NSApp as NSApplication?)?.currentEvent, InjectedInput.isOurs(e.cgEvent) {
            return "the event was posted by Freefall"
        }
        return InjectedInput.shared.posting ? "Freefall was posting input" : nil
    }

    /// Why this approval does not count, or nil.
    static func approvalRefusal(sinceShown: Double, injected: String?) -> String? {
        if sinceShown < approveSettle { return "it came less than \(approveSettle) s after the pill appeared" }
        return injected
    }

    public func requestConfirm(id: String, summary: String, countdown: Double, remember: Bool = false) {
        confirm = Confirm(id: id, summary: summary, total: max(1, countdown), start: clock(), rememberable: remember)
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Freefall wants to \(summary.lowercased()) in \(Int(countdown)) seconds", high: true)
    }

    /// A "no" always counts. A "yes" counts only from the user: never in the
    /// first `approveSettle` seconds, never from input Freefall posted.
    /// `remember`: "Allow & remember" (counts only with a yes, and only when
    /// the brain offered it). It follows the same rules as a yes.
    public func answerConfirm(_ approved: Bool, source: ConfirmSource = .program, remember: Bool = false) {
        guard let c = confirm else { return }
        let remember = approved && remember && c.rememberable
        if approved {
            if let why = Self.approvalRefusal(sinceShown: clock() - c.start, injected: injectedReason()) {
                onLog?("confirmation \(c.id): approval by \(source.rawValue) ignored: \(why)")
                return
            }
            onLog?("confirmation \(c.id) approved\(remember ? " and remembered" : "") (\(source.rawValue))")
        }
        confirm = nil
        if !approved { cancelPreview() }  // declined or timed out: the previewed line will not run
        reply(c.id, approved, remember)
        set(state: approved ? .working : .idle)
    }

    private func reply(_ id: String, _ approved: Bool, _ remember: Bool) {
        if let r = onConfirmReply { r(id, approved, remember) } else { onConfirm?(id, approved) }
    }

    public func hoverConfirm(_ inside: Bool) {
        guard var c = confirm else { return }
        let t = Self.now
        if inside, c.hoverStart == nil { c.hoverStart = t }
        if !inside, let h = c.hoverStart { c.pausedFor += t - h; c.hoverStart = nil }
        confirm = c
    }

    public func setMicLevel(_ level: Double) { rawLevel = min(1, max(0, level)) }

    public func draw(_ i: Ink) {
        ink.append(i)
        if ink.count > 24 { ink.removeFirst(ink.count - 24) }
    }

    /// `clear`, and Esc: every drawing goes at once.
    public func clearInk() {
        if !ink.isEmpty { ink.removeAll() }
        holdUntil = nil
        tracePath = nil
    }

    /// While set and in the future, the companion stays where it landed
    /// instead of following the pointer (a Guide point).
    public private(set) var holdUntil: Double?

    /// Guide: fly to a target and stay there for `hold` seconds. The user's
    /// real pointer never moves: only the overlay does.
    public func point(to target: CGPoint, hold: Double = BuddyModel.guideInkSeconds) {
        fly(to: target)
        holdUntil = Self.now + hold + (flight?.duration ?? 0)
    }

    /// The current flight (or where it parked) is a gate preview: nothing was
    /// clicked, so it lands with no ripple and `cancelPreview` takes it back.
    public private(set) var previewing = false
    /// Whether the current flight ends with a click ripple.
    var flightRipples = true

    /// The gate is deciding a line that acts at `target`: fly there now, as
    /// feedback only. No ripple on landing; the line itself, if it comes,
    /// flies again with the normal `fly(to:)`.
    public func preview(to target: CGPoint) {
        fly(to: target)
        flightRipples = false
        previewing = true
    }

    /// The previewed line will not run (blocked, declined, timed out, stopped,
    /// or dropped by the brain): end the flight and go back to the pointer,
    /// instead of staying parked on a target nothing acts on. No ripple.
    public func cancelPreview(pointer: CGPoint = Displays.pointer) {
        guard previewing else { return }
        previewing = false
        holdUntil = nil
        let home = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
        var p = pose
        p.trail = []
        p.tilt = 0
        p.scale = 1
        if Theme.Motion.reduce {
            p.tip = home
            flight = nil
        } else {
            flight = Flight.plan(from: p.tip, to: home, at: Self.now)
        }
        pose = p
        flightRipples = false
    }

    /// Fly the tip to a global point; `then` runs 50 ms after landing (the click).
    public func fly(to target: CGPoint, then: (() -> Void)? = nil) {
        let t = Self.now
        holdUntil = nil
        previewing = false
        flightRipples = true
        if Theme.Motion.reduce {
            pose.tip = target
            flight = nil
            if let then { landing.append((t + 0.15, then)) }
            return
        }
        flight = Flight.plan(from: pose.tip, to: target, at: t)
        if let then, let f = flight { landing.append((f.startTime + f.duration + 0.05, then)) }
    }

    /// Ink: fly to the start of `points`, then move along them for `duration`
    /// seconds, like a hand holding the pen. Returns when the ink starts
    /// (seconds from now). Reduce Motion: no flight, no trace, 0.
    @discardableResult
    public func trace(_ points: [CGPoint], duration: Double) -> Double {
        guard let first = points.first, !Theme.Motion.reduce else { return 0 }
        fly(to: first)
        let t = Self.now
        let begin = (flight.map { $0.startTime + $0.duration } ?? t) + 0.05
        tracePath = (points, begin, duration)
        holdUntil = begin + duration + 1.5
        return begin - t
    }

    var tracePath: (points: [CGPoint], start: Double, duration: Double)?

    /// Async variant for the executor: returns once the Drop has landed.
    public func flyAndLand(to target: CGPoint) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { self.fly(to: target) { c.resume() } }
        }
    }

    public func clickRipple(at p: CGPoint) { ripple = (p, Self.now) }

    // MARK: - Frame step

    public func advance(pointer: CGPoint, now t: Double = BuddyModel.now) {
        let dt = lastAdvance == 0 ? 1.0 / 60 : min(0.05, t - lastAdvance)
        lastAdvance = t
        var p = pose
        p.time = t
        // mic level: 40 ms attack, 180 ms release
        let tau = rawLevel > micLevel ? 0.04 : 0.18
        let lv = micLevel + (rawLevel - micLevel) * (1 - exp(-dt / tau))
        if abs(lv - micLevel) > 0.002 { micLevel = lv }

        if let tr = tracePath, t >= tr.start, flight.map({ $0.finished(at: t) }) ?? true {
            flight = nil  // landed on the pen's start
            let done = t >= tr.start + tr.duration
            p.tip = (done ? tr.points.last : Polyline.point(tr.points, at: (t - tr.start) / max(tr.duration, 0.01))) ?? p.tip
            p.trail = []
            p.tilt = 0
            p.scale = 1
            if done { tracePath = nil }
        } else if let f = flight {
            let pz = f.pose(at: t)
            p.tip = pz.point
            p.tilt = pz.tilt
            p.scale = pz.scale
            p.trail = f.trail(at: t).enumerated().map { TrailDot(id: $0.offset, point: $0.element.0, size: $0.element.1, alpha: $0.element.2) }
            if f.finished(at: t) {
                flight = nil
                p.trail = []
                p.tilt = 0
                p.scale = 1
                if flightRipples { clickRipple(at: f.end) }
            }
        } else if followPointer && state != .working && state != .waiting && !(holdUntil.map { t < $0 } ?? false) {
            // Critically-damped-ish spring toward pointer + rest offset.
            let target = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
            let k = 120.0, damp = 2 * sqrt(k) * 0.72
            let ax = k * (target.x - p.tip.x) - damp * velocity.x
            let ay = k * (target.y - p.tip.y) - damp * velocity.y
            velocity = CGPoint(x: velocity.x + ax * dt, y: velocity.y + ay * dt)
            p.tip = CGPoint(x: p.tip.x + velocity.x * dt, y: p.tip.y + velocity.y * dt)
            p.trail = []
        }
        // landing callbacks
        if !landing.isEmpty {
            let due = landing.filter { $0.0 <= t }
            landing.removeAll { $0.0 <= t }
            due.forEach { $0.1() }
        }
        // idle breathing 2 s after the last state change
        if !Theme.Motion.reduce, flight == nil, t - lastStateChange > 2 {
            p.breath = (1 - cos(2 * .pi * (t - lastStateChange - 2) / Theme.Buddy.breathPeriod)) / 2
        } else {
            p.breath = 0
        }
        // error shake: 3 cycles, 6 pt, 0.4 s
        if let e = errorStart, t - e < 0.4, !Theme.Motion.reduce {
            p.shake = 6 * sin((t - e) / 0.4 * 3 * 2 * .pi) * (1 - (t - e) / 0.4)
        } else {
            p.shake = 0
        }
        if let r = stateReset, t > r { stateReset = nil; set(state: .idle, text: "") }
        if var b = bubble {
            b.step(dt)
            if b.expired {
                if b.live { lastSay = (b.full, b.shownCount, t) }
                bubble = nil
                if b.notice { resumeAfterNotice(now: t) }
            } else if b != bubble {
                bubble = b
            }
        }
        if let words = pendingTranscript, bubble.map({ !holdsTranscript($0) }) ?? true {
            pendingTranscript = nil
            bubble = makeBubble(words, style: .transcript)
        }
        if let c = confirm, c.remaining(at: t) <= 0 { answerConfirm(false) }  // time-out means no
        if ink.contains(where: { $0.until < t }) { ink.removeAll { $0.until < t } }
        if let h = holdUntil, t >= h { holdUntil = nil; velocity = .zero }
        if let r = ripple, t - r.time > 0.6 { ripple = nil }
        if let b = burstStart, t - b > 0.7 { burstStart = nil }
        pose = p
    }
}

/// VoiceOver announcements, throttled to one per 1.5 s (high priority skips the throttle).
public final class Announcer {
    public static let shared = Announcer()
    var last: Double = 0
    public func announce(_ text: String, high: Bool = false) {
        let t = CACurrentMediaTime()
        guard high || t - last > 1.5 else { return }
        last = t
        let priority: NSAccessibilityPriorityLevel = high ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
