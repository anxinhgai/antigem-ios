// Swift 5 · iOS 15.0+ · Agent tool surface
// The Android app gets its tools from MCP servers and CLI binaries. Here the
// four that actually carry an agent session are native: read, write, list, and
// run. `run` is the interesting one — see PORTING.md ("exec") for what a shell
// on iOS can and cannot be.

import Foundation

final class ToolRegistry {
    var workspaceRoot: String = NSHomeDirectory()
    /// Set by AgentRuntime; used to hand shell work to the bridge, which owns
    /// whatever exec layer this build ships (bundled native shell or a helper).
    var execHandler: ((String) async -> String)?

    // MARK: - Schemas handed to the model

    var schemas: [[String: Any]] {
        [
            [
                "name": "read_file",
                "description": "Read a UTF-8 text file from the project workspace. Returns the file contents.",
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Path relative to the workspace, or absolute."]
                    ],
                    "required": ["path"]
                ]
            ],
            [
                "name": "write_file",
                "description": "Create or overwrite a UTF-8 text file in the workspace. Parent directories are created.",
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string"],
                        "content": ["type": "string"]
                    ],
                    "required": ["path", "content"]
                ]
            ],
            [
                "name": "list_dir",
                "description": "List directory entries, one per line, directories suffixed with /.",
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Defaults to the workspace root."]
                    ],
                    "required": [] as [String]
                ]
            ],
            [
                "name": "run_command",
                "description": "Run a shell command in the workspace and return combined stdout+stderr. Long output is truncated.",
                "input_schema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string"]
                    ],
                    "required": ["command"]
                ]
            ]
        ]
    }

    // MARK: - Dispatch

    func execute(_ call: ToolCall) async -> String {
        switch call.name {
        case "read_file":
            guard let path = resolve(call.arguments["path"] as? String) else { return "error: bad path" }
            return readFile(path)

        case "write_file":
            guard let path = resolve(call.arguments["path"] as? String) else { return "error: bad path" }
            return writeFile(path, content: call.arguments["content"] as? String ?? "")

        case "list_dir":
            guard let path = resolve(call.arguments["path"] as? String) else { return "error: bad path" }
            return listDir(path)

        case "run_command":
            guard let command = call.arguments["command"] as? String, !command.isEmpty else {
                return "error: empty command"
            }
            if let handler = execHandler {
                let output = await handler(command)
                return String(output.prefix(16_000))
            }
            return "error: no shell available in this build (see PORTING.md / exec)"

        default:
            return "error: unknown tool \(call.name)"
        }
    }

    // MARK: - Filesystem

    /// Keeps the agent inside the workspace unless it reaches for an absolute
    /// path — which a TrollStore build is genuinely allowed to touch, so the
    /// only hard rule is no `..` games.
    private func resolve(_ path: String?) -> String? {
        guard let path = path, !path.isEmpty else { return nil }
        guard !path.contains("..") else { return nil }
        if path.hasPrefix("/") { return path }
        return (workspaceRoot as NSString).appendingPathComponent(path)
    }

    private func readFile(_ path: String) -> String {
        guard let data = FileManager.default.contents(atPath: path) else {
            return "error: cannot read \(path)"
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return "error: \(path) is not UTF-8 text (\(data.count) bytes)"
        }
        // 40 KB is the practical ceiling before a single tool result starts
        // eating the context window for no gain.
        return text.count > 40_000 ? String(text.prefix(40_000)) + "\n… truncated" : text
    }

    private func writeFile(_ path: String, content: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        do {
            try content.write(toFile: path, atomically: true, encoding: .utf8)
            return "wrote \(content.count) bytes to \(path)"
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }

    private func listDir(_ path: String) -> String {
        do {
            let entries = try FileManager.default.contentsOfDirectory(atPath: path)
                .sorted()
                .map { name -> String in
                    var isDirectory: ObjCBool = false
                    let full = (path as NSString).appendingPathComponent(name)
                    FileManager.default.fileExists(atPath: full, isDirectory: &isDirectory)
                    return isDirectory.boolValue ? name + "/" : name
                }
            return entries.isEmpty ? "(empty)" : entries.joined(separator: "\n")
        } catch {
            return "error: \(error.localizedDescription)"
        }
    }
}
