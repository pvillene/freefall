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
