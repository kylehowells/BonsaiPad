import Foundation
import AppXplorerServer

/// App Xplorer's router over the existing loopback listener. A launch-only,
/// random URL prefix keeps the debugging API separate from web app resources.
final class WorkshopDebugBridge: @unchecked Sendable {
	private let server: AppXplorerServer = AppXplorerServer()
	private let prefix: String = "/__xplorer/" + UUID().uuidString + "/"
	private let lock: NSLock = NSLock()
	private var jobs: [String: [String: String]] = [:]
	init(executeTool: @escaping @MainActor @Sendable (String) async -> String, openPreview: @escaping @MainActor @Sendable (String) -> Void, evaluatePreview: @escaping @MainActor @Sendable (String) async -> String) {
		self.server.register("/linux/run", description: "Run a Linux command asynchronously; poll /jobs/status with the returned id.", parameters: [ParameterInfo(name: "command", description: "Shell command", required: true), ParameterInfo(name: "directory", description: "Guest working directory", defaultValue: "/workspace"), ParameterInfo(name: "timeout", description: "Command timeout in seconds", defaultValue: "120")], runsOnMainThread: false, handler: { [weak self] request in
			guard let self, let command: String = request.queryParams["command"] else { return .json(["error": "command is required"], status: .badRequest) }
			let directory: String = request.queryParams["directory"] ?? "/workspace"
			let timeout: Int32 = min(900, max(1, Int32(request.queryParams["timeout"] ?? "120") ?? 120))
			return self.startJob(label: command, operation: { await LinuxShell.shared.run(command, directory: directory, timeout: timeout) })
		})
		self.server.register("/agent/tool", description: "Execute the actual agent tool parser and executor without generating model text.", parameters: [ParameterInfo(name: "call", description: "Native model-format tool_call XML", required: true)], runsOnMainThread: false, handler: { [weak self] request in
			guard let self, let call: String = request.queryParams["call"] else { return .json(["error": "call is required"], status: .badRequest) }
			return self.startJob(label: "Agent tool", operation: { await executeTool(call) })
		})
		self.server.register("/jobs/status", description: "Read command or browser evaluation output.", parameters: [ParameterInfo(name: "id", description: "Job id", required: true)], runsOnMainThread: false, handler: { [weak self] request in
			guard let self, let id: String = request.queryParams["id"] else { return .json(["error": "id is required"], status: .badRequest) }
			self.lock.lock()
			let job: [String: String]? = self.jobs[id]
			self.lock.unlock()
			return job.map({ .json($0) }) ?? .json(["error": "Unknown job"], status: .notFound)
		})
		self.server.register("/preview/open", description: "Open a workspace file or localhost HTTP server in Preview.", parameters: [ParameterInfo(name: "url", description: "File path or loopback URL", required: true)], runsOnMainThread: false, handler: { request in
			guard let url: String = request.queryParams["url"] else { return .json(["error": "url is required"], status: .badRequest) }
			Task(operation: { @MainActor in openPreview(url) })
			return .json(["opened": url])
		})
		self.server.register("/preview/evaluate", description: "Evaluate JavaScript in the actual Preview, asynchronously.", parameters: [ParameterInfo(name: "script", description: "JavaScript function body", required: true)], runsOnMainThread: false, handler: { [weak self] request in
			guard let self, let script: String = request.queryParams["script"] else { return .json(["error": "script is required"], status: .badRequest) }
			return self.startJob(label: "Preview JavaScript", operation: { await evaluatePreview(script) })
		})
	}
	func install(on previewServer: PreviewServer) throws {
		previewServer.developmentHandler = { [weak self] target in self?.handle(target) }
		let details: [String: Any] = ["base_url": previewServer.baseURL.absoluteString + String(self.prefix.dropFirst()), "transport": "loopback HTTP; optional paired USB forwarding", "enabled_by": "--app-xplorer"]
		try JSONSerialization.data(withJSONObject: details, options: [.prettyPrinted, .sortedKeys]).write(to: AppPaths.diagnostics.appendingPathComponent("app-xplorer.json"), options: .atomic)
		EventLog.shared.append("App Xplorer development bridge enabled on loopback.")
	}
	private func handle(_ target: String) -> (status: Int, type: String, body: Data)? {
		guard let components: URLComponents = URLComponents(string: "http://localhost" + target), components.path.hasPrefix(self.prefix) else { return nil }
		let path: String = String(components.path.dropFirst(self.prefix.count))
		var query: [String: String] = [:]
		for item: URLQueryItem in components.queryItems ?? [] { query[item.name] = item.value ?? "" }
		let response: Response = self.server.requestHandler.handle(Request(path: "/" + path, queryParams: query))
		return (response.status.rawValue, response.contentType.rawValue, response.body)
	}
	private func startJob(label: String, operation: @escaping @Sendable () async -> String) -> Response {
		let id: String = UUID().uuidString
		self.lock.lock()
		self.jobs[id] = ["id": id, "state": "running", "command": label]
		self.lock.unlock()
		Task.detached(priority: .userInitiated, operation: { [weak self] in
			let output: String = await operation()
			guard let self else { return }
			self.finishJob(id, output: output)
		})
		return .json(["id": id, "state": "running"])
	}
	private func finishJob(_ id: String, output: String) {
		self.lock.lock()
		self.jobs[id]?["state"] = "finished"
		self.jobs[id]?["output"] = output
		self.lock.unlock()
	}
}
