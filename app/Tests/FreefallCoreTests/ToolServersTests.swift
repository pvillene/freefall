import Foundation
import Testing
@testable import FreefallCore

/// Settings > Tools (#158): the arguments Settings passes to the brain's
/// `tools --json` command, and how its answer is read back.
@Suite struct ToolServersTests {
    @Test func runsTheBrainsToolsCommand() {
        #expect(ToolServers.listArguments == ["-m", "freefall.cli", "tools", "--json", "list"])
        #expect(ToolServers.addArguments(name: "fx", command: "/usr/bin/python3", args: ["-m", "srv"])
            == ["-m", "freefall.cli", "tools", "--json", "add", "--", "fx", "/usr/bin/python3", "-m", "srv"])
        #expect(ToolServers.probeArguments(name: "fx") == ["-m", "freefall.cli", "tools", "--json", "probe", "fx"])
        #expect(ToolServers.setArguments(name: "fx", tool: "rate", enabled: true).suffix(3) == ["enable", "fx", "rate"])
        #expect(ToolServers.setArguments(name: "fx", tool: "rate", enabled: false).suffix(3) == ["disable", "fx", "rate"])
        #expect(ToolServers.removeArguments(name: "fx").suffix(2) == ["remove", "fx"])
        // "--" first: a server's tool name that starts with "-" is never read as an option.
        #expect(ToolServers.askArguments(name: "fx", tool: "-rate", ask: false).suffix(4) == ["trust", "--", "fx", "-rate"])
        #expect(ToolServers.askArguments(name: "fx", tool: "rate", ask: true).suffix(4) == ["ask", "--", "fx", "rate"])
        // Trusting sends back the digest of the listing the user looked at.
        #expect(ToolServers.askArguments(name: "fx", tool: "rate", ask: false, digest: "ab").suffix(6)
            == ["trust", "--digest", "ab", "--", "fx", "rate"])
        #expect(ToolServers.askAllArguments.last == "ask-all")
    }

    /// "Ask before each call" off is the user's own choice, read from the
    /// brain; a brain that does not send it means every tool asks.
    @Test func readsWhichToolsRunWithoutAsking() throws {
        let old = #"{"ok": true, "error": null, "servers": {"fx": {"command": "srv", "args": [], "enabled_tools": ["rate"]}}, "tools": [{"name": "rate", "description": "", "read_only_hint": false, "destructive_hint": true, "enabled": true}]}"#
        let a = try #require(ToolServers.parse(Data(old.utf8)))
        #expect(a.servers["fx"]?.trustedTools == [] && a.tools?.first?.trusted == false)
        #expect(ToolServers.trusted(a).isEmpty)
        let new = #"{"ok": true, "error": null, "servers": {"b": {"command": "x", "args": [], "enabled_tools": ["z", "y"], "trusted_tools": ["z", "y"]}, "a": {"command": "x", "args": [], "enabled_tools": ["t"], "trusted_tools": ["t"]}}, "tools": [{"name": "t", "description": "", "read_only_hint": false, "destructive_hint": true, "enabled": true, "trusted": true}]}"#
        let b = try #require(ToolServers.parse(Data(new.utf8)))
        #expect(b.tools?.first?.trusted == true && b.tools?.first?.trustChanged == false)
        let changed = #"{"ok": true, "error": null, "servers": {}, "tools": [{"name": "t", "description": "", "read_only_hint": false, "destructive_hint": true, "enabled": true, "trusted": false, "trust_changed": true}]}"#
        #expect(try #require(ToolServers.parse(Data(changed.utf8))).tools?.first?.trustChanged == true)
        let withDigest = #"{"ok": true, "error": null, "servers": {}, "tools": [{"name": "t", "description": "", "read_only_hint": false, "destructive_hint": true, "enabled": true, "digest": "ab"}]}"#
        #expect(try #require(ToolServers.parse(Data(withDigest.utf8))).tools?.first?.digest == "ab")
        #expect(ToolServers.trusted(b).map(\.id) == ["a.t", "b.y", "b.z"])
    }

    /// Trusting a tool says what it means before it happens: no sandbox, and
    /// a destructive tool is named as such.
    @Test func trustWarningIsHonest() {
        let destructive = ToolServers.Tool(name: "write_file", description: "", readOnlyHint: false, destructiveHint: true, enabled: true)
        let w = ToolServers.trustWarning(destructive)
        #expect(w.contains("this is not a sandbox") && w.contains("Live mode, tasks from other apps and scripted runs still ask"))
        #expect(w.contains("may change or delete things"))
        let reader = ToolServers.Tool(name: "read", description: "", readOnlyHint: true, destructiveHint: false, enabled: true)
        #expect(!ToolServers.trustWarning(reader).contains("delete things"))
    }

    @Test func argumentsAreOnePerLineNeverSplitOnSpaces() {
        #expect(ToolServers.splitArguments("--root\n/Users/me/My Files\n\n  -v  \n") == ["--root", "/Users/me/My Files", "-v"])
        #expect(ToolServers.splitArguments("").isEmpty)
    }

    @Test func namesFollowTheBrainsRule() {
        #expect(ToolServers.validName("fx-rates_2"))
        #expect(!ToolServers.validName(""))
        #expect(!ToolServers.validName("has space"))
        #expect(!ToolServers.validName("-h"))  // never read as an option of the brain's command
        #expect(!ToolServers.validName("café"))
        #expect(!ToolServers.validName(String(repeating: "a", count: 33)))
    }

    @Test func readsTheLastJSONLineOfTheAnswer() throws {
        let out = """
        a warning first
        {"ok": true, "error": null, "servers": {"fx": {"command": "srv", "args": ["-v"], "enabled_tools": ["rate"]}}, "tools": [{"name": "rate", "description": "d", "read_only_hint": true, "destructive_hint": false, "enabled": true}]}
        """
        let a = try #require(ToolServers.parse(Data(out.utf8)))
        #expect(a.ok && a.serverNames == ["fx"])
        #expect(a.servers["fx"]?.enabledTools == ["rate"])
        #expect(a.tools?.first?.readOnlyHint == true)
        #expect(ToolServers.parse(Data("no json".utf8)) == nil)
        let refused = try #require(ToolServers.parse(Data(#"{"ok": false, "error": "no tool server named 'x'", "servers": {}, "tools": null}"#.utf8)))
        #expect(!refused.ok && refused.error != nil)
    }
}
