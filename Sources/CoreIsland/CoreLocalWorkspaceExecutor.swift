import CryptoKit
import Darwin
import Foundation
import CoreIslandKit

struct CoreWorkspaceExecutionOutcome: Sendable {
    let success: Bool
    let message: String
    let result: CoreDeviceActionResult
}

enum CoreWorkspaceExecutionError: LocalizedError {
    case invalidPath(String)
    case pathOutsideWorkspace(String)
    case missingDirectory(String)
    case unsupportedAction(String)
    case invalidTextFile(String)
    case fileTooLarge(String)
    case editMatchCount(Int)
    case destructiveCommand

    var errorDescription: String? {
        switch self {
        case .invalidPath(let path): "Invalid workspace path: \(path)"
        case .pathOutsideWorkspace(let path):
            "Path \"\(path)\" is outside the authorized local workspace. Use /workspace or ~/Developer."
        case .missingDirectory(let path): "Working directory does not exist: \(path)"
        case .unsupportedAction(let action): "Unsupported local workspace action: \(action)"
        case .invalidTextFile(let path): "File is not editable UTF-8 text: \(path)"
        case .fileTooLarge(let path): "File is too large for bounded local editing: \(path)"
        case .editMatchCount(let count):
            "Exact edit requires one match, but the old text appeared \(count) times."
        case .destructiveCommand: "Core refused a destructive local command."
        }
    }
}

struct CoreWorkspacePathResolver: Sendable {
    let root: URL

    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true)) {
        self.root = root.standardizedFileURL
    }

    func resolve(_ rawPath: String, allowMissing: Bool = false) throws -> URL {
        let raw = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw CoreWorkspaceExecutionError.invalidPath(rawPath) }

        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let rootPath = root.path
        let candidatePath: String
        if raw == "/workspace" || raw.hasPrefix("/workspace/") {
            candidatePath = rootPath + String(raw.dropFirst("/workspace".count))
        } else if raw == "~/Developer" || raw.hasPrefix("~/Developer/") {
            candidatePath = rootPath + String(raw.dropFirst("~/Developer".count))
        } else if raw == rootPath || raw.hasPrefix(rootPath + "/") {
            candidatePath = raw
        } else if raw == home + "/Developer" || raw.hasPrefix(home + "/Developer/") {
            candidatePath = raw
        } else if raw.hasPrefix("/") || raw.hasPrefix("~") {
            throw CoreWorkspaceExecutionError.pathOutsideWorkspace(raw)
        } else {
            candidatePath = root.appendingPathComponent(raw).path
        }

        let candidate = URL(fileURLWithPath: candidatePath).standardizedFileURL
        let secured = try canonicalizingNearestExistingAncestor(candidate)
        let securedRoot = try canonicalizingNearestExistingAncestor(root)
        guard secured.path == securedRoot.path || secured.path.hasPrefix(securedRoot.path + "/") else {
            throw CoreWorkspaceExecutionError.pathOutsideWorkspace(raw)
        }
        if !allowMissing, !FileManager.default.fileExists(atPath: candidate.path) {
            throw CoreWorkspaceExecutionError.invalidPath(displayPath(candidate))
        }
        return candidate
    }

    func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        guard path == rootPath || path.hasPrefix(rootPath + "/") else { return path }
        return "/workspace" + String(path.dropFirst(rootPath.count))
    }

    func translateCommand(_ command: String) -> String {
        command.replacingOccurrences(
            of: #"(?<![A-Za-z0-9_])\/workspace(?=\/|[\s'\"`;&|)>]|$)"#,
            with: #""${CORE_WORKSPACE_ROOT}""#,
            options: .regularExpression
        )
    }

    private func canonicalizingNearestExistingAncestor(_ url: URL) throws -> URL {
        var ancestor = url.standardizedFileURL
        var missingComponents: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let component = ancestor.lastPathComponent
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else {
                throw CoreWorkspaceExecutionError.invalidPath(url.path)
            }
            missingComponents.insert(component, at: 0)
            ancestor = parent
        }
        return missingComponents.reduce(ancestor.resolvingSymlinksInPath()) {
            $0.appendingPathComponent($1)
        }.standardizedFileURL
    }
}

