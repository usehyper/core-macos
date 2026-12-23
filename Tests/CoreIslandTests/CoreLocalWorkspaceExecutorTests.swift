import Foundation
import Testing
import CoreIslandKit
@testable import CoreIsland

@Suite("Authorized local workspace execution")
struct CoreLocalWorkspaceExecutorTests {
    @Test("maps the stable workspace coordinate and refuses symlink escapes")
    func resolvesOnlyInsideAuthorizedRoot() throws {
        let root = temporaryDirectory("workspace")
        let outside = temporaryDirectory("outside")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("escape"),
            withDestinationURL: outside
        )

        let resolver = CoreWorkspacePathResolver(root: root)
        #expect(try resolver.resolve("/workspace", allowMissing: true).path == root.path)
        #expect(throws: CoreWorkspaceExecutionError.self) {
            try resolver.resolve("/workspace/escape/secret.txt", allowMissing: true)
        }
    }

    @Test("recursive discovery never follows workspace symlinks")
    func recursiveDiscoverySkipsSymlinks() async throws {
        let root = temporaryDirectory("recursive-symlink")
        let outside = temporaryDirectory("recursive-outside")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "outside secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try #"{"name":"outside-project"}"#.write(
            to: outside.appendingPathComponent("package.json"),
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        let executor = CoreLocalWorkspaceExecutor(root: root, logsDirectory: root.appendingPathComponent(".logs"))

        let listed = await executor.execute(try action([
            "capability": "core.workspace.list",
            "action": "list_files",
            "path": "/workspace",
            "depth": 4,
        ]))
        let searched = await executor.execute(try action([
            "capability": "core.workspace.search",
            "action": "search_files",
            "path": "/workspace",
            "pattern": "outside secret",
        ]))
        let found = await executor.execute(try action([
            "capability": "core.workspace.project.find",
            "action": "find_projects",
            "path": "/workspace",
            "query": "outside-project",
        ]))

        #expect(listed.success)
        #expect(listed.result["entries"] == .array([]))
        #expect(searched.success)
        #expect(searched.result["count"] == .integer(0))
        #expect(found.success)
        #expect(found.result["count"] == .integer(0))
    }

    @Test("bounded reads reject oversized local files before loading them")
    func oversizedReadFailsClosed() async throws {
        let root = temporaryDirectory("oversized-read")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 10_000_001).write(to: root.appendingPathComponent("huge.txt"))
        let executor = CoreLocalWorkspaceExecutor(root: root, logsDirectory: root.appendingPathComponent(".logs"))

        let result = await executor.execute(try action([
            "capability": "core.workspace.read",
            "action": "read_file",
            "path": "/workspace/huge.txt",
        ]))

        #expect(!result.success)
        #expect(result.message.contains("too large"))
    }

    @Test("writes reads edits and builds on the Mac workspace")
    func executesFileLifecycleLocally() async throws {
        let root = temporaryDirectory("lifecycle")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executor = CoreLocalWorkspaceExecutor(
            root: root,
            logsDirectory: root.appendingPathComponent(".logs")
        )

        let write = await executor.execute(try action([
            "capability": "core.workspace.write",
            "action": "write_file",
            "path": "/workspace/demo/value.txt",
            "content": "alpha\n",
            "reason": "test local lifecycle",
        ]))
        #expect(write.success)
        #expect(try String(contentsOf: root.appendingPathComponent("demo/value.txt"), encoding: .utf8) == "alpha\n")

        let read = await executor.execute(try action([
            "capability": "core.workspace.read",
            "action": "read_file",
            "path": "/workspace/demo/value.txt",
        ]))
        #expect(read.success)
        #expect(read.result["content"] == .string("alpha\n"))

        let edit = await executor.execute(try action([
            "capability": "core.workspace.edit",
            "action": "edit_file",
            "path": "/workspace/demo/value.txt",
            "old_string": "alpha",
            "new_string": "beta",
        ]))
        #expect(edit.success)

        let command = await executor.execute(try action([
            "capability": "core.workspace.run",
            "action": "run_command",
            "command": "printf 'build=' && cat /workspace/demo/value.txt",
            "cwd": "/workspace/demo",
            "timeout_ms": 10_000,
        ]))
        #expect(command.success)
        #expect(command.result["exit_code"] == .integer(0))
        guard case .string(let output) = command.result["output"] else {
            Issue.record("Expected command output")
            return
        }
        #expect(output == "build=beta\n")
    }

    @Test("exact edit refuses ambiguity instead of guessing")
    func exactEditFailsClosed() async throws {
        let root = temporaryDirectory("ambiguous")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "same same".write(to: root.appendingPathComponent("value.txt"), atomically: true, encoding: .utf8)
        let executor = CoreLocalWorkspaceExecutor(root: root, logsDirectory: root.appendingPathComponent(".logs"))

        let result = await executor.execute(try action([
            "capability": "core.workspace.edit",
            "action": "edit_file",
            "path": "/workspace/value.txt",
            "old_string": "same",
            "new_string": "changed",
        ]))

        #expect(!result.success)
        #expect(result.message.contains("appeared 2 times"))
        #expect(try String(contentsOf: root.appendingPathComponent("value.txt"), encoding: .utf8) == "same same")
    }

    @Test("starts verifies inspects and stops one local runtime")
    func controlsLocalRuntimeLifecycle() async throws {
        let root = temporaryDirectory("runtime")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "core runtime".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try #"""
        test -z "${CI:-}" || exit 0
        exec /usr/bin/python3 -c 'import http.server,os; http.server.ThreadingHTTPServer(("127.0.0.1",int(os.environ["PORT"])),http.server.SimpleHTTPRequestHandler).serve_forever()'
        """#.write(to: root.appendingPathComponent("server.sh"), atomically: true, encoding: .utf8)
        let executor = CoreLocalWorkspaceExecutor(root: root, logsDirectory: root.appendingPathComponent(".logs"))
        // A model-authored runtime commonly includes a leading `cd`. This
        // exact compound shape must reach the server instead of exiting after
        // the shell builtin.
        let python = "cd /workspace && /bin/zsh ./server.sh --port 4173"

        let started = await executor.execute(try action([
            "capability": "core.workspace.run",
            "action": "run_command",
            "command": python,
            "cwd": "/workspace",
            "background": true,
            "port": 4173,
            "ttl_seconds": 300,
        ]))
        #expect(started.success)
        guard
            case .string(let runtimeID) = started.result["runtime_id"],
            case .string(let runtimeURL) = started.result["runtime_url"],
            case .integer(let runtimePID) = started.result["pid"]
        else {
            Issue.record("Expected an authoritative local runtime receipt")
            return
        }

        let repeated = await executor.execute(try action([
            "capability": "core.workspace.run",
            "action": "run_command",
            "command": python,
            "cwd": "/workspace",
            "background": true,
            "port": 4173,
            "ttl_seconds": 300,
        ]))
        #expect(repeated.success)
        #expect(repeated.result["runtime_id"] == .string(runtimeID))
        #expect(repeated.result["runtime_url"] == .string(runtimeURL))
        #expect(repeated.result["pid"] == .integer(runtimePID))
        #expect(repeated.result["reused"] == .boolean(true))

        let probe = await executor.execute(try action([
            "capability": "core.workspace.run",
            "action": "run_command",
            "command": "curl -fsS --max-time 5 \(runtimeURL)",
            "cwd": "/workspace",
            "timeout_ms": 10_000,
        ]))
        #expect(probe.success)
        #expect(probe.result["output"] == .string("core runtime"))

        let inspected = await executor.execute(try action([
            "capability": "core.workspace.runtime.get",
            "action": "get_artifact_runtime",
            "runtime_id": runtimeID,
        ]))
        #expect(inspected.success)
        #expect(inspected.result["running"] == .boolean(true))

        let stopped = await executor.execute(try action([
            "capability": "core.workspace.runtime.stop",
            "action": "stop_artifact_runtime",
            "runtime_id": runtimeID,
            "timeout_seconds": 5,
        ]))
        #expect(stopped.success)
        #expect(stopped.result["stopped"] == .boolean(true))
    }

    private func action(_ fields: [String: Any]) throws -> CoreDeviceActionRequested {
        var payload: [String: Any] = [
            "schema_version": 1,
            "invocation_id": "capability.invocation.h\(String(repeating: "a", count: 64))",
            "entity_id": "user.id.h\(String(repeating: "b", count: 64))",
            "device_id": "device.id.h\(String(repeating: "c", count: 64))",
            "conversation_id": "conversation-1",
            "application": "core-studio",
            "bundle_id": "com.hyper.core-island",
            "occurred_at": "2026-09-04T12:00:00.000Z",
        ]
        payload.merge(fields) { _, new in new }
        return try JSONDecoder().decode(
            CoreDeviceActionRequested.self,
            from: JSONSerialization.data(withJSONObject: payload)
        )
    }

    private func temporaryDirectory(_ suffix: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("core-workspace-\(suffix)-\(UUID().uuidString)", isDirectory: true)
    }
}
