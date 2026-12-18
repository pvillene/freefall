import Foundation

/// Settings > Tools (public issue #158): the MCP tool servers the planner and
/// Live may call. The brain keeps them (src/freefall/tool_store.py,
/// <data_dir>/tools.json); Settings lists and changes them through the
/// brain's `tools --json` command, like per-app notes (AppNotes.swift).
/// Local (stdio) servers only. Every tool starts off, and every call of an
/// enabled tool asks first, showing the server, the tool and the arguments,
/// unless the user turned "Ask before each call" off for that one tool
/// (`trusted_tools`, kept by the brain; deny rules still apply). Turning the
/// tool off, or changing the server's command, asks again.
public enum ToolServers {
    public struct Server: Decodable, Equatable, Sendable {
        public var command: String
        public var args: [String]
        public var enabledTools: [String]
        /// Enabled tools that run without asking (the user's choice).
        public var trustedTools: [String]

        enum CodingKeys: String, CodingKey {
            case command, args
            case enabledTools = "enabled_tools"
            case trustedTools = "trusted_tools"
        }

        public init(command: String, args: [String], enabledTools: [String], trustedTools: [String] = []) {
            self.command = command
            self.args = args
            self.enabledTools = enabledTools
            self.trustedTools = trustedTools
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            command = try c.decode(String.self, forKey: .command)
            args = try c.decode([String].self, forKey: .args)
            enabledTools = try c.decode([String].self, forKey: .enabledTools)
            // Absent: every tool asks (a brain from before this setting).
            trustedTools = try c.decodeIfPresent([String].self, forKey: .trustedTools) ?? []
        }
    }

    /// One tool a server offers (`tools probe`). The hints are the server's
    /// own claims, shown as such; none of them skips a confirmation.
    public struct Tool: Decodable, Equatable, Sendable, Identifiable {
        public var name: String
        public var description: String
        public var readOnlyHint: Bool
        public var destructiveHint: Bool
        public var enabled: Bool
        /// "Ask before each call" is off for this tool, and the server still
        /// offers the definition the user trusted.
        public var trusted: Bool
        /// The user trusted this tool, but the server changed it since: it asks.
        public var trustChanged: Bool
        /// The definition this listing showed (sha256); trusting sends it back
        /// so only what the user looked at is trusted.
        public var digest: String?
        public var id: String { name }

        enum CodingKeys: String, CodingKey {
            case name, description, enabled, trusted
            case trustChanged = "trust_changed"
            case digest
            case readOnlyHint = "read_only_hint"
            case destructiveHint = "destructive_hint"
        }

        public init(name: String, description: String, readOnlyHint: Bool, destructiveHint: Bool, enabled: Bool,
                    trusted: Bool = false, trustChanged: Bool = false) {
            self.name = name
            self.description = description
            self.readOnlyHint = readOnlyHint
            self.destructiveHint = destructiveHint
            self.enabled = enabled
            self.trusted = trusted
            self.trustChanged = trustChanged
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            description = try c.decode(String.self, forKey: .description)
            readOnlyHint = try c.decode(Bool.self, forKey: .readOnlyHint)
            destructiveHint = try c.decode(Bool.self, forKey: .destructiveHint)
            enabled = try c.decode(Bool.self, forKey: .enabled)
            trusted = try c.decodeIfPresent(Bool.self, forKey: .trusted) ?? false
            trustChanged = try c.decodeIfPresent(Bool.self, forKey: .trustChanged) ?? false
            digest = try c.decodeIfPresent(String.self, forKey: .digest)
        }
    }

    /// What `tools --json` prints: the outcome, every stored server, and for
    /// `probe` the tools that server offers.
    public struct Answer: Decodable, Equatable, Sendable {
        public var ok: Bool
        public var error: String?
        public var servers: [String: Server]
        public var tools: [Tool]?

        public init(ok: Bool, error: String?, servers: [String: Server], tools: [Tool]?) {
            self.ok = ok
            self.error = error
            self.servers = servers
            self.tools = tools
        }

        public var serverNames: [String] {
            servers.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    public static let empty = Answer(ok: true, error: nil, servers: [:], tools: nil)

    /// The last JSON line of the tool's output, or nil.
    public static func parse(_ output: Data) -> Answer? {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        guard let last = lines.last(where: { $0.hasPrefix("{") }) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: Data(last.utf8))
    }

    public static let module = ["-m", "freefall.cli", "tools", "--json"]
    public static var listArguments: [String] { module + ["list"] }
    /// "--" first: the name, the command and every argument after it are
    /// taken as given, even one that starts with "-" or is "--" itself.
    public static func addArguments(name: String, command: String, args: [String]) -> [String] {
        module + ["add", "--", name, command] + args
    }
    public static func removeArguments(name: String) -> [String] { module + ["remove", name] }
    public static func probeArguments(name: String) -> [String] { module + ["probe", name] }
    public static func setArguments(name: String, tool: String, enabled: Bool) -> [String] {
        module + [enabled ? "enable" : "disable", name, tool]
    }
    /// "Ask before each call" on (`ask`) or off (`trust`) for one enabled tool.
    /// "--" first: a server's tool name that starts with "-" stays a name.
    /// `trust` starts the server once to record the tool's definition.
    public static func askArguments(name: String, tool: String, ask: Bool, digest: String? = nil) -> [String] {
        if ask { return module + ["ask", "--", name, tool] }
        return module + ["trust"] + (digest.map { ["--digest", $0] } ?? []) + ["--", name, tool]
    }

    /// What Settings says before the user stops being asked for a tool.
    public static func trustWarning(_ tool: Tool) -> String {
        var s = "Calls of \(tool.name) will run without asking you first in tasks you start yourself in the app or at a terminal; Live mode, tasks from other apps and scripted runs still ask. "
            + "Text on screen or in a tool result can lead the model to call it. Only a few known dangerous "
            + "command patterns are refused: this is not a sandbox."
        if tool.destructiveHint && !tool.readOnlyHint {
            s += " Its server says it may change or delete things."
        }
        return s
    }
    /// Every tool asks again.
    public static var askAllArguments: [String] { module + ["ask-all"] }

    /// Every (server, tool) that runs without asking, sorted, for the list
    /// Settings shows with a way to take each choice back.
    public struct Trusted: Equatable, Sendable, Identifiable {
        public var server: String
        public var tool: String
        public var id: String { "\(server).\(tool)" }
    }

    public static func trusted(_ answer: Answer) -> [Trusted] {
        answer.serverNames.flatMap { name in
            (answer.servers[name]?.trustedTools ?? []).sorted().map { Trusted(server: name, tool: $0) }
        }
    }

    /// The server's arguments as the user typed them: one per line, blank
    /// lines dropped, nothing split on spaces (a path with a space stays one).
    public static func splitArguments(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// A name the brain accepts: letters, digits, - or _, at most 32.
    public static func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.count <= 32 && name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "-" || $0 == "_"
        }
    }
}
