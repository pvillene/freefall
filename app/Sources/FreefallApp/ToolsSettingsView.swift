import FreefallClient
import FreefallCore
import SwiftUI

/// Settings > Tools: runs the brain's `tools --json` with its own Python (the
/// bundled one first), off the main thread, like AppNotesModel. The brain
/// stores the servers; this only shows and changes them.
final class ToolsModel: ObservableObject {
    @Published private(set) var answer = ToolServers.empty
    @Published private(set) var error: String?
    @Published private(set) var working = false
    /// The tools of the server last listed with "List tools", by server.
    @Published private(set) var listed: [String: [ToolServers.Tool]] = [:]
    private let work = DispatchQueue(label: "ai.freefall.tools")
    private let appPath: String

    init(appPath: String = Bundle.main.bundleURL.path) {
        self.appPath = appPath
    }

    func refresh() { run(ToolServers.listArguments) }
    func add(name: String, command: String, args: [String], done: @escaping (Bool) -> Void = { _ in }) {
        run(ToolServers.addArguments(name: name, command: command, args: args), done: done)
    }
    func remove(name: String) {
        listed[name] = nil
        run(ToolServers.removeArguments(name: name))
    }
    /// Starts the server once to list its tools; calls none of them.
    func probe(name: String) {
        run(ToolServers.probeArguments(name: name), timeout: 25) { [weak self] ok in
            guard let self, ok, let tools = self.answer.tools else { return }
            self.listed[name] = tools
        }
    }
    func set(name: String, tool: String, enabled: Bool) {
        run(ToolServers.setArguments(name: name, tool: tool, enabled: enabled)) { [weak self] ok in
            guard let self, ok, var tools = self.listed[name] else { return }
            let on = Set(self.answer.servers[name]?.enabledTools ?? [])
            for i in tools.indices { tools[i].enabled = on.contains(tools[i].name) }
            self.listed[name] = tools
        }
    }

    private func run(_ arguments: [String], timeout: Double = 30, done: @escaping (Bool) -> Void = { _ in }) {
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
            let got = runner.run(arguments, timeout: timeout).flatMap(ToolServers.parse)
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

struct ToolsSettingsView: View {
    @StateObject var model = ToolsModel()
    @ViewState var name = ""
    @ViewState var command = ""
    @ViewState var argsText = ""
    @ViewState var removeServer: String?

    var body: some View {
        Form {
            Section(header: FormHeader("Tool servers (MCP)")) {
                Text("Local MCP servers whose tools the planner and Live mode may use, next to clicks and keys. Every tool starts off; turn on only the ones you need. Every call asks you first and shows the server, the tool and the exact arguments; a call too long to show in full is refused. Results are treated as untrusted text, never as instructions.")
                    .font(T.callout).foregroundStyle(P.ink2)
                Text("Local (stdio) servers only. Changes apply to the next task.")
                    .font(T.callout).foregroundStyle(P.ink3)
            }
            ForEach(model.answer.serverNames, id: \.self) { server in
                serverSection(server)
            }
            Section(header: FormHeader("Add a local server")) {
                TextField("Name", text: $name, prompt: Text("letters, digits, - or _"))
                TextField("Command", text: $command, prompt: Text("/path/to/program"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Arguments, one per line").font(T.callout).foregroundStyle(P.ink2)
                    TextEditor(text: $argsText).font(T.mono).frame(height: 54)
                }
                Text("It runs as you, with HOME, PATH, SHELL, TERM, USER and LOGNAME from your environment and nothing else: no API key is passed to it. Listing its tools starts it once.")
                    .font(T.callout).foregroundStyle(P.ink3)
                Button("Add server") {
                    model.add(name: name, command: command, args: ToolServers.splitArguments(argsText)) { ok in
                        if ok { name = ""; command = ""; argsText = "" }
                    }
                }
                .disabled(model.working || !ToolServers.validName(name)
                    || command.trimmingCharacters(in: .whitespaces).isEmpty)
                if let why = model.error { Text(why).font(T.callout).foregroundStyle(.red) }
            }
        }
        .confirmationDialog(
            "Remove the tool server \(removeServer ?? "")?",
            isPresented: Binding(get: { removeServer != nil }, set: { if !$0 { removeServer = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove server", role: .destructive) {
                if let s = removeServer { model.remove(name: s) }
                removeServer = nil
            }
            Button("Cancel", role: .cancel) { removeServer = nil }
        } message: {
            Text("Its tools are no longer offered. The program itself is not deleted.")
        }
        .onAppear { model.refresh() }
    }

    @ViewBuilder
    func serverSection(_ server: String) -> some View {
        let spec = model.answer.servers[server]
        Section(header: FormHeader(server)) {
            if let spec {
                Text(([spec.command] + spec.args).joined(separator: " "))
                    .font(T.mono).foregroundStyle(P.ink2).lineLimit(2).textSelection(.enabled)
                Text(spec.enabledTools.isEmpty ? "No tool is on." : "On: " + spec.enabledTools.joined(separator: ", "))
                    .font(T.callout).foregroundStyle(P.ink2)
            }
            HStack {
                Button("List tools") { model.probe(name: server) }.disabled(model.working)
                Spacer()
                Button("Remove") { removeServer = server }.disabled(model.working)
            }
            ForEach(model.listed[server] ?? []) { tool in
                Toggle(isOn: Binding(
                    get: { tool.enabled },
                    set: { model.set(name: server, tool: tool.name, enabled: $0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tool.name).font(T.body)
                        if !tool.description.isEmpty {
                            Text(tool.description).font(T.callout).foregroundStyle(P.ink2).lineLimit(2)
                        }
                        Text(tool.readOnlyHint
                            ? "The server says it only reads (not checked). Still asks every time."
                            : "May change things. Asks every time.")
                            .font(T.callout).foregroundStyle(P.ink3)
                    }
                }
                .disabled(model.working)
            }
        }
    }
}
