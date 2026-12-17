import Foundation

/// Settings > Tools (public issue #158): the MCP tool servers the planner and
/// Live may call. The brain keeps them (src/freefall/tool_store.py,
/// <data_dir>/tools.json); Settings lists and changes them through the
/// brain's `tools --json` command, like per-app notes (AppNotes.swift).
/// Local (stdio) servers only. Every tool starts off, and every call of an
/// enabled tool asks first, showing the server, the tool and the arguments.
public enum ToolServers {
    public struct Server: Decodable, Equatable, Sendable {
        public var command: String
        public var args: [String]
        public var enabledTools: [String]

        enum CodingKeys: String, CodingKey {
            case command, args
            case enabledTools = "enabled_tools"
        }

        public init(command: String, args: [String], enabledTools: [String]) {
            self.command = command
            self.args = args
            self.enabledTools = enabledTools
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
        public var id: String { name }

        enum CodingKeys: String, CodingKey {
            case name, description, enabled
            case readOnlyHint = "read_only_hint"
            case destructiveHint = "destructive_hint"
        }

        public init(name: String, description: String, readOnlyHint: Bool, destructiveHint: Bool, enabled: Bool) {
            self.name = name
            self.description = description
            self.readOnlyHint = readOnlyHint
            self.destructiveHint = destructiveHint
            self.enabled = enabled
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
