import Foundation

/// Short, serialized control requests; the guest supervisor owns long-lived work.
actor BackgroundProcesses {
	static let shared: BackgroundProcesses = BackgroundProcesses()
	private let session: String = UUID().uuidString.lowercased()
	private var installed: Bool = false
	private var running: Bool = false
	/// Finish each bounded control transaction even if chat Stop is pressed.
	/// The returned id remains discoverable through list; Stop never orphans a job.
	nonisolated func run(_ parameters: [String: String]) async -> String {
		return await Task.detached(priority: .userInitiated, operation: { await self.perform(parameters) }).value
	}
	private func perform(_ parameters: [String: String]) async -> String {
		while self.running { try? await Task.sleep(nanoseconds: 50_000_000) }
		self.running = true
		defer { self.running = false }
		do {
			let action: String = parameters["action"] ?? ""
			guard ["start", "status", "logs", "stop", "list"].contains(action) else { throw Self.error("action must be start, status, logs, stop or list.") }
			var request: [String: Any] = ["action": action, "session": self.session]
			let id: String
			if action == "start" {
				let command: String = parameters["command"] ?? ""
				guard !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, command.utf8.count <= 8192 else { throw Self.error("start requires a command of 1–8192 UTF-8 bytes.") }
				let directory: String = parameters["directory"] ?? "/workspace"
				let url: URL = directory == "/workspace" ? AppPaths.workspace : try AppPaths.resolve(directory)
				var isDirectory: ObjCBool = false
				guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw Self.error("Working directory does not exist in /workspace.") }
				let relative: String = try AppPaths.relativePath(for: url)
				request["directory"] = relative.isEmpty ? "/workspace" : "/workspace/" + relative
				request["command"] = command
				id = UUID().uuidString.lowercased()
			} else if action == "list" { id = "" }
			else {
				guard let value: String = parameters["id"], let uuid: UUID = UUID(uuidString: value) else { throw Self.error("A valid process id is required. Use action=list to find ids.") }
				id = uuid.uuidString.lowercased()
			}
			request["id"] = id
			if action == "logs" {
				let lines: Int = Int(parameters["lines"] ?? "60") ?? 0
				guard (1...200).contains(lines) else { throw Self.error("lines must be between 1 and 200.") }
				request["lines"] = lines
			}
			let helper: String = "/var/lib/bonsaipad/managed-process.py"
			if !self.installed {
				guard let resource: URL = Bundle.main.url(forResource: "managed-process", withExtension: "py") else { throw Self.error("Bundled process supervisor is missing.") }
				let source: String = try String(contentsOf: resource, encoding: .utf8)
				let delimiter: String = "BONSAI_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
				let result: String = await LinuxShell.shared.run("mkdir -p /var/lib/bonsaipad && cat > \(helper) <<'\(delimiter)'\n\(source)\n\(delimiter)", timeout: 30)
				guard result.hasSuffix("[exit 0]") else { throw Self.error("Could not install process supervisor: " + result) }
				self.installed = true
			}
			let data: Data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
			let command: String = "BONSAIPAD_PROCESS_SESSION=\(self.session) BONSAIPAD_PROCESS_ID=\(id) python3 \(helper) \(LinuxShell.quote(data.base64EncodedString()))"
			let result: String = await LinuxShell.shared.run(command, timeout: 30)
			guard let footer: Range<String.Index> = result.range(of: "\n[exit ", options: .backwards) else { throw Self.error(result) }
			let json: String = String(result[..<footer.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
			guard result.hasSuffix("[exit 0]"), let value: Data = json.data(using: .utf8), (try? JSONSerialization.jsonObject(with: value)) != nil else { throw Self.error("Process control failed: " + result) }
			return json
		} catch {
			let data: Data? = try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription], options: [.sortedKeys])
			return data.map({ String(decoding: $0, as: UTF8.self) }) ?? "{\"ok\":false}"
		}
	}
	private static func error(_ message: String) -> NSError { return NSError(domain: "Processes", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
