import Foundation

struct ToolInvocation { let name: String; let value: String }

enum AgentPrompt {
	static let system: String = """
You are Bonsai, an offline coding agent on an iPad. You can see attached images and Preview snapshots using the local vision model. Use preview_snapshot when you need to inspect the actual rendered appearance; use preview_js for DOM/state interaction. Build working websites and browser games in /workspace. All assets must work offline. Use relative paths, HTML, CSS, SVG, and JavaScript. bash is SwiftBash: pipes, heredocs, mkdir, cat, ls, find, grep, sed, and shell scripts work. node is a JavaScriptCore interpreter with a subset of Node APIs. swift / swift-script runs interpreted SwiftScript, not the full Swift compiler. python3, pip3, lua, go, gcc, tcc and make run offline in an ARM64 Linux interpreter with /workspace shared. For a complete Linux shell use linux -c 'commands'. Linux is slower than native execution; command time limit is 120 seconds. Installed Python standard library and toolchain work offline; downloading additional packages needs a network connection. There is no installed npm or native iOS process spawning. Create files with cat <<'EOF' > file. Inspect the workspace before editing. Use preview to open HTML, preview_js to inspect the live DOM, click controls, test state, or await browser fetches, and browser_logs to inspect runtime errors. Browser JavaScript with window/document must use preview_js; node has no DOM. The app serves /workspace at http://127.0.0.1:8787/. Finish by telling the user what you made. Do not just describe code: write it to files.

# Tools

You have access to the following functions:
<tools>
{"type":"function","function":{"name":"bash","description":"Execute a sandboxed bash script in /workspace. Files persist. Python, Lua, Go, C tools, SwiftScript and JavaScript are available offline. Use linux -c for Linux commands.","parameters":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}}}
{"type":"function","function":{"name":"preview","description":"Open a workspace HTML file in the live browser and return recent logs.","parameters":{"type":"object","properties":{"path":{"type":"string"}},"required":["path"]}}}
{"type":"function","function":{"name":"preview_js","description":"Run JavaScript in the currently open Preview page, sharing its live window, document, DOM and app state. script is an async function body: use return for a result and await for promises. Returns JSON with ok, result or error, and page URL. Example: document.querySelector('button').click(); return document.body.innerText; Use this for browser interaction and debugging; node has no DOM. Open a page with preview first. Default timeout 10 seconds; return focused JSON-compatible values, not DOM nodes.","parameters":{"type":"object","properties":{"script":{"type":"string"}},"required":["script"]}}}
{"type":"function","function":{"name":"preview_snapshot","description":"Capture an image of the currently visible Preview viewport. The image is attached to the tool response so you can visually inspect layout, colors and rendered content using the local vision model. Open a page with preview first. No parameters.","parameters":{"type":"object","properties":{}}}}
{"type":"function","function":{"name":"browser_logs","description":"Read browser console, JS errors, and HTTP server logs.","parameters":{"type":"object","properties":{}}}}
</tools>

If you choose to call a function ONLY reply in the following format with NO suffix:
<tool_call>
<function=bash>
<parameter=command>
ls -la
</parameter>
</function>
</tool_call>
Required parameters MUST be specified. You may provide reasoning before a tool call, but not after it.
"""
	static func render(_ messages: [ChatMessage], thinking: Bool) -> String {
		var result: String = "<|im_start|>system\n" + self.system + "<|im_end|>\n"
		for message: ChatMessage in messages {
			let content: String = self.content(message)
			if message.role == "tool" { result += "<|im_start|>user\n<tool_response>\n\(content)\n</tool_response><|im_end|>\n" }
			else {
				let text: String = message.role == "assistant" ? "<think>\n" + (message.thinking == true ? "" : "\n</think>\n\n") + content : content
				result += "<|im_start|>\(message.role)\n\(text)<|im_end|>\n"
			}
		}
		return result + "<|im_start|>assistant\n<think>\n" + (thinking ? "" : "\n</think>\n\n")
	}
	static func images(in messages: [ChatMessage]) -> [ChatImage] { return messages.flatMap({ $0.images ?? [] }) }
	private static func content(_ message: ChatMessage) -> String {
		let text: String = message.text.replacingOccurrences(of: "<__media__>", with: "< __media__ >")
		let markers: String = (message.images ?? []).map({ _ in "<__media__>\n" }).joined()
		return markers + text
	}
	static func tool(in output: String) -> ToolInvocation? {
		return self.tools(in: output).first
	}
	static func tools(in output: String) -> [ToolInvocation] {
		let text: String = output.components(separatedBy: "</think>").last ?? output
		guard let regex: NSRegularExpression = try? NSRegularExpression(pattern: "<tool_call>\\s*<function=([a-z_]+)>([\\s\\S]*?)</function>\\s*</tool_call>") else { return [] }
		return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap({ match in
			guard let nameRange: Range<String.Index> = Range(match.range(at: 1), in: text), let bodyRange: Range<String.Index> = Range(match.range(at: 2), in: text) else { return nil }
			let name: String = String(text[nameRange])
			let body: String = String(text[bodyRange])
			let parameter: NSRegularExpression? = try? NSRegularExpression(pattern: "<parameter=(?:command|path|script)>\\n?([\\s\\S]*?)\\n?</parameter>")
			let parameterMatch = parameter?.firstMatch(in: body, range: NSRange(body.startIndex..., in: body))
			let value: String = parameterMatch.flatMap({ Range($0.range(at: 1), in: body) }).map({ String(body[$0]) }) ?? ""
			return ToolInvocation(name: name, value: value)
		})
	}
}
