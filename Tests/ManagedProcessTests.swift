import XCTest
import WebKit
@testable import BonsaiPad

@MainActor final class ManagedProcessTests: XCTestCase {
	func testParserPreservesAllProcessParametersAndRejectsInvalidRequests() async throws {
		let command: String = "printf 'hello & goodbye\\n';\nprintf 'second line'"
		let tool: ToolInvocation = try self.invocation(["action": "start", "command": command, "directory": "/workspace/Path With Spaces"])
		XCTAssertEqual(tool.parameters["action"], "start")
		XCTAssertEqual(tool.parameters["directory"], "/workspace/Path With Spaces")
		XCTAssertEqual(tool.value, command)
		XCTAssertTrue(tool.arguments.contains("directory"))
		for parameters: [String: String] in [["action": "bad"], ["action": "stop", "id": "../../bad"], ["action": "start", "command": ""], ["action": "start", "command": "true", "directory": "../../outside"], ["action": "logs", "id": UUID().uuidString, "lines": "10000"]] {
			let result: [String: Any] = try self.object(await BackgroundProcesses.shared.run(parameters))
			XCTAssertEqual(result["ok"] as? Bool, false, "\(result)")
		}
		XCTAssertTrue(AgentPrompt.system.contains("\"name\":\"process\""))
		XCTAssertTrue(AgentPrompt.system.contains("HTTP readiness"))
	}
	func testServerSurvivesToolReturnChatStopAndForegroundCancellationThenStopsDescendants() async throws {
		AppPaths.prepare()
		let folder: String = "Managed Server " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "<title>Managed server</title><h1>Managed HTTP works</h1>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
		try """
import subprocess,pathlib
from http.server import HTTPServer, SimpleHTTPRequestHandler
child=subprocess.Popen(['sleep','60'])
pathlib.Path('child.pid').write_text(str(child.pid))
print('SERVER_READY',flush=True)
HTTPServer(('127.0.0.1',18820),SimpleHTTPRequestHandler).serve_forever()
""".write(to: root.appendingPathComponent("serve.py"), atomically: true, encoding: .utf8)
		let agent: AgentSession = AgentSession()
		let start: Date = Date()
		let launched: [String: Any] = try self.object(try await agent.execute(self.invocation(["action": "start", "command": "python3 serve.py", "directory": "/workspace/" + folder])))
		XCTAssertEqual(launched["ok"] as? Bool, true, "\(launched)")
		XCTAssertLessThan(Date().timeIntervalSince(start), 20)
		let id: String = try XCTUnwrap(launched["id"] as? String)
		do {
			let url: URL = URL(string: "http://127.0.0.1:18820/")!
			try await self.waitForHTTP(url)
			let state: [String: Any] = try self.object(try await agent.execute(self.invocation(["action": "status", "id": id])))
			XCTAssertEqual(state["state"] as? String, "running", "\(state)")
			let browser: BrowserViewController = BrowserViewController()
			let delegate: ProcessPreviewDelegate = ProcessPreviewDelegate(browser: browser)
			agent.delegate = delegate
			let preview: String = try await agent.execute(ToolInvocation(name: "preview", value: url.absoluteString))
			XCTAssertTrue(preview.contains("Opened"), preview)
			let page: [String: Any] = try self.object(await browser.evaluateJavaScript("return document.body.innerText;"))
			XCTAssertTrue((page["result"] as? String)?.contains("Managed HTTP works") == true, "\(page)")
			withExtendedLifetime(delegate, {})
			agent.stop()
			let foreground: Task<String, Never> = Task(operation: { await LinuxShell.shared.run("sleep 30", timeout: 60) })
			try await Task.sleep(nanoseconds: 200_000_000)
			foreground.cancel()
			let cancelled: String = await foreground.value
			XCTAssertTrue(cancelled.contains("cancelled"), cancelled)
			try await self.waitForHTTP(url)
			let logs: [String: Any] = try self.object(try await agent.execute(self.invocation(["action": "logs", "id": id, "lines": "20"])))
			XCTAssertTrue((logs["logs"] as? String)?.contains("SERVER_READY") == true, "\(logs)")
			XCTAssertTrue((logs["logs"] as? String)?.contains("GET /") == true, "\(logs)")
			let listing: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "list"]))
			XCTAssertTrue((listing["processes"] as? [[String: Any]])?.contains(where: { $0["id"] as? String == id }) == true)
			let otherSession: BackgroundProcesses = BackgroundProcesses()
			let old: [String: Any] = try self.object(await otherSession.run(["action": "status", "id": id]))
			XCTAssertEqual(old["state"] as? String, "interrupted", "\(old)")
			_ = await BackgroundProcesses.shared.run(["action": "stop", "id": id])
			let stopped: [String: Any] = try await self.waitForExit(id)
			XCTAssertEqual(stopped["state"] as? String, "stopped", "\(stopped)")
			let child: String = try String(contentsOf: root.appendingPathComponent("child.pid"), encoding: .utf8)
			let check: String = "import pathlib; p=pathlib.Path('/proc/\(child)/stat'); print('CHILD_STOPPED' if not p.exists() or p.read_text().rsplit(') ',1)[1].split()[0]=='Z' else 'CHILD_RUNNING')"
			let descendants: String = await LinuxShell.shared.run("python3 -c " + LinuxShell.quote(check))
			XCTAssertTrue(descendants.contains("CHILD_STOPPED"), descendants)
			let secondStop: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "stop", "id": id]))
			XCTAssertEqual(secondStop["active"] as? Bool, false)
		} catch {
			_ = await BackgroundProcesses.shared.run(["action": "stop", "id": id])
			throw error
		}
	}
	func testExitCodesRotatingLogsAndForcedStop() async throws {
		AppPaths.prepare()
		let exit: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "start", "command": "printf OUT; printf ERR >&2; exit 7"]))
		let exitID: String = try XCTUnwrap(exit["id"] as? String)
		let exited: [String: Any] = try await self.waitForExit(exitID)
		XCTAssertEqual(exited["state"] as? String, "exited")
		XCTAssertEqual(exited["exit_code"] as? Int, 7)
		let output: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "logs", "id": exitID]))
		XCTAssertTrue((output["logs"] as? String)?.contains("OUTERR") == true, "\(output)")
		// Pipe writes may be short: emit every byte before checking log rotation.
		let noisy: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "start", "command": "python3 -c " + LinuxShell.quote("import os; data=b'x'*1200000+b'\\nDONE\\n'\nwhile data:\n n=os.write(1,data); data=data[n:]")]))
		let noisyID: String = try XCTUnwrap(noisy["id"] as? String)
		_ = try await self.waitForExit(noisyID)
		let logs: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "logs", "id": noisyID, "lines": "2"]))
		XCTAssertTrue((logs["logs"] as? String)?.hasSuffix("DONE\n") == true, "\(logs)")
		XCTAssertGreaterThan(logs["retained_bytes"] as? Int ?? 0, 512 * 1024)
		XCTAssertLessThanOrEqual(logs["retained_bytes"] as? Int ?? Int.max, 1024 * 1024)
		XCTAssertLessThanOrEqual((logs["logs"] as? String)?.utf8.count ?? Int.max, 12000)
		XCTAssertEqual(logs["truncated"] as? Bool, true)
		let control: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "start", "command": "python3 -c " + LinuxShell.quote("import os; os.write(1,bytes(12000))")]))
		let controlID: String = try XCTUnwrap(control["id"] as? String)
		_ = try await self.waitForExit(controlID)
		let escaped: String = await BackgroundProcesses.shared.run(["action": "logs", "id": controlID])
		XCTAssertLessThan(escaped.utf8.count, 32000)
		XCTAssertEqual(try self.object(escaped)["ok"] as? Bool, true)
		let resistant: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "start", "command": "trap '' TERM; echo READY; while :; do sleep 1; done"]))
		let resistantID: String = try XCTUnwrap(resistant["id"] as? String)
		try await Task.sleep(nanoseconds: 500_000_000)
		_ = await BackgroundProcesses.shared.run(["action": "stop", "id": resistantID])
		let stopped: [String: Any] = try await self.waitForExit(resistantID)
		XCTAssertEqual(stopped["state"] as? String, "stopped", "\(stopped)")
		XCTAssertEqual(stopped["forced"] as? Bool, true, "\(stopped)")
		XCTAssertEqual(stopped["exit_code"] as? Int, -9)
	}
	private func invocation(_ parameters: [String: String]) throws -> ToolInvocation {
		let body: String = parameters.keys.sorted().map({ "<parameter=\($0)>\(parameters[$0]!)</parameter>" }).joined(separator: "\n")
		return try XCTUnwrap(AgentPrompt.tool(in: "<tool_call><function=process>\(body)</function></tool_call>"))
	}
	private func object(_ value: String) throws -> [String: Any] { return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]) }
	private func waitForExit(_ id: String) async throws -> [String: Any] {
		for _ in 0..<50 {
			let state: [String: Any] = try self.object(await BackgroundProcesses.shared.run(["action": "status", "id": id]))
			if state["active"] as? Bool == false { return state }
			try await Task.sleep(nanoseconds: 100_000_000)
		}
		throw NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Managed process did not finish"])
	}
	private func waitForHTTP(_ url: URL) async throws {
		for _ in 0..<50 {
			do {
				let (_, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 0.5))
				if (response as? HTTPURLResponse)?.statusCode == 200 { return }
			} catch { }
			try await Task.sleep(nanoseconds: 100_000_000)
		}
		throw NSError(domain: "Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Managed HTTP server did not start"])
	}
}

@MainActor private final class ProcessPreviewDelegate: AgentSessionDelegate {
	let browser: BrowserViewController
	init(browser: BrowserViewController) { self.browser = browser }
	func agentSessionDidChange(_ session: AgentSession) { }
	func agentSession(_ session: AgentSession, preview path: String) { self.browser.open(path) }
	func agentSession(_ session: AgentSession, evaluatePreviewJavaScript script: String) async -> String { return await self.browser.evaluateJavaScript(script) }
}
