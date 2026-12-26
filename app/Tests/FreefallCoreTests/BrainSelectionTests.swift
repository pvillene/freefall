import Foundation
import Testing
@testable import FreefallCore

/// Which brain an app runs, and that every caller runs the same one. A source
/// build (`<root>/app/build/Freefall.app`) must run its own checkout's code:
/// brain.json can name the Python of an older checkout whose editable install
/// has no `context` command (Settings > Context then failed to read or save).
@Suite struct BrainSelectionTests {
    static let app = "/w/new/app/build/Freefall.app"
    static let own = "/w/new"
    static let ownSource: Set<String> = ["/w/new/pyproject.toml", "/w/new/src/freefall/cli.py"]
    static let oldInstall = BrainLaunch.Install(python: "/w/old/.venv/bin/python", root: "/w/old")
    static let oldFiles: Set<String> = ["/w/old/.venv/bin/python", "/w/old/pyproject.toml"]
    static let uvs = ["/u/.local/bin/uv", "/opt/homebrew/bin/uv"]

    func cmd(_ args: [String] = ContextSettings.showArguments, install: BrainLaunch.Install?, files: Set<String>,
             app: String = Self.app) throws -> BrainLaunch.Command {
        try BrainLaunch.pythonCommand(args, install: install, bundlePath: app, uvCandidates: Self.uvs,
                                      exists: { files.contains($0) })
    }

