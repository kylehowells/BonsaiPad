import Foundation

@MainActor enum PreviewJavaScriptDiagnostics {
	static func run(agent: AgentSession, browser: BrowserViewController) async {
		var report: [String: Any] = [:]
		do {
			let folder: URL = AppPaths.workspace.appendingPathComponent("Preview JS Check")
			try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
			try "{\"answer\":42}".write(to: folder.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
			try "window.count=0; document.querySelector('#increment').onclick=()=>{window.count++;document.querySelector('#count').textContent=window.count;console.log('Counter clicked',window.count);};".write(to: folder.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
			try "<!doctype html><html><head><meta name='viewport' content='width=device-width'><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'self'; script-src 'self'; style-src 'unsafe-inline'\"><title>Live Preview JS</title><style>body{background:#15283b;color:#e7efff;font:22px system-ui;padding:50px}article{background:#203a51;border:2px solid #557994;border-radius:16px;padding:30px;box-shadow:0 8px 20px #08111a}button{font:inherit;background:#e3b85f;color:#172536;border:2px solid #ffe1a7;border-radius:10px;padding:12px 24px;box-shadow:0 4px 0 #8d692b}</style></head><body><article><h1>Live Preview JavaScript</h1><p>Count: <strong id='count'>0</strong></p><button id='increment'>Increment</button><p>Agent scripts run in this live page.</p></article><script src='./app.js'></script></body></html>".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
			_ = try await agent.execute(ToolInvocation(name: "preview", value: "Preview JS Check/index.html"))
			let script: String = "document.querySelector('#increment').click(); document.querySelector('#increment').click(); const data=await (await fetch('./data.json')).json(); console.warn('preview_js verified',window.count); return {count:window.count, text:document.querySelector('#count').textContent, answer:data.answer, background:getComputedStyle(document.body).backgroundColor};"
			let call: ToolInvocation = AgentPrompt.tool(in: "<tool_call><function=preview_js><parameter=script>\n\(script)\n</parameter></function></tool_call>")!
			let result: String = try await agent.execute(call)
			report["livePage"] = try JSONSerialization.jsonObject(with: Data(result.utf8))
			let thrown: String = try await agent.execute(ToolInvocation(name: "preview_js", value: "throw new Error('Expected diagnostic exception');"))
			report["exception"] = try JSONSerialization.jsonObject(with: Data(thrown.utf8))
			let asyncFailure: String = try await agent.execute(ToolInvocation(name: "preview_js", value: "return await Promise.reject(new Error('Expected rejected promise'));"))
			report["rejection"] = try JSONSerialization.jsonObject(with: Data(asyncFailure.utf8))
			let timeout: String = await browser.evaluateJavaScript("return await new Promise(() => {});", timeout: 0.2)
			report["timeout"] = try JSONSerialization.jsonObject(with: Data(timeout.utf8))
			let recovered: String = try await agent.execute(ToolInvocation(name: "preview_js", value: "return {count:window.count, title:document.title};"))
			report["recovery"] = try JSONSerialization.jsonObject(with: Data(recovered.utf8))
			let live: [String: Any] = report["livePage"] as? [String: Any] ?? [:]
			let values: [String: Any] = live["result"] as? [String: Any] ?? [:]
			let error: [String: Any] = (report["exception"] as? [String: Any])?["error"] as? [String: Any] ?? [:]
			let timeoutError: [String: Any] = (report["timeout"] as? [String: Any])?["error"] as? [String: Any] ?? [:]
			report["passed"] = live["ok"] as? Bool == true && values["count"] as? Int == 2 && values["answer"] as? Int == 42 && error["message"] as? String == "Expected diagnostic exception" && timeoutError["name"] as? String == "Timeout" && (report["recovery"] as? [String: Any])?["ok"] as? Bool == true
		} catch { report["passed"] = false; report["error"] = error.localizedDescription }
		try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: AppPaths.diagnostics.appendingPathComponent("preview-js-test.json"), options: .atomic)
	}
}
