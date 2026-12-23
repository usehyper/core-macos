import AppKit
import SwiftUI

struct StudioDirectoryEntry: Identifiable, Equatable, Sendable {
    let name: String
    let isDirectory: Bool
    let location: String

    var id: String { location }
}

private struct StudioProcessResult: Sendable {
    let exitCode: Int32
    let output: String
    let error: String
}

@MainActor
final class CoreStudioWorkspaceModel: ObservableObject {
    enum Location: Equatable {
        case none
        case local(URL)
        case remote(host: String, path: String)
    }

    @Published private(set) var location: Location = .none
    @Published private(set) var entries: [StudioDirectoryEntry] = []
    @Published private(set) var selectedLocation: String?
    @Published var editorText = "" {
        didSet {
            guard !isLoadingEditor else { return }
            isDirty = selectedLocation != nil && editorText != loadedEditorText
        }
    }
    @Published private(set) var isDirty = false
    @Published private(set) var isBusy = false
    @Published private(set) var status = "Open a directory to begin."
    @Published var isSSHSheetPresented = false
    @Published var sshHost = ""
    @Published var sshPath = "~"

    private var loadedEditorText = ""
    private var isLoadingEditor = false

    var locationTitle: String {
        switch location {
        case .none: "No directory"
        case .local(let url): url.path
        case .remote(let host, let path): "\(host):\(path)"
        }
    }

    var selectedName: String? {
        selectedLocation.map { NSString(string: $0).lastPathComponent }
    }

