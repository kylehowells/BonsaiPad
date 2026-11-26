import Foundation
import BashInterpreter

/// Linux binaries execute in the no-JIT ARM64 interpreter, with only the
/// explicit /workspace bind mount shared with the lightweight shell/preview.
actor LinuxShell {
	static let shared: LinuxShell = LinuxShell()
	private var ready: Bool = false
	private var running: Bool = false
	static func quote(_ value: String) -> String { return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
	func run(_ command: String, directory: String = "/workspace", timeout: Int32 = 120) async -> String {
		while self.running {
			do { try await Task.sleep(nanoseconds: 50_000_000) }
			catch { return "Linux command cancelled" }
		}
		self.running = true
		defer { self.running = false }
		if !self.ready {
			let result: String? = await Task.detached(priority: .userInitiated, operation: {
				let root: URL = AppPaths.models.deletingLastPathComponent().appendingPathComponent("LinuxRoot-v2", isDirectory: true)
				let complete: URL = root.appendingPathComponent(".bonsai-installed")
				do {
					if !FileManager.default.fileExists(atPath: complete.path) {
						guard let archive: URL = Bundle.main.url(forResource: "LinuxRoot", withExtension: "tar.gz") else { return "Bundled Linux image is missing." }
						if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
						EventLog.shared.append("Linux: importing the offline Python / Go / C toolchain…")
						let status: Int32 = BP_LinuxImport(archive.path, root.path)
						guard status == 0 else { return "Linux image import failed: \(String(cString: BP_LinuxImportError()))." }
						try Data().write(to: complete)
						var excluded: URL = root
						var values: URLResourceValues = URLResourceValues()
						values.isExcludedFromBackup = true
						try excluded.setResourceValues(values)
					}
					let status: Int32 = BP_LinuxBoot(root.path, AppPaths.workspace.path)
					guard status == 0 else { return "Linux boot failed (\(status)). Restart the app before retrying." }
					EventLog.shared.append("Linux: Alpine ARM64 ready; /workspace mounted.")
					return nil
				} catch { return "Linux setup: \(error.localizedDescription)" }
			}).value
			if let result: String { return result }
			self.ready = true
		}
		let script: String = "cd \(Self.quote(directory)) && " + command
		EventLog.shared.append("Linux $ " + command)
		let result: String = await withTaskCancellationHandler(operation: {
			return await Task.detached(priority: .userInitiated, operation: {
				guard let output = BP_LinuxRun(script, timeout) else { return "Linux produced no result." }
				defer { BP_LinuxFree(output) }
				return String(cString: output)
			}).value
		}, onCancel: { BP_LinuxCancel() })
		EventLog.shared.append("Linux " + result)
		return result
	}
}

extension BashInterpreter.Shell {
	func registerLinux() {
		for name: String in ["linux", "python", "python3", "pip", "pip3", "lua", "lua5.4", "tcc", "cc", "gcc", "g++", "go", "make", "apk"] {
			self.install(name: name, at: "/usr/bin/" + name, { arguments in
				let shell: BashInterpreter.Shell = BashInterpreter.Shell.bashCurrent
				var args: [String] = Array(arguments.dropFirst())
				let command: String
				if name == "linux" && args.first == "-c" {
					args.removeFirst()
					command = args.first ?? "true"
				} else {
					let binary: String = ["python", "pip", "lua", "cc"].contains(name) ? ["python": "python3", "pip": "pip3", "lua": "lua5.4", "cc": "gcc"][name]! : name
					command = (name == "linux" ? args : [binary] + args).map({ LinuxShell.quote($0) }).joined(separator: " ")
				}
				let output: String = await LinuxShell.shared.run(command.isEmpty ? "uname -a" : command, directory: shell.environment.workingDirectory)
				// Preserve nonzero status for shell && / || and agent recovery.
				guard let footer: Range<String.Index> = output.range(of: "\n[exit ", options: .backwards) else {
					shell.stderr(output + "\n")
					return ExitStatus(1)
				}
				let last: Substring = output[footer.upperBound...]
				let code: Int32 = Int32(last.prefix(while: { $0.isNumber })) ?? 1
				// The status belongs to the command result, never to redirected
				// stdout (e.g. python3 script.py > data.json or a pipeline).
				shell.stdout(String(output[..<footer.lowerBound]))
				return ExitStatus(code)
			})
		}
	}
}