    /// Every Python a source build finds is started pinned, the executable unchanged.
    func expectPinned(_ c: BrainLaunch.Command, executable: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(c.executable == executable, "the chosen Python is kept", sourceLocation: sourceLocation)
        #expect(c.source == "/w/new/src" && Array(c.arguments.prefix(3)) == ["-I", "-u", "-c"], sourceLocation: sourceLocation)
        #expect(c.arguments.count > 4 && c.arguments[3] == BrainLaunch.pinBootstrap && c.arguments[4] == "/w/new/src",
                sourceLocation: sourceLocation)
        #expect(Array(c.arguments.suffix(5)) == ContextSettings.showArguments && !c.bundled, sourceLocation: sourceLocation)
    }

    @Test func aSourceBuildPrefersItsOwnVenvOverBrainJSON() throws {
        // Its own .venv is chosen over brain.json's Python, and pinned too: a
        // .venv really in this checkout can hold an editable install of
        // another one (aVenvInsideTheCheckoutWithAnOlderEditableIsPinned).
        let c = try cmd(install: Self.oldInstall, files: Self.ownSource.union(Self.oldFiles).union(["/w/new/.venv/bin/python"]))
        expectPinned(c, executable: "/w/new/.venv/bin/python")
    }

    @Test func withoutItsOwnVenvTheRecordedPythonRunsThisCheckoutsCode() throws {
        // The case that failed: no .venv here, brain.json names another checkout.
        let c = try cmd(install: Self.oldInstall, files: Self.ownSource.union(Self.oldFiles))
        #expect(c.executable == "/w/old/.venv/bin/python")
        #expect(c.source == "/w/new/src")
        #expect(Array(c.arguments.prefix(3)) == ["-I", "-u", "-c"])  // -I kept
        #expect(c.arguments[3] == BrainLaunch.pinBootstrap && c.arguments[4] == "/w/new/src")
        #expect(Array(c.arguments.suffix(5)) == ContextSettings.showArguments)
        // The runner keeps the bootstrap and the folder as its interpreter prefix.
        let r = UpdateCheck.Runner(command: c, environment: [:])
        #expect(r.prefix == ["-I", "-u", "-c", BrainLaunch.pinBootstrap, "/w/new/src"])
    }

    @Test func aRecordedRootWithoutPythonIsPinnedToo() throws {
        let c = try cmd(install: .init(python: nil, root: "/w/old"), files: Self.ownSource.union(Self.oldFiles))
        #expect(c.executable == "/w/old/.venv/bin/python" && c.source == "/w/new/src")
    }

    /// Where the Python lives is no proof of what it imports: inside the
    /// checkout, outside, or through links, it is always pinned.
    @Test func whereThePythonLivesNeverSkipsThePin() throws {
        for (python, root) in [("/w/new/env/bin/python", nil), ("/w/new/env/bin/python", "/w/new/"),
                               ("/w/new/.venv/bin/python", "/w/new")] as [(String, String?)] {
            let c = try cmd(install: .init(python: python, root: root), files: Self.ownSource.union([python]))
            expectPinned(c, executable: python)
        }
    }

    /// Regression: brain.json names THIS checkout as its root but a Python
    /// outside it (e.g. Homebrew's), whose site-packages hold an editable
    /// install of another checkout. The root used to count as proof, so the
    /// command ran `-m freefall.cli` unpinned and the other copy answered.
    @Test func thisRootWithAnOutsidePythonIsStillPinned() throws {
        let external = "/opt/py/bin/python3"
        for root in ["/w/new", "/w/new/", "/w/x/../new"] {
            let c = try cmd(install: .init(python: external, root: root), files: Self.ownSource.union([external]))
            expectPinned(c, executable: external)
        }
        // A sibling folder sharing the prefix.
        let sibling = "/w/new-old/.venv/bin/python"
        let s = try cmd(install: .init(python: sibling, root: "/w/new"), files: Self.ownSource.union([sibling]))
        #expect(s.executable == sibling && s.source == "/w/new/src")
    }


    @Test func noPythonAtAllUsesUvInThisCheckout() throws {
        let c = try cmd(install: Self.oldInstall, files: Self.ownSource.union(["/opt/homebrew/bin/uv"]))
        #expect(c.executable == "/opt/homebrew/bin/uv")
        #expect(Array(c.arguments.prefix(5)) == ["run", "--quiet", "--project", "/w/new", "python"])
        #expect(throws: BrainLaunch.LaunchError.notInstalled) {
            try cmd(install: Self.oldInstall, files: Self.ownSource)
        }
    }

    @Test func installedAndBundledAppsAreUnchanged() throws {
        // DMG build: its own brain, even inside a checkout with brain.json set.
        let bundled = BrainLaunch.bundledPython(bundlePath: Self.app)
        let b = try cmd(install: Self.oldInstall, files: Self.ownSource.union(Self.oldFiles).union([bundled]))
        #expect(b.bundled && b.executable == bundled && b.source == nil)
        // An app outside a checkout: brain.json's Python as is.
        let c = try cmd(install: Self.oldInstall, files: Self.oldFiles, app: "/Applications/Freefall.app")
        #expect(c.executable == "/w/old/.venv/bin/python" && c.source == nil && c.arguments.first == "-m")
        // An app moved out of the build folder never trusts the folder three levels up.
        let moved = try cmd(install: Self.oldInstall, files: Self.oldFiles.union(["/w/new/pyproject.toml",
                            "/w/new/src/freefall/cli.py", "/w/new/.venv/bin/python"]), app: "/w/new/x/y/Freefall.app")
        #expect(moved.executable == "/w/old/.venv/bin/python" && moved.source == nil)
        // A folder next to the app with a pyproject that is not the brain's source: old order.
        let other = try cmd(install: Self.oldInstall, files: Self.oldFiles.union(["/w/new/pyproject.toml"]))
        #expect(other.executable == "/w/old/.venv/bin/python" && other.source == nil)
    }

    /// The brain the app starts and Settings > Context (Tools, Notes, the updater
    /// too) get the same interpreter and the same code, in every case.
    @Test func serveAndContextRunTheSameBrain() throws {
        let bundled = BrainLaunch.bundledPython(bundlePath: Self.app)
        let cases: [(BrainLaunch.Install?, Set<String>)] = [
            (Self.oldInstall, Self.ownSource.union(Self.oldFiles)),
            (Self.oldInstall, Self.ownSource.union(Self.oldFiles).union(["/w/new/.venv/bin/python"])),
            (Self.oldInstall, Self.oldFiles),
            (nil, Self.ownSource.union(["/opt/homebrew/bin/uv"])),
            (Self.oldInstall, Self.oldFiles.union([bundled])),
        ]
        for (install, files) in cases {
            let serve = try BrainLaunch.command(install: install, bundlePath: Self.app, uvCandidates: Self.uvs,
                                                host: "127.0.0.1", port: 8765, providerSpec: "fake:demo",
                                                exists: { files.contains($0) })
            let context = try cmd(install: install, files: files)
            let tool = try BrainLaunch.tool(install: install, bundlePath: Self.app, uvCandidates: Self.uvs,
                                            arguments: ["speech-model", "list"], exists: { files.contains($0) })
            func interpreter(_ c: BrainLaunch.Command) -> [String] { Array(c.arguments.prefix { $0 != "-m" }) }
            #expect(serve.executable == context.executable && serve.source == context.source)
            #expect(interpreter(serve) == interpreter(context) && interpreter(tool) == interpreter(context))
            #expect(serve.bundled == context.bundled)
        }
    }

    @Test func aPinnedBrainThatCannotStartSaysWhichCopy() {
        let tail = "Traceback...\nModuleNotFoundError: No module named 'mcp'"
        let msg = BrainLaunch.explain(logTail: tail, port: 8765, source: "/w/new/src")
        #expect(msg.contains("/w/new") && msg.contains("make app"))
        #expect(BrainLaunch.explain(logTail: tail, port: 8765) == "The brain's Python setup is incomplete. In the Freefall folder, run: make app")
    }
}