private struct CoreWorkspaceProcessResult: Sendable {
    let exitCode: Int32
    let output: String
    let timedOut: Bool
}

private struct CoreLocalRuntime {
    let process: Process
    let logURL: URL
    let cwd: URL
    let command: String
    let port: Int
    var expiresAt: Date
}

actor CoreLocalWorkspaceExecutor {
    private static let maxEditableFileBytes = 10_000_000
    private static let excludedDirectories = Set([
        "node_modules", ".git", "dist", "build", ".next", "coverage", ".turbo", ".cache", "venv", "__pycache__",
    ])
    private let resolver: CoreWorkspacePathResolver
    private let logsDirectory: URL
    private var runtimes: [String: CoreLocalRuntime] = [:]

    init(
        root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true),
        logsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Core/runtimes", isDirectory: true)
    ) {
        resolver = CoreWorkspacePathResolver(root: root)
        self.logsDirectory = logsDirectory
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
    }

    func execute(_ action: CoreDeviceActionRequested) async -> CoreWorkspaceExecutionOutcome {
        do {
            switch action.action {
            case "list_files": return try listFiles(action)
            case "find_projects": return try findProjects(action)
            case "read_file": return try readFile(action)
            case "search_files": return try searchFiles(action)
            case "write_file": return try writeFile(action)
            case "edit_file": return try editFile(action)
            case "run_command": return try await runCommand(action)
            case "get_artifact_runtime": return try getArtifactRuntime(action)
            case "stop_artifact_runtime": return try await stopArtifactRuntime(action)
            case "renew_artifact_runtime": return try renewArtifactRuntime(action)
            default: throw CoreWorkspaceExecutionError.unsupportedAction(action.action)
            }
        } catch {
            let message = error.localizedDescription
            return CoreWorkspaceExecutionOutcome(
                success: false,
                message: message,
                result: ["success": .boolean(false), "error": .string(message)]
            )
        }
    }

    private func listFiles(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let requested = try require(action.path, field: "path")
        let root = try resolver.resolve(requested)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CoreWorkspaceExecutionError.missingDirectory(resolver.displayPath(root))
        }
        let maxDepth = min(max(action.depth ?? 3, 1), 12)
        let maxEntries = min(max(action.max ?? 400, 1), 2_000)
        var entries: [CoreJSONValue] = []
        var totalFiles = 0
        var truncated = false

        func walk(_ directory: URL, depth: Int) throws {
            guard depth <= maxDepth, !truncated else { return }
            let children = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            for child in children {
                guard entries.count < maxEntries else { truncated = true; return }
                let values = try child.resourceValues(forKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ])
                guard values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    if Self.excludedDirectories.contains(child.lastPathComponent) { continue }
                    entries.append(.object([
                        "path": .string(relativePath(child, to: root)),
                        "type": .string("dir"),
                    ]))
                    try walk(child, depth: depth + 1)
                } else if values.isRegularFile == true {
                    totalFiles += 1
                    guard matchesFilter(child.lastPathComponent, filter: action.filter) else { continue }
                    var item: [String: CoreJSONValue] = [
                        "path": .string(relativePath(child, to: root)),
                        "type": .string("file"),
                    ]
                    if let size = values.fileSize { item["bytes"] = .integer(size) }
                    entries.append(.object(item))
                }
            }
        }
        try walk(root, depth: 1)
        let path = resolver.displayPath(root)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Listed \(entries.count) items in \(path).",
            result: [
                "success": .boolean(true),
                "path": .string(path),
                "count": .integer(entries.count),
                "truncated": .boolean(truncated),
                "entries": .array(entries),
                "files_present": .integer(totalFiles),
            ]
        )
    }

    private func findProjects(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let query = try require(action.query, field: "query").lowercased()
        let root = try resolver.resolve(action.path ?? "/workspace")
        let maxDepth = min(max(action.maxDepth ?? 4, 1), 8)
        let maxMatches = min(max(action.max ?? 20, 1), 100)
        var projects: [CoreJSONValue] = []

        func walk(_ directory: URL, depth: Int) throws {
            guard depth <= maxDepth, projects.count < maxMatches else { return }
            let manifest = directory.appendingPathComponent("package.json")
            if FileManager.default.fileExists(atPath: manifest.path),
               let data = try? Data(contentsOf: manifest),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let name = json["name"] as? String ?? directory.lastPathComponent
                let relative = relativePath(directory, to: root)
                if name.localizedCaseInsensitiveContains(query) || relative.localizedCaseInsensitiveContains(query) {
                    projects.append(.object([
                        "path": .string(resolver.displayPath(directory)),
                        "name": .string(name),
                        "manifest": .string(resolver.displayPath(manifest)),
                    ]))
                }
            }
            let children = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            for child in children where projects.count < maxMatches {
                let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard
                    values.isSymbolicLink != true,
                    values.isDirectory == true,
                    !Self.excludedDirectories.contains(child.lastPathComponent)
                else { continue }
                try walk(child, depth: depth + 1)
            }
        }
        try walk(root, depth: 1)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Found \(projects.count) matching local projects.",
            result: [
                "success": .boolean(true),
                "query": .string(action.query ?? ""),
                "root": .string(resolver.displayPath(root)),
                "count": .integer(projects.count),
                "projects": .array(projects),
            ]
        )
    }

    private func readFile(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let file = try resolver.resolve(try require(action.path, field: "path"))
        let maxBytes = min(max(action.maxBytes ?? 200_000, 1), 1_000_000)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw CoreWorkspaceExecutionError.invalidTextFile(resolver.displayPath(file))
        }
        guard (values.fileSize ?? 0) <= Self.maxEditableFileBytes else {
            throw CoreWorkspaceExecutionError.fileTooLarge(resolver.displayPath(file))
        }
        let data = try Data(contentsOf: file)
        guard let raw = String(data: data, encoding: .utf8) else {
            throw CoreWorkspaceExecutionError.invalidTextFile(resolver.displayPath(file))
        }
        let lines = raw.components(separatedBy: "\n")
        let start = min(max(action.startLine ?? 1, 1), max(lines.count, 1))
        let end = min(max(action.endLine ?? lines.count, start), lines.count)
        let selected = Array(lines[(start - 1)..<end])
        let selectedText = selected.joined(separator: "\n")
        let content = utf8Prefix(selectedText, maxBytes: maxBytes)
        let path = resolver.displayPath(file)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Read \(path).",
            result: [
                "success": .boolean(true),
                "path": .string(path),
                "total_lines": .integer(lines.count),
                "start_line": .integer(start),
                "end_line": .integer(end),
                "truncated": .boolean(selectedText.utf8.count > maxBytes),
                "content": .string(content),
            ]
        )
    }

    private func searchFiles(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let root = try resolver.resolve(try require(action.path, field: "path"))
        let pattern = try require(action.pattern, field: "pattern")
        let regex: NSRegularExpression
        if let compiled = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            regex = compiled
        } else {
            regex = try NSRegularExpression(
                pattern: NSRegularExpression.escapedPattern(for: pattern),
                options: [.caseInsensitive]
            )
        }
        let maxResults = min(max(action.maxResults ?? 100, 1), 500)
        var matches: [CoreJSONValue] = []
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        while let file = enumerator?.nextObject() as? URL, matches.count < maxResults {
            let values = try file.resourceValues(forKeys: [
                .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator?.skipDescendants() }
                continue
            }
            if values.isDirectory == true, Self.excludedDirectories.contains(file.lastPathComponent) {
                enumerator?.skipDescendants()
                continue
            }
            guard values.isRegularFile == true, (values.fileSize ?? 0) <= 1_000_000 else { continue }
            guard matchesFilter(file.lastPathComponent, filter: action.fileFilter) else { continue }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for (index, line) in text.components(separatedBy: "\n").enumerated() where matches.count < maxResults {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                guard regex.firstMatch(in: line, options: [], range: range) != nil else { continue }
                matches.append(.object([
                    "path": .string(relativePath(file, to: root)),
                    "line": .integer(index + 1),
                    "text": .string(String(line.prefix(1_000))),
                ]))
            }
        }
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Found \(matches.count) local matches.",
            result: [
                "success": .boolean(true),
                "path": .string(resolver.displayPath(root)),
                "pattern": .string(pattern),
                "count": .integer(matches.count),
                "matches": .array(matches),
            ]
        )
    }

    private func writeFile(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let file = try resolver.resolve(try require(action.path, field: "path"), allowMissing: true)
        let content = try require(action.content, field: "content")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file, atomically: true, encoding: .utf8)
        let path = resolver.displayPath(file)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Wrote \(content.utf8.count) bytes to \(path).",
            result: [
                "success": .boolean(true),
                "path": .string(path),
                "bytes": .integer(content.utf8.count),
            ]
        )
    }

    private func editFile(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let file = try resolver.resolve(try require(action.path, field: "path"))
        let old = try require(action.oldString, field: "old_string")
        let new = try require(action.newString, field: "new_string")
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw CoreWorkspaceExecutionError.invalidTextFile(resolver.displayPath(file))
        }
        guard (values.fileSize ?? 0) <= Self.maxEditableFileBytes else {
            throw CoreWorkspaceExecutionError.fileTooLarge(resolver.displayPath(file))
        }
        guard let source = try? String(contentsOf: file, encoding: .utf8) else {
            throw CoreWorkspaceExecutionError.invalidTextFile(resolver.displayPath(file))
        }
        let count = source.components(separatedBy: old).count - 1
        guard action.replaceAll == true ? count > 0 : count == 1 else {
            throw CoreWorkspaceExecutionError.editMatchCount(count)
        }
        let updated: String
        if action.replaceAll == true {
            updated = source.replacingOccurrences(of: old, with: new)
        } else if let range = source.range(of: old) {
            updated = source.replacingCharacters(in: range, with: new)
        } else {
            throw CoreWorkspaceExecutionError.editMatchCount(0)
        }
        try updated.write(to: file, atomically: true, encoding: .utf8)
        let path = resolver.displayPath(file)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Edited \(path).",
            result: [
                "success": .boolean(true),
                "path": .string(path),
                "replacements": .integer(action.replaceAll == true ? count : 1),
            ]
        )
    }

    private func runCommand(_ action: CoreDeviceActionRequested) async throws -> CoreWorkspaceExecutionOutcome {
        let command = try require(action.command, field: "command")
        guard !isDestructive(command) else { throw CoreWorkspaceExecutionError.destructiveCommand }
        let cwd = try resolver.resolve(action.cwd ?? "/workspace")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CoreWorkspaceExecutionError.missingDirectory(resolver.displayPath(cwd))
        }
        let translated = resolver.translateCommand(command)
        if action.background == true {
            return try await startRuntime(command: command, translatedCommand: translated, cwd: cwd, action: action)
        }

        let timeout = TimeInterval(min(max(action.timeoutMS ?? 120_000, 1_000), 600_000)) / 1_000
        let result = try await executeProcess(command: translated, cwd: cwd, timeout: timeout)
        let displayCwd = resolver.displayPath(cwd)
        let success = result.exitCode == 0 && !result.timedOut
        var evidence: CoreDeviceActionResult = [
            "success": .boolean(success),
            "executed": .boolean(true),
            "command": .string(command),
            "cwd": .string(displayCwd),
            "exit_code": .integer(Int(result.exitCode)),
            "timed_out": .boolean(result.timedOut),
            "output": .string(String(result.output.prefix(40_000))),
        ]
        if !success {
            evidence["failure_kind"] = .string(result.timedOut ? "timeout" : "command_exit")
        }
        return CoreWorkspaceExecutionOutcome(
            success: success,
            message: success ? "Local command completed." : result.timedOut ? "Local command timed out." : "Local command exited with status \(result.exitCode).",
            result: evidence
        )
    }

    private func startRuntime(
        command: String,
        translatedCommand: String,
        cwd: URL,
        action: CoreDeviceActionRequested
    ) async throws -> CoreWorkspaceExecutionOutcome {
        if let (runtimeID, existing) = runtimes.first(where: {
            $0.value.process.isRunning
                && $0.value.cwd.standardizedFileURL == cwd.standardizedFileURL
                && $0.value.command == command
        }) {
            return runtimeOutcome(
                runtimeID: runtimeID,
                process: existing.process,
                logURL: existing.logURL,
                cwd: existing.cwd,
                command: existing.command,
                port: existing.port,
                reused: true
            )
        }
        guard let port = availablePort(preferred: action.port ?? 4173) else {
            throw CoreWorkspaceExecutionError.invalidPath("No local preview port is available in 4173-4199.")
        }
        let launchCommand = commandWithPort(translatedCommand, port: port)
        let digest = SHA256.hash(data: Data("\(cwd.path)\n\(launchCommand)\n\(port)".utf8))
            .prefix(10).map { String(format: "%02x", $0) }.joined()
        let runtimeID = "artifact.runtime.\(digest)"
        if let existing = runtimes[runtimeID], existing.process.isRunning {
            return runtimeOutcome(
                runtimeID: runtimeID,
                process: existing.process,
                logURL: existing.logURL,
                cwd: cwd,
                command: command,
                port: port,
                reused: true
            )
        }

        let logURL = logsDirectory.appendingPathComponent("\(runtimeID).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Do not prepend `exec` to an arbitrary shell expression. For a
        // compound command such as `cd /workspace/app && npm run preview`, zsh
        // applies `exec` to the `cd` builtin and exits successfully before the
        // server starts. The shell already owns the foreground process and is
        // the supervised handle retained below.
        process.arguments = ["-lc", launchCommand]
        process.currentDirectoryURL = cwd
        process.standardOutput = logHandle
        process.standardError = logHandle
        process.environment = processEnvironment(port: port)
        try process.run()
        let readinessDeadline = Date().addingTimeInterval(10)
        while process.isRunning, !portHasListener(port), Date() < readinessDeadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try? logHandle.synchronize()
        guard process.isRunning, portHasListener(port) else {
            let exitedBeforeReady = !process.isRunning
            if process.isRunning {
                process.terminate()
                let terminationDeadline = Date().addingTimeInterval(1)
                while process.isRunning, Date() < terminationDeadline {
                    try await Task.sleep(for: .milliseconds(50))
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
            }
            try? logHandle.close()
            let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            let exitCode = process.terminationStatus
            return CoreWorkspaceExecutionOutcome(
                success: false,
                message: exitedBeforeReady
                    ? "Local runtime exited with status \(exitCode)."
                    : "Local runtime did not become ready on port \(port).",
                result: [
                    "success": .boolean(false),
                    "executed": .boolean(true),
                    "background": .boolean(true),
                    "supervised": .boolean(true),
                    "command": .string(command),
                    "cwd": .string(resolver.displayPath(cwd)),
                    "exit_code": .integer(Int(exitCode)),
                    "output": .string(String(output.prefix(40_000))),
                ]
            )
        }

        let ttl = TimeInterval(min(max(action.ttlSeconds ?? 86_400, 300), 604_800))
        runtimes[runtimeID] = CoreLocalRuntime(
            process: process,
            logURL: logURL,
            cwd: cwd,
            command: command,
            port: port,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        scheduleExpiry(runtimeID, after: ttl)
        return runtimeOutcome(
            runtimeID: runtimeID,
            process: process,
            logURL: logURL,
            cwd: cwd,
            command: command,
            port: port,
            reused: false
        )
    }

    private func runtimeOutcome(
        runtimeID: String,
        process: Process,
        logURL: URL,
        cwd: URL,
        command: String,
        port: Int,
        reused: Bool
    ) -> CoreWorkspaceExecutionOutcome {
        let runtimeURL = "http://127.0.0.1:\(port)"
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: reused ? "Reused local runtime at \(runtimeURL)." : "Started local runtime at \(runtimeURL).",
            result: [
                "success": .boolean(true),
                "executed": .boolean(true),
                "background": .boolean(true),
                "supervised": .boolean(true),
                "reused": .boolean(reused),
                "command": .string(command),
                "cwd": .string(resolver.displayPath(cwd)),
                "pid": .integer(Int(process.processIdentifier)),
                "port": .integer(port),
                "runtime_id": .string(runtimeID),
                "runtime_url": .string(runtimeURL),
                "log_path": .string(logURL.path),
            ]
        )
    }

    private func stopRuntimeIfExpired(_ runtimeID: String) {
        guard let runtime = runtimes[runtimeID], runtime.expiresAt <= Date() else { return }
        if runtime.process.isRunning { runtime.process.terminate() }
        runtimes.removeValue(forKey: runtimeID)
    }

    private func getArtifactRuntime(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let runtimeID = try require(action.runtimeID, field: "runtime_id")
        guard let runtime = runtimes[runtimeID] else {
            return CoreWorkspaceExecutionOutcome(
                success: false,
                message: "Local runtime was not found.",
                result: [
                    "success": .boolean(false),
                    "found": .boolean(false),
                    "runtime_id": .string(runtimeID),
                ]
            )
        }
        let running = runtime.process.isRunning
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: running ? "Local runtime is running." : "Local runtime has stopped.",
            result: [
                "success": .boolean(true),
                "found": .boolean(true),
                "running": .boolean(running),
                "status": .string(running ? "running" : "stopped"),
                "runtime_id": .string(runtimeID),
                "runtime_url": .string("http://127.0.0.1:\(runtime.port)"),
                "pid": .integer(Int(runtime.process.processIdentifier)),
                "port": .integer(runtime.port),
                "command": .string(runtime.command),
                "project_path": .string(resolver.displayPath(runtime.cwd)),
                "log_path": .string(runtime.logURL.path),
                "expires_at": .string(runtime.expiresAt.ISO8601Format()),
            ]
        )
    }

    private func stopArtifactRuntime(_ action: CoreDeviceActionRequested) async throws -> CoreWorkspaceExecutionOutcome {
        let runtimeID = try require(action.runtimeID, field: "runtime_id")
        guard let runtime = runtimes[runtimeID] else {
            return CoreWorkspaceExecutionOutcome(
                success: true,
                message: "Local runtime was already stopped.",
                result: [
                    "success": .boolean(true),
                    "found": .boolean(false),
                    "stopped": .boolean(true),
                    "runtime_id": .string(runtimeID),
                ]
            )
        }
        let timeout = TimeInterval(min(max(action.timeoutSeconds ?? 10, 1), 60))
        if runtime.process.isRunning {
            runtime.process.terminate()
            let deadline = Date().addingTimeInterval(timeout)
            while runtime.process.isRunning, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if runtime.process.isRunning { kill(runtime.process.processIdentifier, SIGKILL) }
        }
        runtimes.removeValue(forKey: runtimeID)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Stopped local runtime.",
            result: [
                "success": .boolean(true),
                "found": .boolean(true),
                "stopped": .boolean(true),
                "runtime_id": .string(runtimeID),
                "runtime_url": .string("http://127.0.0.1:\(runtime.port)"),
            ]
        )
    }

    private func renewArtifactRuntime(_ action: CoreDeviceActionRequested) throws -> CoreWorkspaceExecutionOutcome {
        let runtimeID = try require(action.runtimeID, field: "runtime_id")
        guard var runtime = runtimes[runtimeID], runtime.process.isRunning else {
            return CoreWorkspaceExecutionOutcome(
                success: false,
                message: "Owned running local runtime was not found.",
                result: [
                    "success": .boolean(false),
                    "found": .boolean(false),
                    "runtime_id": .string(runtimeID),
                ]
            )
        }
        let ttl = TimeInterval(min(max(action.ttlSeconds ?? 86_400, 300), 604_800))
        runtime.expiresAt = Date().addingTimeInterval(ttl)
        runtimes[runtimeID] = runtime
        scheduleExpiry(runtimeID, after: ttl)
        return CoreWorkspaceExecutionOutcome(
            success: true,
            message: "Renewed local runtime lease.",
            result: [
                "success": .boolean(true),
                "renewed": .boolean(true),
                "runtime_id": .string(runtimeID),
                "runtime_url": .string("http://127.0.0.1:\(runtime.port)"),
                "ttl_seconds": .integer(Int(ttl)),
                "expires_at": .string(runtime.expiresAt.ISO8601Format()),
            ]
        )
    }

    private func scheduleExpiry(_ runtimeID: String, after ttl: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(ttl))
            await self?.stopRuntimeIfExpired(runtimeID)
        }
    }

    private func executeProcess(command: String, cwd: URL, timeout: TimeInterval) async throws -> CoreWorkspaceProcessResult {
        let token = UUID().uuidString
        let outputURL = logsDirectory.appendingPathComponent("command-\(token).log")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: outputURL)
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: outputURL)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-o", "pipefail", "-lc", command]
        process.currentDirectoryURL = cwd
        process.standardOutput = handle
        process.standardError = handle
        process.environment = processEnvironment()
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let timedOut = process.isRunning
        if timedOut {
            process.terminate()
            try await Task.sleep(for: .milliseconds(150))
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
        try? handle.synchronize()
        let output = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
        return CoreWorkspaceProcessResult(
            exitCode: process.terminationStatus,
            output: String(output.suffix(1_000_000)),
            timedOut: timedOut
        )
    }

    private func availablePort(preferred: Int) -> Int? {
        let range = 4173...4199
        let candidates = range.contains(preferred)
            ? [preferred] + range.filter { $0 != preferred }
            : Array(range)
        return candidates.first { !portHasListener($0) }
    }

    private func portHasListener(_ port: Int) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func processEnvironment(port: Int? = nil) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        environment["CORE_WORKSPACE_ROOT"] = resolver.root.path
        if let port {
            // Vite and other preview servers treat the presence of CI as a
            // non-interactive one-shot request and may exit 0 before opening a
            // listener. Builds keep CI semantics; supervised runtimes do not.
            environment.removeValue(forKey: "CI")
            environment["PORT"] = String(port)
        } else {
            environment["CI"] = "1"
        }
        return environment
    }

    private func commandWithPort(_ command: String, port: Int) -> String {
        if command.range(of: #"(?:^|\s)--port(?:=|\s+)\d{2,5}(?=\s|$)"#, options: .regularExpression) != nil {
            return command.replacingOccurrences(
                of: #"(^|\s)--port(?:=|\s+)\d{2,5}(?=\s|$)"#,
                with: "$1--port \(port)",
                options: .regularExpression
            )
        }
        if command.range(of: #"(?:^|\s)PORT=\d{2,5}(?=\s|$)"#, options: .regularExpression) != nil {
            return command.replacingOccurrences(
                of: #"(^|\s)PORT=\d{2,5}(?=\s|$)"#,
                with: "$1PORT=\(port)",
                options: .regularExpression
            )
        }
        return "\(command) --port \(port)"
    }

    private func isDestructive(_ command: String) -> Bool {
        let patterns = [
            #"rm\s+(?:-[A-Za-z]*\s+)*\/(?:\s|$)"#,
            #"rm\s+-rf?\s+(?:~|\/|\$HOME)(?:\s|$)"#,
            #"\b(?:mkfs|shutdown|reboot)\b"#,
            #"\bdd\s+[^\n]*of=\/dev\/"#,
            #">\s*\/dev\/disk"#,
        ]
        return patterns.contains { command.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    private func matchesFilter(_ name: String, filter: String?) -> Bool {
        guard let filter, !filter.isEmpty else { return true }
        if filter.contains("*") || filter.contains("?") {
            let escaped = NSRegularExpression.escapedPattern(for: filter)
                .replacingOccurrences(of: #"\*"#, with: ".*")
                .replacingOccurrences(of: #"\?"#, with: ".")
            return name.range(of: "^\(escaped)$", options: [.regularExpression, .caseInsensitive]) != nil
        }
        return name.localizedCaseInsensitiveContains(filter)
    }

    private func utf8Prefix(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var byteCount = 0
        var end = value.startIndex
        while end < value.endIndex {
            let next = value.index(after: end)
            let bytes = value[end..<next].utf8.count
            guard byteCount + bytes <= maxBytes else { break }
            byteCount += bytes
            end = next
        }
        return String(value[..<end])
    }

    private func relativePath(_ child: URL, to root: URL) -> String {
        let prefix = root.standardizedFileURL.path + "/"
        let path = child.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : child.lastPathComponent
    }

    private func require(_ value: String?, field: String) throws -> String {
        guard let value else { throw CoreWorkspaceExecutionError.invalidPath("Missing \(field).") }
        return value
    }
}
