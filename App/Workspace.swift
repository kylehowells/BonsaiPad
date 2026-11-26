import Foundation
import BashInterpreter
import BashCommandKit
import BashSwiftScript
import SwiftJSCore

enum AppPaths {
	static let documents: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
	static let workspace: URL = documents.appendingPathComponent("Workspace", isDirectory: true)
	static let diagnostics: URL = documents.appendingPathComponent("Diagnostics", isDirectory: true)
	static let models: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Models", isDirectory: true)
	static func prepare() {
		for url: URL in [self.workspace, self.diagnostics, self.models] {
			try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
			var value: URL = url
			var values: URLResourceValues = URLResourceValues()
			values.isExcludedFromBackup = true
			try? value.setResourceValues(values)
		}
	}
	static func resolve(_ path: String, root: URL = AppPaths.workspace) throws -> URL {
		let relative: String = path.hasPrefix("/workspace/") ? String(path.dropFirst(11)) : path
		let candidate: URL = root.appendingPathComponent(relative).standardizedFileURL
		var ancestor: URL = candidate
		var missing: [String] = []
		while !FileManager.default.fileExists(atPath: ancestor.path) && ancestor.path != "/" {
			missing.insert(ancestor.lastPathComponent, at: 0)
			ancestor.deleteLastPathComponent()
		}
		var url: URL = ancestor.resolvingSymlinksInPath()
		for component: String in missing { url.appendPathComponent(component) }
		let base: URL = root.standardizedFileURL.resolvingSymlinksInPath()
		guard url.path == base.path || url.path.hasPrefix(base.path + "/") else {
			throw NSError(domain: "Workspace", code: 1, userInfo: [NSLocalizedDescriptionKey: "Path leaves workspace"])
		}
		return url
	}
	static func relativePath(for url: URL, root: URL = AppPaths.workspace) throws -> String {
		let base: URL = root.standardizedFileURL.resolvingSymlinksInPath()
		let canonical: URL = url.standardizedFileURL.resolvingSymlinksInPath()
		let baseComponents: [String] = base.pathComponents
		let components: [String] = canonical.pathComponents
		guard components.count >= baseComponents.count, Array(components.prefix(baseComponents.count)) == baseComponents else {
			throw NSError(domain: "Workspace", code: 2, userInfo: [NSLocalizedDescriptionKey: "File is outside workspace"])
		}
		return components.dropFirst(baseComponents.count).joined(separator: "/")
	}
}

final class EventLog {
	static let shared: EventLog = EventLog()
	private let queue: DispatchQueue = DispatchQueue(label: "Bonsai.EventLog")
	private var entries: [String] = []
	private var browserEntries: [String] = []
	func append(_ text: String) {
		self.queue.async(execute: {
			let line: String = "[\(ISO8601DateFormatter().string(from: Date()))] \(String(text.prefix(24000)))"
			self.entries.append(line)
			if text.hasPrefix("Browser ") || text.hasPrefix("HTTP ") || text.hasPrefix("Preview HTTP:") {
				self.browserEntries.append(line)
				if self.browserEntries.count > 500 { self.browserEntries.removeFirst(self.browserEntries.count - 500) }
			}
			if self.entries.count > 1500 { self.entries.removeFirst(self.entries.count - 1500) }
			try? self.entries.joined(separator: "\n").write(to: AppPaths.diagnostics.appendingPathComponent("console.log"), atomically: true, encoding: .utf8)
		})
	}
	func text() -> String { return self.queue.sync(execute: { self.entries.joined(separator: "\n") }) }
	func browserText() -> String { return self.queue.sync(execute: { self.browserEntries.joined(separator: "\n") }) }
}

/// Serializes the interactive terminal and agent's bash tool onto one sandboxed shell.
actor WorkspaceShell {
	private let shell: BashInterpreter.Shell
	private var running: Bool = false
	init() {
		var environment: Environment = Environment.synthetic(workingDirectory: "/workspace")
		environment.workingDirectory = "/workspace"
		environment["HOME"] = "/workspace"
		let temporary: URL = AppPaths.documents.appendingPathComponent("Scratch", isDirectory: true)
		try? FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
		environment["TMPDIR"] = "/tmp"
		let mapping: PathMapping = PathMapping(mounts: [
			.init(virtual: "/workspace", host: AppPaths.workspace.path),
			.init(virtual: "/tmp", host: temporary.path)
		])
		let shell: BashInterpreter.Shell = BashInterpreter.Shell(fileSystem: MountedFileSystem(mapping: mapping, backing: RealFileSystem()), environment: environment)
		shell.sandbox = Sandbox.confined(to: mapping, home: "/workspace", temporaryDirectory: temporary)
		shell.registerStandardCommands()
		shell.registerSwiftJS()
		shell.registerSwiftScript()
		shell.registerLinux()
		self.shell = shell
	}
	func run(_ command: String) async -> String {
		while self.running {
			do { try await Task.sleep(nanoseconds: 50_000_000) }
			catch { return "Shell cancelled" }
		}
		self.running = true
		defer { self.running = false }
		EventLog.shared.append("$ \(command)")
		do {
			let invocation: BashInterpreter.Shell = self.shell.copy()
			let capture: ShellCapture = ShellCapture()
			invocation.stdout = OutputSink(bufferingPolicy: .bufferingOldest(0), onWrite: { data in capture.append(data) })
			invocation.stderr = OutputSink(bufferingPolicy: .bufferingOldest(0), onWrite: { data in capture.append(data) })
			let status: ExitStatus = try await invocation.run(command)
			let text: String = capture.text + "\n[exit \(status)]"
			EventLog.shared.append("Shell exit \(status)")
			return String(text.prefix(24000))
		}
		catch { return "Shell error: \(error.localizedDescription)" }
	}
}

private final class ShellCapture: @unchecked Sendable {
	private let lock: NSLock = NSLock()
	private var data: Data = Data()
	func append(_ chunk: Data) {
		self.lock.lock()
		let remaining: Int = max(0, 24000 - self.data.count)
		self.data.append(chunk.prefix(remaining))
		self.lock.unlock()
		EventLog.shared.append(String(decoding: chunk.prefix(24000), as: UTF8.self))
	}
	var text: String {
		self.lock.lock()
		defer { self.lock.unlock() }
		return String(decoding: self.data, as: UTF8.self)
	}
}
