import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// `freefall-client overlay-demo [--state listening|thinking|working|waiting|paused|error|done|bubbles|live|all] [--seconds N] [--sheet]
///                   [--theme light|dark] [--frame-file PATH] [--bubble-size PT] [--bubble-font NAME] [--bubble-pace slow|normal|fast]`
///
/// `bubbles`: a long answer split into several bubbles. `live`: an answer
/// that streams in the way Live sends it (the whole turn so far, each time).
///
/// Shows the real overlay over its own stage window (so screenshots contain
/// only Freefall). Writes the stage frame (Quartz x,y,w,h) to --frame-file so
/// a script can crop `screencapture -R` to it. Injects no input.
enum OverlayDemo {
    static var keep: [AnyObject] = []

    static func run(_ args: Args) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let theme = args.options["theme"] {
            app.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
        }
        let seconds = Double(args.options["seconds"] ?? "8") ?? 8
        let main = NSScreen.main!
        let vf = main.visibleFrame

        if args.flags.contains("sheet") || args.options["state"] == "sheet" {
            let host = NSHostingView(rootView: BuddySheetView())
            let size = host.fittingSize
            let w = window(NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height))
            w.contentView = host
            w.orderFrontRegardless()
            keep.append(w)
            // The sheet is one window: hand out its id for `screencapture -l`.
            if let path = args.options["frame-file"] { try? String(w.windowNumber).write(toFile: path, atomically: true, encoding: .utf8) }
            finish(after: seconds)
            app.run()
            return
        }

        // Stage: 600 x 360 in the middle of the main screen.
        let stageRect = NSRect(x: vf.midX - 300, y: vf.midY - 180, width: 600, height: 360)
        let card = DemoCard()
        let stage = window(stageRect)
        stage.level = .floating
        stage.contentView = NSHostingView(rootView: DemoStageView(card: card))
        stage.orderFrontRegardless()
        keep.append(stage)
        writeFrame(stage, args)

        let overlay = OverlayController()
        overlay.show()
        overlay.setVisibleToCapture(true)  // demo only: let screencapture see it
        keep.append(overlay)
        let m = overlay.model
        m.followPointer = false
        m.bubbleSettings = BubbleSettings(size: Double(args.options["bubble-size"] ?? "") ?? BubbleSettings.defaultSize,
                                          family: args.options["bubble-font"] ?? BubbleSettings.defaultFamily,
                                          pace: BubbleSettings.Pace(rawValue: args.options["bubble-pace"] ?? "") ?? .normal)

        // Stage geometry in Quartz points.
        let mainH = CGDisplayBounds(CGMainDisplayID()).height
        let top = mainH - stageRect.maxY
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: stageRect.minX + x, y: top + y) }
        let field = q(130, 152), button = q(316, 152), rest = q(380, 250)
        m.fly(to: rest)

        let state = args.options["state"] ?? "all"
        func at(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        var level = Timer()
        level = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            m.setMicLevel(0.35 + 0.3 * sin(CACurrentMediaTime() * 7) * sin(CACurrentMediaTime() * 2.3))
        }
        keep.append(level)

        switch state {
        case "listening":
            at(0.6) { m.setLabel("Listening"); m.transcript("search for Je") }
        case "thinking":
            at(0.6) { m.setLabel("Thinking"); m.say("search for Jev") }
        case "working":
            at(0.4) { m.setLabel("Working", detail: "Typing in Search"); m.fly(to: field) }
            at(1.6) { card.query = "Jev"; m.fly(to: button) }
            at(2.3) { m.fly(to: field) }
            at(3.0) { m.fly(to: button) }
        case "waiting":
            at(0.2) { m.fly(to: button); card.query = "Jev" }
            at(1.4) { m.requestConfirm(id: "demo", summary: "Press Search", countdown: 30) }
        case "paused":
            at(0.6) { m.setLabel("Paused") }
        case "error":
            at(0.6) { m.showError("Can't find Search") }
        case "bubbles":
            at(0.6) {
                m.say("I found three flights to Lisbon on Friday. The cheapest leaves at 7:40 and costs 89 euros, with one bag. "
                    + "The direct one at 12:15 costs 142 euros. The last one, at 19:05, has a stop in Madrid. "
                    + "Do you want me to book the cheapest one?")
            }
        case "live":
            let answer = "Sure. I opened your calendar and moved the design review to Thursday at three. "
                + "I also told the four people invited, and nobody has a conflict at that time. "
                + "Anything else you want me to change?"
            // Live sends the turn so far every few words, as the voice speaks it.
            var so = ""
            for (i, w) in answer.split(separator: " ").enumerated() {
                so += (so.isEmpty ? "" : " ") + w
                let text = so
                at(0.6 + Double(i) * 0.28) { m.say(text, live: true) }
            }
        case "done":
            at(0.2) { m.fly(to: button); card.query = "Jev" }
            at(1.3) { card.result = "Results for Jev"; m.set(state: .done); m.say("Found Jev. One result.") }
        default:  // the whole sequence
            at(0.3) { m.setLabel("Listening"); m.transcript("search for Jev") }
            at(2.0) { m.setLabel("Thinking") }
            at(3.0) { m.setLabel("Working", detail: "Typing in Search"); m.fly(to: field) }
            at(4.4) { card.query = "Jev"; m.fly(to: button) }
            at(5.6) { m.requestConfirm(id: "demo", summary: "Press Search", countdown: 3) }
            m.onConfirm = { _, ok in
                if ok {
                    card.result = "Results for Jev"
                    m.set(state: .done)
                    m.say("Found Jev. One result.")
                }
            }
            at(9.5) { m.answerConfirm(true) }
        }
        finish(after: seconds)
        app.run()
    }

    static func window(_ rect: NSRect) -> NSPanel {
        let w = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isOpaque = true
        w.hasShadow = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.level = .floating
        return w
    }

    static func writeFrame(_ w: NSWindow, _ args: Args) {
        let mainH = CGDisplayBounds(CGMainDisplayID()).height
        let f = w.frame
        let s = String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, mainH - f.maxY, f.width, f.height)
        print("stage \(s)")
        if let path = args.options["frame-file"] { try? s.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    static func finish(after s: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { exit(0) }
    }
}