/// How a run of the brain's command ends, and what Settings > Context says.
@Suite struct ContextRunOutcomeTests {
    static let answer = #"{"ok": true, "error": null, "prefs": {"sections": {"transcript": true}, "instructions": "Reply in French", "instructions_when": "every_turn", "instructions_every_n": 3}, "sections": [{"key": "transcript", "label": "Conversation", "detail": "d"}], "locked": [], "limits": {"instructions_chars": 2000, "every_n": [2, 20]}}"#

    func sh(_ script: String) -> UpdateCheck.Runner {
        UpdateCheck.Runner(executable: "/bin/sh", prefix: ["-c", script, "sh"], environment: [:])
    }

    @Test func runnerReportsLaunchFailureTimeoutAndExit() {
        let missing = UpdateCheck.Runner(executable: "/nonexistent/python", prefix: ["-I"], environment: [:])
        if case .launchFailed = missing.execute(["x"], timeout: 5) {} else { Issue.record("expected launchFailed") }
        #expect(missing.run(["x"], timeout: 5) == nil)
        #expect(sh("sleep 5").execute([], timeout: 0.3) == .timedOut(0.3))
        let r = sh("printf 'out\\n'; printf 'one\\ntwo\\n' >&2; exit 3").execute([], timeout: 10)
        #expect(r == .finished(status: 3, stdout: Data("out\n".utf8), stderr: "one\ntwo\n"))
        // run() keeps returning stdout whatever the status (the updater relies on it).
        #expect(sh("printf 'x'; exit 1").run([], timeout: 10) == Data("x".utf8))
    }

    @Test func anOlderBrainIsNamedNotCalledSilent() throws {
        // What the brain from an older checkout prints for `context` (argparse, exit 2).
        let err = "usage: freefall [-h] ...\nfreefall: error: argument cmd: invalid choice: 'context' (choose from run, doctor, serve)\n"
        let r = sh("printf '%s' \"$1\" >&2; exit 2").execute([err], timeout: 10)
        let (a, why) = ContextSettings.outcome(r, where: "/w/old/.venv/bin/python")
        #expect(a == nil)
        let msg = try #require(why)
        #expect(msg.contains("older than the app") && msg.contains("/w/old/.venv/bin/python") && msg.contains("make app"))
        #expect(!msg.contains("did not answer"))
    }

    @Test func eachFailureSaysWhatHappened() {
        let launch = ContextSettings.outcome(.launchFailed("No such file"), where: "/x/python")
        #expect(launch.answer == nil && launch.error!.contains("could not start") && launch.error!.contains("/x/python"))
        let slow = ContextSettings.outcome(.timedOut(30), where: "/x/python")
        #expect(slow.error!.contains("30 seconds"))
        let crash = ContextSettings.outcome(.finished(status: 1, stdout: Data(),
                                                     stderr: "Traceback\nModuleNotFoundError: No module named 'tomli'\n"), where: "p")
        #expect(crash.error == "The brain stopped with an error (exit 1): ModuleNotFoundError: No module named 'tomli'")
        let leaked = ContextSettings.outcome(.finished(status: 1, stdout: Data(),
                                                      stderr: "ValueError: bad key sk-proj-abcdefghijklmnopqrstuvwxyz123456\n"), where: "p")
        #expect(leaked.error == "The brain stopped with an error (exit 1): ValueError: bad key [hidden]")
        let garbage = ContextSettings.outcome(.finished(status: 0, stdout: Data("hello".utf8), stderr: ""), where: "p")
        #expect(garbage.answer == nil && garbage.error!.contains("could not be read"))
    }