    func chooseLocalDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Open a directory in Core Studio"
        panel.prompt = "Open"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openLocalDirectory(url)
    }

    func connectSSH() {
        let host = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = sshPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !path.isEmpty else {
            status = "Enter an SSH host and directory."
            return
        }
        isSSHSheetPresented = false
        location = .remote(host: host, path: path)
        selectedLocation = nil
        loadRemoteDirectory(host: host, path: path)
    }

    func refresh() {
        switch location {
        case .none: break
        case .local(let url): openLocalDirectory(url)
        case .remote(let host, let path): loadRemoteDirectory(host: host, path: path)
        }
    }

    func goUp() {
        guard !isDirty else {
            status = "Save or discard the current edit before changing directories."
            return
        }
        switch location {
        case .none: break
        case .local(let url):
            openLocalDirectory(url.deletingLastPathComponent())
        case .remote(let host, let path):
            let parent = NSString(string: path).deletingLastPathComponent
            loadRemoteDirectory(host: host, path: parent.isEmpty ? "/" : parent)
        }
    }

    func open(_ entry: StudioDirectoryEntry) {
        guard !isDirty else {
            status = "Save or discard the current edit before opening another item."
            return
        }
        if entry.isDirectory {
            switch location {
            case .local:
                openLocalDirectory(URL(fileURLWithPath: entry.location, isDirectory: true))
            case .remote(let host, _):
                loadRemoteDirectory(host: host, path: entry.location)
            case .none: break
            }
        } else {
            openFile(entry.location)
        }
    }

    func save() {
        guard let selectedLocation, isDirty else { return }
        switch location {
        case .none: break
        case .local:
            do {
                try editorText.write(toFile: selectedLocation, atomically: true, encoding: .utf8)
                acceptLoadedText(editorText)
                status = "Saved \(NSString(string: selectedLocation).lastPathComponent)."
            } catch {
                status = "Save failed: \(error.localizedDescription)"
            }
        case .remote(let host, _):
            saveRemoteFile(host: host, path: selectedLocation, text: editorText)
        }
    }

    func discardChanges() {
        acceptLoadedText(loadedEditorText)
        status = selectedName.map { "Discarded edits to \($0)." } ?? status
    }

    private func openLocalDirectory(_ url: URL) {
        do {
            let values = try FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: []
            )
            let mapped = try values.compactMap { child -> StudioDirectoryEntry? in
                let resource = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                guard resource.isDirectory == true || resource.isRegularFile == true else { return nil }
                return StudioDirectoryEntry(
                    name: child.lastPathComponent,
                    isDirectory: resource.isDirectory == true,
                    location: child.path
                )
            }
            location = .local(url)
            entries = sorted(mapped)
            selectedLocation = nil
            acceptLoadedText("")
            status = "\(entries.count) items"
        } catch {
            status = "Could not open directory: \(error.localizedDescription)"
        }
    }

    private func openFile(_ path: String) {
        isBusy = true
        status = "Opening \(NSString(string: path).lastPathComponent)…"
        switch location {
        case .local:
            defer { isBusy = false }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                let bytes = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard bytes <= 2_000_000 else {
                    status = "File is larger than the 2 MB editor limit."
                    return
                }
                let text = try String(contentsOfFile: path, encoding: .utf8)
                selectedLocation = path
                acceptLoadedText(text)
                status = "Ready"
            } catch {
                status = "This file is not editable text: \(error.localizedDescription)"
            }
        case .remote(let host, _):
            Task {
                let result = await Self.runSSH(host: host, command: "cat -- \(Self.shellQuote(path))")
                isBusy = false
                guard result.exitCode == 0 else {
                    status = "Remote open failed: \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))"
                    return
                }
                selectedLocation = path
                acceptLoadedText(result.output)
                status = "Ready"
            }
        case .none:
            isBusy = false
        }
    }

    private func loadRemoteDirectory(host: String, path: String) {
        isBusy = true
        status = "Connecting to \(host)…"
        let quotedPath = Self.shellQuote(path)
        let command = """
        cd -- \(quotedPath) && printf '__CORE_PWD__%s\\n' "$PWD" && \
        for entry in ./* ./.??*; do \
          [ -e "$entry" ] || continue; name=${entry#./}; \
          if [ -d "$entry" ]; then printf 'd\\t%s\\n' "$name"; else printf 'f\\t%s\\n' "$name"; fi; \
        done
        """
        Task {
            let result = await Self.runSSH(host: host, command: command)
            isBusy = false
            guard result.exitCode == 0 else {
                status = "SSH failed: \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))"
                entries = []
                return
            }
            let lines = result.output.split(separator: "\n").map(String.init)
            let resolvedPath = lines.first(where: { $0.hasPrefix("__CORE_PWD__") })
                .map { String($0.dropFirst("__CORE_PWD__".count)) } ?? path
            let mapped = lines.compactMap { line -> StudioDirectoryEntry? in
                guard !line.hasPrefix("__CORE_PWD__"), let tab = line.firstIndex(of: "\t") else { return nil }
                let kind = line[..<tab]
                let name = String(line[line.index(after: tab)...])
                guard !name.isEmpty else { return nil }
                let child = resolvedPath == "/" ? "/\(name)" : "\(resolvedPath)/\(name)"
                return StudioDirectoryEntry(name: name, isDirectory: kind == "d", location: child)
            }
            location = .remote(host: host, path: resolvedPath)
            entries = sorted(mapped)
            selectedLocation = nil
            acceptLoadedText("")
            status = "Connected · \(entries.count) items"
        }
    }

    private func saveRemoteFile(host: String, path: String, text: String) {
        isBusy = true
        status = "Saving \(NSString(string: path).lastPathComponent)…"
        Task {
            let result = await Self.runSSH(
                host: host,
                command: "cat > \(Self.shellQuote(path))",
                standardInput: Data(text.utf8)
            )
            isBusy = false
            guard result.exitCode == 0 else {
                status = "Remote save failed: \(result.error.trimmingCharacters(in: .whitespacesAndNewlines))"
                return
            }
            acceptLoadedText(text)
            status = "Saved \(NSString(string: path).lastPathComponent) on \(host)."
        }
    }

    private func acceptLoadedText(_ text: String) {
        isLoadingEditor = true
        loadedEditorText = text
        editorText = text
        isDirty = false
        isLoadingEditor = false
    }

    private func sorted(_ values: [StudioDirectoryEntry]) -> [StudioDirectoryEntry] {
        values.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    nonisolated private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated private static func runSSH(
        host: String,
        command: String,
        standardInput: Data? = nil
    ) async -> StudioProcessResult {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            let inputPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", host, command]
            process.standardOutput = outputPipe
            process.standardError = errorPipe
            if standardInput != nil { process.standardInput = inputPipe }
            do {
                try process.run()
                if let standardInput {
                    inputPipe.fileHandleForWriting.write(standardInput)
                    try? inputPipe.fileHandleForWriting.close()
                }
                process.waitUntilExit()
                return StudioProcessResult(
                    exitCode: process.terminationStatus,
                    output: String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
                    error: String(decoding: errorPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                )
            } catch {
                return StudioProcessResult(exitCode: -1, output: "", error: error.localizedDescription)
            }
        }.value
    }
}

