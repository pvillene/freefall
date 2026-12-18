import Foundation

/// Settings > Context: what the planner model is sent each turn. The brain
/// keeps the choice (src/freefall/context_prefs.py, <data_dir>/context.json)
/// and owns its checks; Settings shows and changes it through the brain's
/// `context --json` command, like per-app notes and tools. The brain also
/// names the sections and what cannot be turned off, so the two never differ.
public enum ContextSettings {
    /// How often the custom instructions are written into the planner's turn.
    public enum When: String, CaseIterable, Codable, Sendable {
        case everyTurn = "every_turn"
        case firstTurn = "first_turn"
        case everyNTurns = "every_n_turns"

        public var title: String {
            switch self {
            case .everyTurn: return "Every turn"
            case .firstTurn: return "First turn of each task"
            case .everyNTurns: return "Every few turns"
            }
        }
    }

    public struct Prefs: Codable, Equatable, Sendable {
        public var sections: [String: Bool]
        public var instructions: String
        public var instructionsWhen: When
        public var instructionsEveryN: Int

        enum CodingKeys: String, CodingKey {
            case sections, instructions
            case instructionsWhen = "instructions_when"
            case instructionsEveryN = "instructions_every_n"
        }

        public init(sections: [String: Bool] = [:], instructions: String = "", instructionsWhen: When = .everyTurn,
                    instructionsEveryN: Int = 3) {
            self.sections = sections
            self.instructions = instructions
            self.instructionsWhen = instructionsWhen
            self.instructionsEveryN = instructionsEveryN
        }

        /// A section the brain did not name is sent (the brain's default).
        public func on(_ key: String) -> Bool { sections[key] ?? true }
    }

    public struct Section: Codable, Equatable, Sendable, Identifiable {
        public var key: String
        public var label: String
        public var detail: String
        public var id: String { key }
    }

    /// Sent every turn (or controlled elsewhere): shown, not editable here.
    public struct Locked: Codable, Equatable, Sendable, Identifiable {
        public var label: String
        public var detail: String
        public var id: String { label }
    }

    public struct Limits: Codable, Equatable, Sendable {
        public var instructionsChars: Int
        public var everyN: [Int]

        enum CodingKeys: String, CodingKey {
            case instructionsChars = "instructions_chars"
            case everyN = "every_n"
        }

        public var everyNRange: ClosedRange<Int> {
            let lo = everyN.first ?? 2, hi = everyN.last ?? 20
            return lo <= hi ? lo...hi : 2...20
        }
    }

    /// What `context --json` prints.
    public struct Answer: Codable, Equatable, Sendable {
        public var ok: Bool
        public var error: String?
        public var prefs: Prefs
        public var sections: [Section]
        public var locked: [Locked]
        public var limits: Limits
    }

    public static let empty = Answer(
        ok: true, error: nil, prefs: Prefs(), sections: [], locked: [],
        limits: Limits(instructionsChars: 2000, everyN: [2, 20]))

    /// The last JSON line of the tool's output, or nil.
    public static func parse(_ output: Data) -> Answer? {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        guard let last = lines.last(where: { $0.hasPrefix("{") }) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: Data(last.utf8))
    }

    public static let module = ["-m", "freefall.cli", "context", "--json"]
    public static var showArguments: [String] { module + ["show"] }
    public static func sectionArguments(_ key: String, on: Bool) -> [String] {
        module + ["section", key, on ? "on" : "off"]
    }
    /// "--" first: the text is taken as given, even when it starts with "-".
    /// Empty clears the instructions.
    public static func instructionsArguments(_ text: String) -> [String] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return module + ["instructions", "--"] + (t.isEmpty ? [] : [t])
    }
    public static func whenArguments(_ when: When, everyN: Int) -> [String] {
        module + ["when", when.rawValue] + (when == .everyNTurns ? [String(everyN)] : [])
    }
    public static var resetArguments: [String] { module + ["reset"] }

    /// What the "Last turn sent" view does not show. It is the planner's
    /// text only, so it says so rather than look complete.
    public static let previewLimits = [
        "Images are listed by size only: the screenshots and zooms themselves are not shown here.",
        "Only the planner's turns. Not shown: the safety check sent to the decision model, the quick "
            + "checks that confirm a step worked or find what you point at, and speech-to-text.",
        "Live mode: only what a Live session starts with (its instructions and tools) is shown. The voice "
            + "and screen it streams continuously are neither shown nor kept.",
        "Only the latest turn of the latest task, while Freefall runs; earlier turns are not kept.",
    ]

    /// One line about a turn the brain reported: "Turn 2 · 1 image (1280×800,
    /// 79 KB) · left out: Accessibility elements · your instructions included".
    public static func summary(_ c: ContextSent, sections: [Section]) -> String {
        if c.source == "live" {
            return "Live session start · voice and screen stream continuously (not shown) · "
                + (c.instructions ? "your instructions included" : "no instructions of yours")
        }
        let label = Dictionary(uniqueKeysWithValues: sections.map { ($0.key, $0.label) })
        var parts = ["Turn \(c.turn)"]
        let imgs = c.images.map { "\($0.width)×\($0.height), \(max(1, $0.bytes / 1024)) KB" }
        parts.append(c.images.count == 1 ? "1 image (\(imgs[0]))"
            : c.images.isEmpty ? "no image" : "\(c.images.count) images (\(imgs.joined(separator: "; ")))")
        if !c.excluded.isEmpty {
            parts.append("left out: " + c.excluded.map { label[$0] ?? $0 }.joined(separator: ", "))
        }
        parts.append(c.instructions ? "your instructions included" : "your instructions not in this turn")
        return parts.joined(separator: " · ")
    }
}
