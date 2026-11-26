import Foundation

/// Recording-only events. Normal launches never create or append this file.
@MainActor enum DemoTimeline {
	private static var sequence: Int = 0
	private static var initialized: Bool = false
	static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--record-demo") }
	static func record(_ event: String, fields: [String: Any] = [:]) {
		guard self.enabled else { return }
		let url: URL = AppPaths.diagnostics.appendingPathComponent("demo-events.jsonl")
		if !self.initialized {
			FileManager.default.createFile(atPath: url.path, contents: Data())
			self.initialized = true
		}
		self.sequence += 1
		var entry: [String: Any] = fields
		entry["sequence"] = self.sequence
		entry["event"] = event
		entry["device_uptime_seconds"] = ProcessInfo.processInfo.systemUptime
		entry["device_unix_seconds"] = Date().timeIntervalSince1970
		do {
			var data: Data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
			data.append(0x0A)
			let handle: FileHandle = try FileHandle(forWritingTo: url)
			defer { try? handle.close() }
			try handle.seekToEnd()
			try handle.write(contentsOf: data)
		} catch { EventLog.shared.append("Demo timeline: \(error.localizedDescription)") }
	}
	static func message(_ event: String, index: Int, message: ChatMessage) {
		self.record(event, fields: ["message_index": index, "role": message.role, "kind": message.kind, "text": message.text, "images": (message.images ?? []).map({ $0.filename })])
	}
	/// File round trip bounds the offset between device uptime and the Mac recorder clock.
	static func respondToClockProbe() {
		guard self.enabled else { return }
		let requestURL: URL = AppPaths.diagnostics.appendingPathComponent("demo-clock-request.json")
		guard let data: Data = try? Data(contentsOf: requestURL),
			let request: [String: Any] = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
			let identifier: String = request["id"] as? String else { return }
		try? FileManager.default.removeItem(at: requestURL)
		let response: [String: Any] = ["id": identifier, "device_uptime_seconds": ProcessInfo.processInfo.systemUptime, "device_unix_seconds": Date().timeIntervalSince1970]
		if let encoded: Data = try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]) {
			try? encoded.write(to: AppPaths.diagnostics.appendingPathComponent("demo-clock-response.json"), options: .atomic)
		}
		self.record("clock_sync", fields: response)
	}
}
