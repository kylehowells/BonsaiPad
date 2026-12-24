import Foundation
import CryptoKit

// Inference is serialized on AgentSession.queue; cancel uses an atomic flag.
extension BonsaiRuntime: @unchecked Sendable { }

@MainActor protocol AgentSessionDelegate: AnyObject {
	func agentSessionDidChange(_ session: AgentSession)
	func agentSession(_ session: AgentSession, preview path: String)
	func agentSession(_ session: AgentSession, evaluatePreviewJavaScript script: String) async -> String
	func agentSessionSnapshotPreview(_ session: AgentSession) async throws -> ChatImage
}

extension AgentSessionDelegate {
	func agentSessionSnapshotPreview(_ session: AgentSession) async throws -> ChatImage { throw ChatImageStore.error("Preview snapshots are unavailable.") }
}

/// A local model → tool → result loop. All inference runs on a dedicated serial queue.
@MainActor final class AgentSession {
	weak var delegate: AgentSessionDelegate?
	let runtime: BonsaiRuntime = BonsaiRuntime()
	let shell: WorkspaceShell = WorkspaceShell()
	private let queue: DispatchQueue = DispatchQueue(label: "Bonsai.Inference", qos: .userInitiated)
	private(set) var messages: [ChatMessage] = []
	private(set) var busy: Bool = false
	private(set) var status: String = "Model not loaded"
	var thinking: Bool = false
	private var task: Task<Void, Never>?
	private let transcriptURL: URL = AppPaths.diagnostics.appendingPathComponent(ProcessInfo.processInfo.arguments.contains("--record-demo") ? "demo-conversation.json" : "conversation.json")
	init() {
		if !ProcessInfo.processInfo.arguments.contains("--record-demo"), let data: Data = try? Data(contentsOf: self.transcriptURL), let messages: [ChatMessage] = try? JSONDecoder().decode([ChatMessage].self, from: data) { self.messages = messages }
		while self.messages.last?.role == "assistant" && self.messages.last?.text.isEmpty == true { self.messages.removeLast() }
		self.changed()
	}
	func load(completion: (() -> Void)? = nil) {
		guard !self.busy else { return }
		self.busy = true
		self.status = "Loading 27B model into Metal…"
		DemoTimeline.record("model_load_started")
		self.changed()
		let runtime: BonsaiRuntime = self.runtime
		self.queue.async(execute: {
			var error: NSError?
			var path: URL = ModelAsset.language.localURL
			do {
				path = try ModelStore.prepareLanguage(progress: { fraction in
					DispatchQueue.main.async(execute: { self.status = "Preparing faster Metal packing · \(Int(fraction * 100))% · first load only"; self.changed() })
				})
			} catch {
				let preparationError: NSError = error as NSError
				if preparationError.domain == "Models" && preparationError.code == 1 {
					DispatchQueue.main.async(execute: { self.busy = false; self.status = preparationError.localizedDescription; self.changed() })
					return
				}
				EventLog.shared.append("Metal packing unavailable: \(error.localizedDescription). Loading the original model.")
			}
			let success: Bool = runtime.loadModel(path.path, logPath: AppPaths.diagnostics.appendingPathComponent("runtime.log").path, error: &error)
			DispatchQueue.main.async(execute: {
				self.busy = false
				self.status = success ? self.runtime.metrics : error?.localizedDescription ?? "Load failed"
				DemoTimeline.record(success ? "model_loaded" : "model_load_failed", fields: ["status": self.status])
				self.changed()
				if success { completion?() }
			})
		})
	}
	func stop() { DemoTimeline.record("stop_requested"); self.runtime.cancel(); self.task?.cancel(); self.status = "Stopping…"; self.changed() }
	func reset() { guard !self.busy else { return }; self.messages = []; self.changed() }
	func send(_ text: String, images: [ChatImage] = []) {
		guard !self.busy, self.runtime.loaded, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return }
		if !images.isEmpty && !FileManager.default.fileExists(atPath: ModelAsset.vision.localURL.path) { self.status = "Download the vision projector in Model before sending images."; self.changed(); return }
		self.messages.append(ChatMessage(role: "user", text: text.isEmpty ? "Describe the attached image." : text, images: images.isEmpty ? nil : images))
		DemoTimeline.message("message_started", index: self.messages.count - 1, message: self.messages.last!)
		DemoTimeline.message("message_completed", index: self.messages.count - 1, message: self.messages.last!)
		self.busy = true
		self.task = Task(operation: {
			defer { self.task = nil; self.busy = false; self.changed() }
			var generatingIndex: Int?
			do {
				var round: Int = 0
				while true {
					try Task.checkCancellation()
					round += 1
					self.status = "\(self.thinking ? "Thinking" : "Generating") · step \(round)"
					let prompt: String = self.prompt()
					let index: Int = self.messages.count
					self.messages.append(ChatMessage(role: "assistant", text: "", thinking: self.thinking))
					generatingIndex = index
					DemoTimeline.message("message_started", index: index, message: self.messages[index])
					self.changed()
					let output: String = try await self.generate(prompt, index: index)
					try Task.checkCancellation()
					self.messages[index].text = output
					DemoTimeline.message("message_completed", index: index, message: self.messages[index])
					generatingIndex = nil
					self.status = self.runtime.metrics
					let tools: [ToolInvocation] = AgentPrompt.tools(in: output)
					guard !tools.isEmpty else { DemoTimeline.record("agent_finished", fields: ["status": self.status]); self.changed(); return }
					for tool: ToolInvocation in tools {
						try Task.checkCancellation()
						self.messages[index].kind = "tool"
						self.status = "Running \(tool.name)…"
						DemoTimeline.record("tool_started", fields: ["tool_name": tool.name, "assistant_message_index": index, "arguments": tool.arguments])
						self.changed()
						let result: AgentToolResult = try await self.executeTool(tool)
						DemoTimeline.record("tool_completed", fields: ["tool_name": tool.name, "assistant_message_index": index])
						self.messages.append(ChatMessage(role: "tool", text: result.text, kind: "result", images: result.images.isEmpty ? nil : result.images))
						DemoTimeline.message("message_started", index: self.messages.count - 1, message: self.messages.last!)
						DemoTimeline.message("message_completed", index: self.messages.count - 1, message: self.messages.last!)
					self.changed()
					}
				}
			}
			catch {
				self.status = error is CancellationError ? "Stopped" : error.localizedDescription
				if let index: Int = generatingIndex { DemoTimeline.message("message_interrupted", index: index, message: self.messages[index]) }
				DemoTimeline.record(error is CancellationError ? "agent_stopped" : "agent_failed", fields: ["status": self.status])
				EventLog.shared.append(self.status)
			}
		})
	}
	private func generate(_ prompt: String, index: Int) async throws -> String {
		let runtime: BonsaiRuntime = self.runtime
		let imagePaths: [String] = try AgentPrompt.images(in: self.messages).map({ try ChatImageStore.url(for: $0).path })
		return try await withCheckedThrowingContinuation({ continuation in
			self.queue.async(execute: {
				var error: NSError?
				var lastUpdate: TimeInterval = 0
				var lastSave: TimeInterval = 0
				var firstUpdate: Bool = true
				let update: (String) -> Void = { text in
					let now: TimeInterval = Date.timeIntervalSinceReferenceDate
					guard now - lastUpdate > 0.12 else { return }
					lastUpdate = now
					let save: Bool = now - lastSave > 2
					let first: Bool = firstUpdate && !text.isEmpty
					if first { firstUpdate = false }
					if save { lastSave = now }
					DispatchQueue.main.async(execute: {
						guard index < self.messages.count else { return }
						self.messages[index].text = text
						if first { DemoTimeline.record("message_first_streamed_text", fields: ["message_index": index, "role": "assistant"]) }
						self.status = "Generating · " + runtime.metrics
						if save { try? text.write(to: AppPaths.diagnostics.appendingPathComponent("generation.txt"), atomically: true, encoding: .utf8) }
						self.delegate?.agentSessionDidChange(self)
					})
				}
				let output: String? = imagePaths.isEmpty ? runtime.generate(prompt, maxTokens: 4096, update: update, error: &error) : runtime.generateVision(prompt, imagePaths: imagePaths, projectorPath: ModelAsset.vision.localURL.path, maxTokens: 4096, update: update, error: &error)
				if let output: String = output { continuation.resume(returning: output) }
				else { continuation.resume(throwing: error ?? NSError(domain: "Inference", code: 1)) }
			})
		})
	}
	private func prompt() -> String { return AgentPrompt.render(self.messages, thinking: self.thinking) }
	func execute(_ tool: ToolInvocation) async throws -> String {
		return try await self.executeTool(tool).text
	}
	func executeTool(_ tool: ToolInvocation) async throws -> AgentToolResult {
		if tool.name == "preview_snapshot" {
			guard FileManager.default.fileExists(atPath: ModelAsset.vision.localURL.path) else { return AgentToolResult(text: "Download the vision projector in Model to inspect snapshots.") }
			guard let delegate: AgentSessionDelegate = self.delegate else { return AgentToolResult(text: "Preview is unavailable.") }
			do {
				let image: ChatImage = try await delegate.agentSessionSnapshotPreview(self)
				try Task.checkCancellation()
				return AgentToolResult(text: "Visible Preview snapshot (\(image.width) × \(image.height)). The attached image shows the actual rendered page.", images: [image])
			} catch {
				try Task.checkCancellation()
				return AgentToolResult(text: "Snapshot failed: \(error.localizedDescription)")
			}
		}
		return AgentToolResult(text: try await self.executeTextTool(tool))
	}
	private func executeTextTool(_ tool: ToolInvocation) async throws -> String {
		switch tool.name {
		case "bash": return await self.shell.run(tool.value)
		case "process":
			try Task.checkCancellation()
			let result: String = await BackgroundProcesses.shared.run(tool.parameters)
			try Task.checkCancellation()
			return result
		case "preview":
			if let url: URL = URL(string: tool.value), url.scheme != nil {
				guard url.scheme == "http", ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "") else { return "Preview requires a workspace path or localhost HTTP URL." }
			} else { _ = try AppPaths.resolve(tool.value) }
			self.delegate?.agentSession(self, preview: tool.value)
			try await Task.sleep(nanoseconds: 1_000_000_000)
			return "Opened \(tool.value). Recent browser/server logs:\n" + String(EventLog.shared.browserText().suffix(8000))
		case "browser_logs": return String(EventLog.shared.browserText().suffix(12000))
		case "preview_js":
			guard let delegate: AgentSessionDelegate = self.delegate else { return PreviewJavaScript.error("Preview is unavailable.") }
			let result: String = await delegate.agentSession(self, evaluatePreviewJavaScript: tool.value)
			try Task.checkCancellation()
			return result
		default: return "Unknown tool. Available: bash, process, preview, preview_js, preview_snapshot, browser_logs."
		}
	}
	// Exercises the actual prompt, decoder, parser, and tool executor without replacing the user's conversation.
	func runAgentSmoke(completion: (() -> Void)? = nil) {
		guard self.runtime.loaded, !self.busy else { return }
		self.busy = true
		self.status = "Checking local coding tools…"
		self.changed()
		self.task = Task(operation: {
			defer { self.busy = false; self.changed(); completion?() }
			let python: Bool = ProcessInfo.processInfo.arguments.contains("--agent-python-smoke")
			let folder: String = python ? "Python Agent Check" : "Speed Check"
			let path: String = folder + "/counter-" + String(UUID().uuidString.prefix(6)) + ".html"
			let instruction: String = python ? "Write a Python script in '\(folder)/build.py' that generates '\(path)'. Run that script using python3 through bash. " : "Use bash to write '\(path)'. "
			var history: [ChatMessage] = [ChatMessage(role: "user", text: instruction + "The generated page must be a complete offline click counter: a number, a styled button with a border and shadow, and JavaScript to increase the number when tapped. Keep the entire HTML under 500 characters. Then preview the HTML and check browser_logs. No explanations; give a one-sentence summary after using the tools.")]
			var steps: [[String: Any]] = []
			var report: [String: Any] = ["path": path]
			do {
				for _ in 0..<(python ? 6 : 4) {
					try Task.checkCancellation()
					let prompt: String = AgentPrompt.render(history, thinking: false)
					let runtime: BonsaiRuntime = self.runtime
					let imagePaths: [String] = try AgentPrompt.images(in: history).map({ try ChatImageStore.url(for: $0).path })
					let output: String = try await withCheckedThrowingContinuation({ continuation in
						self.queue.async(execute: {
							var error: NSError?
							let output: String? = imagePaths.isEmpty ? runtime.generate(prompt, maxTokens: 512, update: { _ in }, error: &error) : runtime.generateVision(prompt, imagePaths: imagePaths, projectorPath: ModelAsset.vision.localURL.path, maxTokens: 512, update: { _ in }, error: &error)
							if let output: String { continuation.resume(returning: output) }
							else { continuation.resume(throwing: error ?? NSError(domain: "Inference", code: 1)) }
						})
					})
					try Task.checkCancellation()
					history.append(ChatMessage(role: "assistant", text: output, thinking: false))
					let tools: [ToolInvocation] = AgentPrompt.tools(in: output)
					steps.append(["output": output, "timings": runtime.lastTimings, "tools": tools.map({ $0.name })])
					if tools.isEmpty { break }
					for tool: ToolInvocation in tools {
						let result: AgentToolResult = try await self.executeTool(tool)
						history.append(ChatMessage(role: "tool", text: result.text, kind: "result", images: result.images.isEmpty ? nil : result.images))
					}
				}
				let html: String = try String(contentsOf: AppPaths.resolve(path), encoding: .utf8)
				report["html"] = html
				report["passed"] = html.lowercased().contains("<button") && (!python || history.contains(where: { $0.role == "assistant" && $0.text.contains("python3") }))
				self.status = self.runtime.metrics
			} catch { report["error"] = error.localizedDescription; report["passed"] = false; self.status = error.localizedDescription }
			report["steps"] = steps
			report["history"] = history.map({ ["role": $0.role, "text": $0.text] })
			try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: AppPaths.diagnostics.appendingPathComponent(python ? "agent-python-smoke.json" : "agent-speed-smoke.json"), options: .atomic)
		})
	}
	func runSpeedBenchmark(completion: (() -> Void)? = nil) {
		guard self.runtime.loaded, !self.busy else { return }
		self.busy = true
		self.status = "Benchmarking Metal generation…"
		self.changed()
		let runtime: BonsaiRuntime = self.runtime
		self.queue.async(execute: {
			var runs: [[String: Any]] = []
			do {
				let prompt: String = try String(contentsOf: Bundle.main.url(forResource: "BenchmarkPrompt", withExtension: "txt")!, encoding: .utf8)
				for index: Int in 0..<3 {
					var error: NSError?
					let output: String = runtime.generate(prompt, maxTokens: 256, update: { _ in }, error: &error) ?? ""
					var run: [String: Any] = runtime.lastTimings as? [String: Any] ?? [:]
					run["output"] = output
					run["output_sha256"] = SHA256.hash(data: Data(output.utf8)).map({ String(format: "%02x", $0) }).joined()
					run["error"] = error?.localizedDescription ?? ""
					runs.append(run)
					let report: [String: Any] = ["runs": runs, "arguments": ProcessInfo.processInfo.arguments, "environment": ProcessInfo.processInfo.environment.filter({ $0.key.hasPrefix("GGML_") || $0.key.hasPrefix("LLAMA_") }), "device": ProcessInfo.processInfo.operatingSystemVersionString, "memory": BonsaiRuntime.memoryReport()]
					try JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: AppPaths.diagnostics.appendingPathComponent("speed-benchmark.json"), options: .atomic)
					EventLog.shared.append("Benchmark run \(index + 1)/3: \(runtime.metrics)")
					if error != nil || (runtime.lastTimings["generated_tokens"] as? NSNumber)?.intValue != 256 { break }
				}
			} catch { EventLog.shared.append("Benchmark: \(error.localizedDescription)") }
			DispatchQueue.main.async(execute: { self.busy = false; self.status = runtime.metrics; self.changed(); completion?() })
		})
	}
	func runCacheSmoke(completion: (() -> Void)? = nil) {
		guard self.runtime.loaded, !self.busy else { return }
		self.busy = true
		self.status = "Checking prompt-cache reuse…"
		self.changed()
		let runtime: BonsaiRuntime = self.runtime
		self.queue.async(execute: {
			var error: NSError?
			let firstPrompt: String = AgentPrompt.render([ChatMessage(role: "user", text: "Reply with the single word BONSAI.")], thinking: false)
			let first: String = runtime.generate(firstPrompt, maxTokens: 16, update: { _ in }, error: &error) ?? ""
			let firstMetrics: String = runtime.metrics
			let secondPrompt: String = AgentPrompt.render([ChatMessage(role: "user", text: "Reply with the single word BONSAI."), ChatMessage(role: "assistant", text: first, thinking: false), ChatMessage(role: "user", text: "Reply with the single word READY.")], thinking: false)
			let second: String = runtime.generate(secondPrompt, maxTokens: 16, update: { _ in }, error: &error) ?? ""
			let report: [String: String] = ["first": first, "firstMetrics": firstMetrics, "second": second, "secondMetrics": runtime.metrics, "error": error?.localizedDescription ?? ""]
			try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: AppPaths.diagnostics.appendingPathComponent("cache-test.json"), options: .atomic)
			DispatchQueue.main.async(execute: { self.busy = false; self.status = runtime.metrics; self.changed(); completion?() })
		})
	}
	private func changed() {
		self.delegate?.agentSessionDidChange(self)
		try? JSONEncoder().encode(self.messages).write(to: self.transcriptURL, options: .atomic)
		let state: [String: Any] = ["status": self.status, "busy": self.busy, "loaded": self.runtime.loaded, "metrics": self.runtime.metrics, "messages": self.messages.count, "date": ISO8601DateFormatter().string(from: Date())]
		try? JSONSerialization.data(withJSONObject: state, options: .prettyPrinted).write(to: AppPaths.diagnostics.appendingPathComponent("status.json"), options: .atomic)
	}
}