struct CoreStudioWorkspace: View {
    @StateObject private var workspace = CoreStudioWorkspaceModel()
    let onSelectionChanged: (String?) -> Void
    let onSystemDialogStateChanged: (Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(.white.opacity(0.07)).frame(height: 0.5)
            HSplitView {
                navigator
                    .frame(minWidth: 170, idealWidth: 210, maxWidth: 320)
                editor
                    .frame(minWidth: 330, maxWidth: .infinity, maxHeight: .infinity)
            }
            statusBar
        }
        .background(Color(red: 0.018, green: 0.018, blue: 0.022))
        .sheet(isPresented: $workspace.isSSHSheetPresented) {
            sshSheet
        }
        .onChange(of: workspace.selectedLocation) { _, value in
            onSelectionChanged(value)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: chooseLocalDirectory) {
                Label("Open Dir", systemImage: "folder")
            }
            Button { workspace.isSSHSheetPresented = true } label: {
                Label("SSH", systemImage: "network")
            }
            Divider().frame(height: 17)
            Button(action: workspace.goUp) { Image(systemName: "arrow.up") }
                .help("Parent directory")
            Button(action: workspace.refresh) { Image(systemName: "arrow.clockwise") }
                .help("Refresh directory")
            Spacer(minLength: 8)
            Text(workspace.locationTitle)
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.36))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            if workspace.isDirty {
                Button("Discard", action: workspace.discardChanges)
            }
            Button("Save", action: workspace.save)
                .disabled(!workspace.isDirty || workspace.isBusy)
                .keyboardShortcut("s", modifiers: .command)
        }
        .buttonStyle(.borderless)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(0.72))
        .padding(.horizontal, 12)
        .frame(height: 42)
    }

    private func chooseLocalDirectory() {
        onSystemDialogStateChanged(true)
        defer { onSystemDialogStateChanged(false) }
        workspace.chooseLocalDirectory()
    }

    private var navigator: some View {
        VStack(spacing: 0) {
            HStack {
                Text("FILES")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(1)
                    .foregroundStyle(.white.opacity(0.30))
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 32)

            if workspace.entries.isEmpty {
                Text("Open a local or SSH directory.")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.28))
                    .multilineTextAlignment(.center)
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(workspace.entries) { entry in
                            Button { workspace.open(entry) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                        .font(.system(size: 10))
                                        .foregroundStyle(entry.isDirectory ? Color.blue.opacity(0.72) : .white.opacity(0.32))
                                        .frame(width: 14)
                                    Text(entry.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.68))
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(
                                    workspace.selectedLocation == entry.location
                                        ? Color.white.opacity(0.08)
                                        : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 5)
                }
            }
        }
        .background(Color.white.opacity(0.018))
    }

    private var editor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: workspace.selectedLocation == nil ? "square.dashed" : "doc.text")
                    .font(.system(size: 9))
                Text(workspace.selectedName ?? "No file selected")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                if workspace.isDirty {
                    Circle().fill(.white.opacity(0.62)).frame(width: 5, height: 5)
                }
                Spacer()
            }
            .foregroundStyle(.white.opacity(0.44))
            .padding(.horizontal, 12)
            .frame(height: 32)

            Rectangle().fill(.white.opacity(0.06)).frame(height: 0.5)

            if workspace.selectedLocation == nil {
                VStack(spacing: 10) {
                    Image(systemName: "cursorarrow.rays")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.white.opacity(0.18))
                    Text("Select a file to edit")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.30))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $workspace.editorText)
                    .font(.system(size: 12.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.86))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.clear)
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 7) {
            if workspace.isBusy { ProgressView().controlSize(.mini) }
            Text(workspace.status)
                .lineLimit(1)
            Spacer()
            if workspace.isDirty { Text("MODIFIED") }
        }
        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
        .tracking(0.4)
        .foregroundStyle(.white.opacity(0.30))
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(.white.opacity(0.018))
    }

    private var sshSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open an SSH directory")
                .font(.system(size: 17, weight: .semibold))
            Text("Core uses your existing SSH configuration and keys. Password prompts are not requested inside Studio.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            TextField("host or user@host", text: $workspace.sshHost)
                .textFieldStyle(.roundedBorder)
            TextField("remote directory", text: $workspace.sshPath)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { workspace.isSSHSheetPresented = false }
                Button("Connect", action: workspace.connectSSH)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        workspace.sshHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        workspace.sshPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}
