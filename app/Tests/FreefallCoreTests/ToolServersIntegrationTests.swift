import Foundation
import Testing
@testable import FreefallCore

/// Settings > Tools end to end, offline: the arguments Swift builds
/// (ToolServers.addArguments) go through the same runner Settings uses
/// (UpdateCheck.Runner, with its `-I`) to the real `freefall.cli tools`,
/// which writes tools.json; the JSON answer is read back with
/// ToolServers.parse and the file is checked on disk.
///
/// Opt-in: runs only when FREEFALL_TEST_PYTHON names a Python that has the
/// brain's dependencies (for example an existing .venv); skipped otherwise.
/// Isolation: the child gets a minimal environment built here (HOME and the
/// data folder in a fresh temporary directory, PATH=/usr/bin:/bin, nothing
/// inherited, no key), so no real config, data or secret is read or written.
/// One difference from the app: `-I` ignores PYTHONPATH, so a short `-c`
/// bootstrap puts this checkout's src/ first and calls freefall.cli.main with
/// the exact arguments; BrainLaunch.pythonCommand (choosing the Python) is
/// not exercised.
@Suite struct ToolServersIntegrationTests {
    static let python = ProcessInfo.processInfo.environment["FREEFALL_TEST_PYTHON"]

    static var src: String {
        // app/Tests/FreefallCoreTests/<this file> -> <repo>/src
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("src").path
    }

    static let bootstrap = """
    import os, sys
    sys.path.insert(0, os.environ["FREEFALL_TEST_SRC"])
    a = sys.argv[1:]
    assert a[:2] == ["-m", "freefall.cli"], a
    from freefall.cli import main
    sys.exit(main(a[2:]))
    """

    struct Sandbox {
        let root: URL
        var data: URL { root.appendingPathComponent("data") }
        var env: [String: String] {
            ["HOME": root.path, "FREEFALL_DATA_DIR": data.path, "PATH": "/usr/bin:/bin",
             "FREEFALL_TEST_SRC": ToolServersIntegrationTests.src, "LANG": "en_US.UTF-8"]
        }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("freefall-tools-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }

        func run(_ arguments: [String]) -> ToolServers.Answer? {
            let cmd = BrainLaunch.Command(executable: ToolServersIntegrationTests.python!, arguments: ["-c", ToolServersIntegrationTests.bootstrap])
            let runner = UpdateCheck.Runner(command: cmd, environment: env)
            #expect(runner.prefix.first == "-I")  // the app's isolation flag is kept
            return runner.run(arguments, timeout: 30).flatMap(ToolServers.parse)
        }

        func stored() throws -> [String: Any] {
            let d = try Data(contentsOf: data.appendingPathComponent("tools.json"))
            return try #require(JSONSerialization.jsonObject(with: d) as? [String: Any])
        }
    }

    @Test(.enabled(if: python != nil, "set FREEFALL_TEST_PYTHON to run"))
    func addKeepsEveryArgumentFromSwiftToTheFile() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let args = ["--root", "/Users/me/My Files", "-v", "--", "--x", "a b"]
        let answer = try #require(box.run(ToolServers.addArguments(name: "fx", command: "/Apps/My Tools/srv", args: args)))
        #expect(answer.ok, "\(answer.error ?? "")")
        #expect(answer.servers["fx"] == ToolServers.Server(command: "/Apps/My Tools/srv", args: args, enabledTools: []))
        let servers = try #require(try box.stored()["servers"] as? [String: [String: Any]])
        #expect(servers["fx"]?["command"] as? String == "/Apps/My Tools/srv")
        #expect(servers["fx"]?["args"] as? [String] == args)
        #expect(servers["fx"]?["enabled_tools"] as? [String] == [])  // added with every tool off
    }

    @Test(.enabled(if: python != nil, "set FREEFALL_TEST_PYTHON to run"))
    func aCommandStartingWithADashIsTheCommandAndANameLikeAnOptionIsRefusedBySwift() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        let answer = try #require(box.run(ToolServers.addArguments(name: "dash", command: "-weird", args: ["x"])))
        #expect(answer.ok)
        #expect(answer.servers["dash"]?.command == "-weird")
        #expect(!ToolServers.validName("-h"))  // Settings never sends such a name
    }

    @Test(.enabled(if: python != nil, "set FREEFALL_TEST_PYTHON to run"))
    func enableListAndRemoveRoundTrip() throws {
        let box = try Sandbox()
        defer { try? FileManager.default.removeItem(at: box.root) }
        _ = box.run(ToolServers.addArguments(name: "fx", command: "srv", args: []))
        let on = try #require(box.run(ToolServers.setArguments(name: "fx", tool: "rate", enabled: true)))
        #expect(on.servers["fx"]?.enabledTools == ["rate"])
        let listed = try #require(box.run(ToolServers.listArguments))
        #expect(listed.servers["fx"]?.enabledTools == ["rate"])
        let gone = try #require(box.run(ToolServers.removeArguments(name: "fx")))
        #expect(gone.ok && gone.servers.isEmpty)
        let refused = try #require(box.run(ToolServers.removeArguments(name: "fx")))
        #expect(!refused.ok && refused.error != nil)
    }
}
