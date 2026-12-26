import Foundation
import Testing
@testable import FreefallCore

/// Settings > Context end to end, with the app's real interpreter search and
/// runner: this checkout as a source build whose brain.json names another
/// checkout's Python (FREEFALL_TEST_PYTHON). Saves, reads back and checks the
/// file, all in a temporary HOME and data folder: no real config, data or
/// key is read or written. FREEFALL_TEST_OLD_PYTHON, when set, is a Python
/// whose installed `freefall` has no `context` command (an older checkout):
/// an app outside a checkout that runs it must say so.
@Suite struct ContextIntegrationTests {
    static let python = ProcessInfo.processInfo.environment["FREEFALL_TEST_PYTHON"]
    static let oldPython = ProcessInfo.processInfo.environment["FREEFALL_TEST_OLD_PYTHON"]

    /// <repo>, from app/Tests/FreefallCoreTests/<this file>.
    static var repo: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path
    }

    struct Sandbox {
        let root: URL
        var data: URL { root.appendingPathComponent("data") }
        var env: [String: String] {
            ["HOME": root.path, "FREEFALL_DATA_DIR": data.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("freefall-context-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func run(_ cmd: BrainLaunch.Command, _ arguments: [String]) -> (ContextSettings.Answer?, String?) {
            let runner = UpdateCheck.Runner(command: cmd, environment: env)
            #expect(runner.prefix.first == "-I")  // the app's isolation flag is kept
            return ContextSettings.outcome(runner.execute(arguments, timeout: 60), where: cmd.source ?? cmd.executable)
        }
    }

    func command(python: String, bundlePath: String) throws -> BrainLaunch.Command {
        // brain.json as the failing setup had it: another checkout's Python.
        try BrainLaunch.pythonCommand(ContextSettings.showArguments,
                                      install: .init(python: python, root: "/nonexistent/older-checkout"),
                                      bundlePath: bundlePath, uvCandidates: [],
                                      exists: { FileManager.default.fileExists(atPath: $0) })
    }

    @Test(.enabled(if: python != nil, "set FREEFALL_TEST_PYTHON to run"))
    func aSourceBuildSavesAndReadsBackItsContext() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let cmd = try command(python: Self.python!, bundlePath: Self.repo + "/app/build/Freefall.app")
        #expect(cmd.source == Self.repo + "/src")  // a source build always runs pinned

        let (before, e0) = box.run(cmd, ContextSettings.showArguments)
        let first = try #require(before, "\(e0 ?? "")")
        #expect(ContextSettings.isRead(first) && first.prefs.instructions == "")

        let text = "Réponds en français -- et nomme les fichiers en anglais"
        let (saved, e1) = box.run(cmd, ContextSettings.instructionsArguments(text))
        #expect(saved?.ok == true && saved?.prefs.instructions == text, "\(e1 ?? "")")

        // A fresh read, as when Settings > Context opens again.
        let (again, e2) = box.run(cmd, ContextSettings.showArguments)
        #expect(again?.prefs.instructions == text, "\(e2 ?? "")")

        let d = try Data(contentsOf: box.data.appendingPathComponent("context.json"))
        let stored = try #require(JSONSerialization.jsonObject(with: d) as? [String: Any])
        #expect(stored["instructions"] as? String == text)
    }

    @Test(.enabled(if: oldPython != nil, "set FREEFALL_TEST_OLD_PYTHON to run"))
    func anOlderBrainIsReportedAndThePinnedOneStillWorks() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        // An app outside a checkout runs brain.json's Python as is: the older code.
        let installed = try command(python: Self.oldPython!, bundlePath: "/Applications/Freefall.app")
        #expect(installed.source == nil)
        let (a, why) = box.run(installed, ContextSettings.showArguments)
        #expect(a == nil && why?.contains("older than the app") == true, "\(why ?? "")")
        #expect(!FileManager.default.fileExists(atPath: box.data.appendingPathComponent("context.json").path))
        // The same Python from this source build runs this checkout's code.
        let pinned = try command(python: Self.oldPython!, bundlePath: Self.repo + "/app/build/Freefall.app")
        let (b, e) = box.run(pinned, ContextSettings.showArguments)
        #expect(b.map(ContextSettings.isRead) == true, "\(e ?? "")")
    }

    static func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }

    /// Regression (belongs): brain.json names THIS checkout as its root but
    /// the Python of an older checkout, whose editable install has no
    /// `context`. The root used to count as proof and the command ran unpinned.
    @Test(.enabled(if: oldPython != nil, "set FREEFALL_TEST_OLD_PYTHON to run"))
    func thisRootWithAnOlderCheckoutsPythonRunsThisCheckout() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let old = Self.oldPython!
        let noLocalVenv: (String) -> Bool = { $0 != Self.repo + "/.venv/bin/python" && Self.exists($0) }
        let cmd = try BrainLaunch.pythonCommand(ContextSettings.showArguments, install: .init(python: old, root: Self.repo),
                                                bundlePath: Self.repo + "/app/build/Freefall.app", uvCandidates: [],
            exists: noLocalVenv)
        #expect(cmd.executable == old && cmd.source == Self.repo + "/src")  // same Python, pinned

        // The case is real: that Python, unpinned, answers with the older copy.
        let (none, why) = box.run(.init(executable: old, arguments: ContextSettings.showArguments),
                                  ContextSettings.showArguments)
        #expect(none == nil && why?.contains("older than the app") == true, "\(why ?? "")")

        let text = "Be brief"
        let (saved, e1) = box.run(cmd, ContextSettings.instructionsArguments(text))
        #expect(saved?.ok == true && saved?.prefs.instructions == text, "\(e1 ?? "")")
        let (again, e2) = box.run(cmd, ContextSettings.showArguments)
        #expect(again.map(ContextSettings.isRead) == true && again?.prefs.instructions == text, "\(e2 ?? "")")
        let d = try Data(contentsOf: box.data.appendingPathComponent("context.json"))
        #expect((try JSONSerialization.jsonObject(with: d) as? [String: Any])?["instructions"] as? String == text)
    }

    /// Regression (symlinks): a checkout reached through a link, whose .venv
    /// is a link to the older checkout's venv (shared between worktrees). Its
    /// own .venv, but the older editable install: it must run pinned.
    @Test(.enabled(if: oldPython != nil, "set FREEFALL_TEST_OLD_PYTHON to run"))
    func aVenvLinkedToAnOlderCheckoutIsPinned() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let fm = FileManager.default
        let real = box.root.appendingPathComponent("checkout").path
        try fm.createDirectory(atPath: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: real + "/src", withDestinationPath: Self.repo + "/src")
        try fm.createSymbolicLink(atPath: real + "/pyproject.toml", withDestinationPath: Self.repo + "/pyproject.toml")
        let oldVenv = URL(fileURLWithPath: Self.oldPython!).deletingLastPathComponent().deletingLastPathComponent().path
        try fm.createSymbolicLink(atPath: real + "/.venv", withDestinationPath: oldVenv)
        let link = box.root.appendingPathComponent("via-link").path
        try fm.createSymbolicLink(atPath: link, withDestinationPath: real)

        let cmd = try BrainLaunch.pythonCommand(ContextSettings.showArguments, install: nil,
                                                bundlePath: link + "/app/build/Freefall.app", uvCandidates: [],
                                                exists: Self.exists)
        #expect(cmd.executable == link + "/.venv/bin/python" && cmd.source == link + "/src")
        let (a, e) = box.run(cmd, ContextSettings.showArguments)
        #expect(a.map(ContextSettings.isRead) == true, "\(e ?? "")")
    }

    /// Runs `python -I -c code` and returns its trimmed stdout.
    static func ask(_ python: String, _ code: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = ["-I", "-c", code]
        p.environment = ["PATH": "/usr/bin:/bin"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Regression: a .venv that really lies inside this checkout can still hold
    /// an editable install of an older checkout (made by `pip install -e` there,
    /// or copied). Its path proves nothing about what it imports, so it runs
    /// pinned. Reproduced without installing anything: a bare venv of the older
    /// Python whose .pth files point at the older src and its dependencies.
    @Test(.enabled(if: oldPython != nil, "set FREEFALL_TEST_OLD_PYTHON to run"))
    func aVenvInsideTheCheckoutWithAnOlderEditableIsPinned() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let fm = FileManager.default
        let old = Self.oldPython!
        let co = box.root.appendingPathComponent("checkout").path
        try fm.createDirectory(atPath: co, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: co + "/src", withDestinationPath: Self.repo + "/src")
        try fm.createSymbolicLink(atPath: co + "/pyproject.toml", withDestinationPath: Self.repo + "/pyproject.toml")
        let venv = Process()
        venv.executableURL = URL(fileURLWithPath: old)
        venv.arguments = ["-I", "-m", "venv", "--without-pip", co + "/.venv"]
        try venv.run()
        venv.waitUntilExit()
        try #require(venv.terminationStatus == 0)
        let py = co + "/.venv/bin/python"
        let oldSrc = try Self.ask(old, "import freefall, os; print(os.path.dirname(os.path.dirname(os.path.realpath(freefall.__file__))))")
        let oldDeps = try Self.ask(old, "import sysconfig; print(sysconfig.get_paths()['purelib'])")
        let site = try Self.ask(py, "import sysconfig; print(sysconfig.get_paths()['purelib'])")
        try (oldSrc + "\n").write(toFile: site + "/__editable__.freefall-0.2.0.pth", atomically: true, encoding: .utf8)
        try (oldDeps + "\n").write(toFile: site + "/zz-older-deps.pth", atomically: true, encoding: .utf8)
        // The venv is really here (its folder resolves inside the checkout)...
        #expect(URL(fileURLWithPath: py).deletingLastPathComponent().resolvingSymlinksInPath().path
            .hasSuffix("/checkout/.venv/bin"))
        // ...and unpinned it answers with the older copy: the case is real.
        let (none, why) = box.run(.init(executable: py, arguments: ContextSettings.showArguments), ContextSettings.showArguments)
        #expect(none == nil && why?.contains("older than the app") == true, "\(why ?? "")")

        let cmd = try BrainLaunch.pythonCommand(ContextSettings.showArguments, install: nil,
                                                bundlePath: co + "/app/build/Freefall.app", uvCandidates: [],
                                                exists: Self.exists)
        #expect(cmd.executable == py && cmd.source == co + "/src")  // same Python, pinned
        let (saved, e1) = box.run(cmd, ContextSettings.instructionsArguments("Be brief"))
        #expect(saved?.ok == true && saved?.prefs.instructions == "Be brief", "\(e1 ?? "")")
    }
}
