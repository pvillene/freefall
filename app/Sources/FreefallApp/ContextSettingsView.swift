import AppKit
import FreefallClient
import FreefallCore
import SwiftUI

/// Settings > Context: runs the brain's `context --json` with its own Python
/// (the bundled one first), off the main thread, like ToolsModel. The brain
/// stores the choice; this only shows and changes it.
final class ContextModel: ObservableObject {
    @Published private(set) var answer = ContextSettings.empty
    @Published private(set) var error: String?
    @Published private(set) var working = false
    private let work = DispatchQueue(label: "ai.freefall.context")
    private let appPath: String

    init(appPath: String = Bundle.main.bundleURL.path) {
        self.appPath = appPath
    }

    func refresh() { run(ContextSettings.showArguments) }
    func set(section: String, on: Bool) { run(ContextSettings.sectionArguments(section, on: on)) }
    func save(instructions: String, done: @escaping (Bool) -> Void = { _ in }) {
        run(ContextSettings.instructionsArguments(instructions), done: done)
    }
    func set(when: ContextSettings.When, everyN: Int) { run(ContextSettings.whenArguments(when, everyN: everyN)) }
    func reset(done: @escaping (Bool) -> Void = { _ in }) { run(ContextSettings.resetArguments, done: done) }

    private func run(_ arguments: [String], done: @escaping (Bool) -> Void = { _ in }) {
        guard !working else { return }
        guard let cmd = try? BrainLaunch.pythonCommand(
            arguments, install: BrainProcess.readInstall(), bundlePath: appPath,
            uvCandidates: BrainProcess.uvCandidates, exists: { FileManager.default.fileExists(atPath: $0) })
        else {
            error = BrainLaunch.notInstalledMessage
            done(false)
            return
        }
        working = true
        let runner = UpdateCheck.Runner(command: cmd)
        work.async { [weak self] in
            let got = runner.run(arguments, timeout: 30).flatMap(ContextSettings.parse)
            DispatchQueue.main.async {
                guard let self else { return }
                self.working = false
                if let got {
                    self.answer = got
                    self.error = got.ok ? nil : got.error
                } else {
                    self.error = "The brain did not answer. Try again in a moment."
                }
                done(got?.ok == true)
            }
        }
    }
}

struct ContextSettingsView: View {
    @ObservedObject var state: AppState
    @StateObject var model = ContextModel()
    @ViewState var draft = ""
    @ViewState var draftLoaded = false
    @ViewState var showSystem = false

    var prefs: ContextSettings.Prefs { model.answer.prefs }

    var body: some View {
        Form {
            Section(header: FormHeader("What the model is sent")) {
                Text("Each turn, the planner model gets the rules, your request, the screen and the parts below. Turn a part off to leave it out. Leaving a part out never turns a safety check off: the safety check still reads the screen and the app. Changes apply to the next task.")
                    .font(T.callout).foregroundStyle(P.ink2)
                ForEach(model.answer.sections) { s in
                    Toggle(isOn: Binding(get: { prefs.on(s.key) }, set: { model.set(section: s.key, on: $0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.label)
                            Text(s.detail).font(T.callout).foregroundStyle(P.ink2)
                        }
                    }
                    .disabled(model.working)
                }
            }
            instructionsSection
            Section(header: FormHeader("Always sent (not editable here)")) {
                ForEach(model.answer.locked) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(P.ink3)
                            Text(item.label)
                        }
                        Text(item.detail).font(T.callout).foregroundStyle(P.ink2)
                    }
                }
            }
            lastSentSection
            Section {
                HStack {
                    if let why = model.error { Text(why).font(T.callout).foregroundStyle(.red) }
                    Spacer()
                    Button("Restore defaults") {
                        model.reset { ok in if ok { draft = "" } }
                    }
                    .disabled(model.working)
                    .accessibilityHint("Sends every part again and removes your instructions.")
                }
            }
        }
        .onAppear { model.refresh() }
        .onReceive(model.$answer) { a in
            // Fill the editor once with what the brain stored.
            if !draftLoaded, a.sections.count > 0 { draft = a.prefs.instructions; draftLoaded = true }
        }
    }

    var instructionsSection: some View {
        Section(header: FormHeader("Your instructions")) {
            Text("Standing preferences for every task, such as the language to answer in or how to name files. They never override the safety rules, and sends, deletes, payments and passwords still ask.")
                .font(T.callout).foregroundStyle(P.ink2)
            TextEditor(text: $draft).font(T.body).frame(height: 70)
            HStack {
                Text("\(draft.count) / \(model.answer.limits.instructionsChars)")
                    .font(T.mono.monospacedDigit())
                    .foregroundStyle(draft.count > model.answer.limits.instructionsChars ? .red : P.ink3)
                Spacer()
                Button("Save") { model.save(instructions: draft) { ok in if ok { draft = model.answer.prefs.instructions } } }
                    .disabled(model.working || draft.trimmingCharacters(in: .whitespacesAndNewlines) == prefs.instructions
                        || draft.count > model.answer.limits.instructionsChars)
            }
            Picker("Written into", selection: Binding(
                get: { prefs.instructionsWhen },
                set: { model.set(when: $0, everyN: prefs.instructionsEveryN) }
            )) {
                ForEach(ContextSettings.When.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(model.working)
            if prefs.instructionsWhen == .everyNTurns {
                Stepper(value: Binding(
                    get: { prefs.instructionsEveryN },
                    set: { model.set(when: .everyNTurns, everyN: $0) }
                ), in: model.answer.limits.everyNRange) {
                    HStack { Text("Every"); Spacer(); Text("\(prefs.instructionsEveryN) turns").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2) }
                }
                .disabled(model.working)
            }
        }
    }

    var lastSentSection: some View {
        Section(header: FormHeader("Last turn sent to the planner")) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Not everything that leaves your Mac:").font(T.callout).foregroundStyle(P.ink2)
                ForEach(ContextSettings.previewLimits, id: \.self) { line in
                    Text("• " + line).font(T.callout).foregroundStyle(P.ink2)
                }
            }
            if let c = state.lastContext {
                Text(ContextSettings.summary(c, sections: model.answer.sections))
                    .font(T.callout).foregroundStyle(P.ink2)
                ScrollView {
                    Text(c.text).font(T.mono).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                DisclosureGroup("Rules and command syntax (system prompt)", isExpanded: $showSystem) {
                    ScrollView {
                        Text(c.system).font(T.mono).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 150)
                }
                HStack {
                    Text("Shown here only; never written to a log.").font(T.callout).foregroundStyle(P.ink3)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(c.system + "\n\n" + c.text, forType: .string)
                    }
                    Button("Clear") { state.lastContext = nil }
                }
            } else {
                Text("Nothing yet. Run a task: the text of its latest planner turn shows here.")
                    .font(T.callout).foregroundStyle(P.ink2)
            }
        }
    }
}
