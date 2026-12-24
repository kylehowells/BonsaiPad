import XCTest
@testable import BonsaiPad

@MainActor final class PreviewJavaScriptTests: XCTestCase {
	func testLoopbackServerURLsAndRootedFetchWorkAlongsideWorkspacePaths() async throws {
		let fixture: Fixture = try await self.fixture(port: 18806)
		defer { try? FileManager.default.removeItem(at: fixture.root) }
		let url: URL = fixture.server.baseURL.appendingPathComponent(fixture.relative)
		fixture.browser.open(url.absoluteString)
		let report: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return {url:location.href,answer:(await(await fetch('./data.json')).json()).answer};"))
		XCTAssertEqual(report["ok"] as? Bool, true)
		let result: [String: Any] = try XCTUnwrap(report["result"] as? [String: Any])
		XCTAssertEqual(result["url"] as? String, url.absoluteString)
		XCTAssertEqual(result["answer"] as? Int, 42)
		fixture.browser.open("https://example.com/")
		let rejected: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return location.href;"))
		XCTAssertEqual(rejected["result"] as? String, url.absoluteString)
		fixture.browser.open(fixture.relative)
		let restored: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return document.title;"))
		XCTAssertEqual(restored["result"] as? String, "JS tool fixture")
	}
	func testToolParserPreservesJavaScriptAndCallOrder() throws {
		let script: String = "const labels = [...document.querySelectorAll('button')].map(b => b.textContent);\nreturn {labels, less: 1 < 2, quotes: '\"hello\"'};"
		let calls: [ToolInvocation] = AgentPrompt.tools(in: "<tool_call><function=preview><parameter=path>index.html</parameter></function></tool_call>\n<tool_call><function=preview_js><parameter=script>\n\(script)\n</parameter></function></tool_call>")
		XCTAssertEqual(calls.map({ $0.name }), ["preview", "preview_js"])
		XCTAssertEqual(calls.last?.value, script)
		XCTAssertTrue(AgentPrompt.system.contains("\"name\":\"preview_js\""))
	}
	func testAgentToolUsesLivePageStateDOMAndAsyncFetchWithoutUnsafeEval() async throws {
		let fixture: Fixture = try await self.fixture(port: 18801)
		defer { try? FileManager.default.removeItem(at: fixture.root) }
		let delegate: BrowserDelegate = BrowserDelegate(browser: fixture.browser)
		defer { withExtendedLifetime(delegate, {}) }
		let agent: AgentSession = AgentSession()
		agent.delegate = delegate
		let script: String = "document.querySelector('button').click(); const data = await (await fetch('./data.json')).json(); console.log('preview-js-live', count); return {count, text:document.querySelector('button').textContent, answer:data.answer, title:document.title};"
		let invocation: ToolInvocation = try XCTUnwrap(AgentPrompt.tool(in: "<tool_call><function=preview_js><parameter=script>\n\(script)\n</parameter></function></tool_call>"))
		let result: [String: Any] = try self.object(try await agent.execute(invocation))
		XCTAssertEqual(result["ok"] as? Bool, true, "\(result)")
		let value: [String: Any] = try XCTUnwrap(result["result"] as? [String: Any])
		XCTAssertEqual(value["count"] as? Int, 1)
		XCTAssertEqual(value["text"] as? String, "Count 1")
		XCTAssertEqual(value["answer"] as? Int, 42)
		XCTAssertEqual(value["title"] as? String, "JS tool fixture")
		let second: [String: Any] = try self.object(try await agent.execute(ToolInvocation(name: "preview_js", value: "return count;")))
		XCTAssertEqual(second["result"] as? Int, 1)
		let globals: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("window.page='app page'; window.result='app result'; window.text='app text'; return {page, result, text};"))
		XCTAssertEqual((globals["result"] as? [String: String])?["page"], "app page")
		XCTAssertEqual((globals["result"] as? [String: String])?["result"], "app result")
		XCTAssertEqual((globals["result"] as? [String: String])?["text"], "app text")
		let logs: String = try await agent.execute(ToolInvocation(name: "browser_logs", value: ""))
		XCTAssertTrue(logs.contains("preview-js-live 1"), logs)
	}
	func testStandaloneIIFEReturnsAsyncReportWithoutUnsafeEvalOrDoubleExecution() async throws {
		let fixture: Fixture = try await self.fixture(port: 18805)
		defer { try? FileManager.default.removeItem(at: fixture.root) }
		let expression: String = "(async()=>{document.querySelector('button').click(); const data=await(await fetch('./data.json')).json(); return {count,answer:data.answer};})()"
		let report: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript(expression))
		XCTAssertEqual(report["ok"] as? Bool, true, "\(report)")
		let value: [String: Any] = try XCTUnwrap(report["result"] as? [String: Any])
		XCTAssertEqual(value["count"] as? Int, 1)
		XCTAssertEqual(value["answer"] as? Int, 42)
		let sync: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("(function(){return count;})();"))
		XCTAssertEqual(sync["result"] as? Int, 1)
		let body: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("(()=>{window.sequence=1;})(); (()=>{window.sequence++;})();"))
		XCTAssertEqual(body["resultType"] as? String, "undefined")
		let sequence: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return window.sequence;"))
		XCTAssertEqual(sequence["result"] as? Int, 2)
		let rejected: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("(async()=>{throw new Error('IIFE rejection');})()"))
		XCTAssertEqual(rejected["ok"] as? Bool, false)
		XCTAssertEqual((rejected["error"] as? [String: Any])?["message"] as? String, "IIFE rejection")
	}
	func testErrorsEmptyPageSerializationAndBoundedOutput() async throws {
		let empty: [String: Any] = try self.object(await BrowserViewController().evaluateJavaScript("return 42;"))
		XCTAssertEqual(empty["ok"] as? Bool, false)
		let fixture: Fixture = try await self.fixture(port: 18802)
		defer { try? FileManager.default.removeItem(at: fixture.root) }
		for script: String in ["throw new Error('expected boom')", "return await Promise.reject(new Error('expected rejection'))", "return (", "const x={}; x.self=x; return x;"] {
			let result: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript(script))
			XCTAssertEqual(result["ok"] as? Bool, false, "\(result)")
			XCTAssertNotNil(result["error"] as? [String: Any])
		}
		let rejected: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("throw new Error('expected message');"))
		XCTAssertEqual((rejected["error"] as? [String: Any])?["message"] as? String, "expected message")
		let nothing: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("console.info('undefined result');"))
		XCTAssertEqual(nothing["resultType"] as? String, "undefined")
		XCTAssertTrue(nothing["result"] is NSNull)
		let big: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return 12345678901234567890n;"))
		XCTAssertEqual(big["result"] as? String, "12345678901234567890n")
		let output: String = await fixture.browser.evaluateJavaScript("return 'x'.repeat(100000);")
		XCTAssertLessThan(output.count, 17000)
		XCTAssertEqual(try self.object(output)["truncated"] as? Bool, true)
	}
	func testTimeoutCancellationNavigationAndRecovery() async throws {
		let fixture: Fixture = try await self.fixture(port: 18803)
		defer { try? FileManager.default.removeItem(at: fixture.root) }
		_ = await fixture.browser.evaluateJavaScript("return 0;")
		let timedOut: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return await new Promise(() => {});", timeout: 0.15))
		XCTAssertEqual((timedOut["error"] as? [String: Any])?["name"] as? String, "Timeout")
		let recovery: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return 42;"))
		XCTAssertEqual(recovery["result"] as? Int, 42)
		let cancelled: Task<String, Never> = Task(operation: { await fixture.browser.evaluateJavaScript("return await new Promise(() => {});") })
		try await Task.sleep(nanoseconds: 80_000_000)
		cancelled.cancel()
		let cancellation: [String: Any] = try self.object(await cancelled.value)
		XCTAssertEqual((cancellation["error"] as? [String: Any])?["name"] as? String, "Cancelled")
		let navigating: Task<String, Never> = Task(operation: { await fixture.browser.evaluateJavaScript("return await new Promise(() => {});") })
		try await Task.sleep(nanoseconds: 80_000_000)
		fixture.browser.open(fixture.relative)
		let navigation: [String: Any] = try self.object(await navigating.value)
		XCTAssertEqual((navigation["error"] as? [String: Any])?["name"] as? String, "NavigationChanged")
		let loaded: [String: Any] = try self.object(await fixture.browser.evaluateJavaScript("return document.title;"))
		XCTAssertEqual(loaded["result"] as? String, "JS tool fixture")
	}
	private func object(_ text: String) throws -> [String: Any] {
		return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
	}
	private struct Fixture {
		let root: URL
		let relative: String
		let browser: BrowserViewController
		let server: PreviewServer
	}
	private func fixture(port: UInt16) async throws -> Fixture {
		AppPaths.prepare()
		let name: String = "JS Tool Test " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(name)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		try "{\"answer\":42}".write(to: root.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
		try "let count=0; document.querySelector('button').onclick=()=>{count++; document.querySelector('button').textContent='Count '+count;};".write(to: root.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
		try "<!doctype html><html><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'self'; script-src 'self'\"><title>JS tool fixture</title></head><body><button>Count 0</button><script src='./app.js'></script></body></html>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
		let server: PreviewServer = PreviewServer(port: port)
		try server.start()
		try await Task.sleep(nanoseconds: 200_000_000)
		let browser: BrowserViewController = BrowserViewController()
		browser.server = server
		browser.open(name + "/index.html")
		return Fixture(root: root, relative: name + "/index.html", browser: browser, server: server)
	}
}

@MainActor private final class BrowserDelegate: AgentSessionDelegate {
	let browser: BrowserViewController
	init(browser: BrowserViewController) { self.browser = browser }
	func agentSessionDidChange(_ session: AgentSession) { }
	func agentSession(_ session: AgentSession, preview path: String) { self.browser.open(path) }
	func agentSession(_ session: AgentSession, evaluatePreviewJavaScript script: String) async -> String { return await self.browser.evaluateJavaScript(script) }
}