    @Test func theBrainsOwnAnswerWinsEvenWhenItRefuses() {
        let ok = ContextSettings.outcome(.finished(status: 0, stdout: Data(Self.answer.utf8), stderr: ""), where: "p")
        #expect(ok.answer?.prefs.instructions == "Reply in French" && ok.error == nil)
        let refused = Self.answer.replacingOccurrences(of: #""ok": true, "error": null"#,
                                                       with: #""ok": false, "error": "instructions are at most 2000 characters""#)
        let no = ContextSettings.outcome(.finished(status: 1, stdout: Data(refused.utf8), stderr: ""), where: "p")
        #expect(no.answer != nil && no.error == "instructions are at most 2000 characters")
    }

    @Test func nothingIsSavedBeforeTheSettingsWereRead() throws {
        let read = try #require(ContextSettings.parse(Data(Self.answer.utf8)))
        #expect(ContextSettings.isRead(read) && !ContextSettings.isRead(ContextSettings.empty))
        // A failed read: the empty answer must not look like "no instructions".
        #expect(ContextSettings.counter(draft: "", answer: ContextSettings.empty, loaded: false) == "Not read yet")
        #expect(!ContextSettings.canSave(draft: "Be brief", answer: ContextSettings.empty, loaded: false, working: false))
        // Once read: the usual rules.
        #expect(ContextSettings.counter(draft: "Be brief", answer: read, loaded: true) == "8 / 2000")
        #expect(ContextSettings.canSave(draft: "Be brief", answer: read, loaded: true, working: false))
        #expect(!ContextSettings.canSave(draft: "Be brief", answer: read, loaded: true, working: true))
        #expect(!ContextSettings.canSave(draft: " Reply in French\n", answer: read, loaded: true, working: false))
        #expect(!ContextSettings.canSave(draft: String(repeating: "a", count: 2001), answer: read, loaded: true, working: false))
    }

    @Test func anAnswerWithAProblemIsNotARead() throws {
        // An unreadable context.json: the brain answers ok=false with the defaults.
        let broken = Self.answer.replacingOccurrences(of: #""ok": true, "error": null"#,
                                                      with: #""ok": false, "error": "context.json: not JSON""#)
        let a = try #require(ContextSettings.parse(Data(broken.utf8)))
        #expect(!ContextSettings.isRead(a))  // Save stays off: "" is not what is stored
        #expect(ContextSettings.canReset(answer: a, working: false))  // Restore defaults repairs it
        #expect(!ContextSettings.canReset(answer: ContextSettings.empty, working: false))
        #expect(!ContextSettings.canReset(answer: a, working: true))
    }

    @Test func aPinnedBrainMissingPackagesSaysWhereToFixIt() {
        let r = UpdateCheck.Runner.Result.finished(status: 1, stdout: Data(),
                                                   stderr: "ModuleNotFoundError: No module named 'mcp'\n")
        let msg = ContextSettings.outcome(r, where: "/w/new", pinned: true).error ?? ""
        #expect(msg.contains("/w/new") && msg.contains("make app"))
        let other = ContextSettings.outcome(.finished(status: 1, stdout: Data(),
            stderr: "freefall: this app's brain is in /w/new/src but Python loaded /w/old/src/freefall/cli.py\n"),
            where: "/w/new", pinned: true).error ?? ""
        #expect(other.contains("In /w/new, run: make app"))
        // Not pinned: the plain last line, as before.
        #expect(ContextSettings.outcome(r, where: "p").error!.hasPrefix("The brain stopped with an error"))
    }
}
