import Foundation
import JavaScriptCore

enum PreviewJavaScript {
	static func error(_ message: String, name: String = "PreviewError", url: URL? = nil) -> String {
		let value: [String: Any] = ["ok": false, "url": url?.absoluteString ?? "", "error": ["name": name, "message": String(message.prefix(4000))]]
		return String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
	}
	/// Accept the standalone IIFE form often emitted by coding models as well as
	/// an async function body. Compile only (never execute) the candidate expression
	/// in an isolated JSContext, so multiple statements retain their body semantics.
	/// Execution still happens solely through WebKit, without page eval/Function.
	private static func returningBody(_ script: String) -> String {
		var expression: String = script.trimmingCharacters(in: .whitespacesAndNewlines)
		if expression.hasSuffix(";") { expression.removeLast(); expression = expression.trimmingCharacters(in: .whitespacesAndNewlines) }
		guard expression.hasSuffix(")"), expression.range(of: "^\\(\\s*(?:async\\s*\\(|async\\s+function\\b|function\\b|\\()", options: .regularExpression) != nil,
			let context: JSContext = JSContext() else { return script }
		let function: JSValue? = context.objectForKeyedSubscript("Function")?.call(withArguments: ["return (\n" + expression + "\n);"])
		guard context.exception == nil, function?.isObject == true else { return script }
		return "return await (\n" + expression + "\n);"
	}
	/// Inject the body directly: a page's CSP need not allow unsafe-eval.
	static func body(_ script: String) -> String {
		return """
const __bonsaiPreviewPage = {url: location.href, title: document.title};
try {
  const __bonsaiPreviewResult = await (async function() {
\(self.returningBody(script))
  }).call(window);
  const __bonsaiPreviewJSON = JSON.stringify({...__bonsaiPreviewPage, ok: true, resultType: typeof __bonsaiPreviewResult, result: __bonsaiPreviewResult === undefined ? null : __bonsaiPreviewResult},
    (key, value) => typeof value === 'bigint' ? value.toString() + 'n' : value);
  if (__bonsaiPreviewJSON.length > 16000) return JSON.stringify({...__bonsaiPreviewPage, ok: true, truncated: true, resultPreview: __bonsaiPreviewJSON.slice(0, 16000)});
  return __bonsaiPreviewJSON;
} catch (error) {
  return JSON.stringify({...__bonsaiPreviewPage, ok: false, error: {name: String(error?.name || 'Error'), message: String(error?.message || error).slice(0, 4000), stack: String(error?.stack || '').slice(0, 4000)}});
}
"""
	}
}

@MainActor final class PreviewJavaScriptRequest {
	var completion: ((String) -> Void)?
	var timeout: DispatchWorkItem?
	init(completion: @escaping (String) -> Void) { self.completion = completion }
	func finish(_ result: String) {
		self.timeout?.cancel()
		self.timeout = nil
		let completion: ((String) -> Void)? = self.completion
		self.completion = nil
		completion?(result)
	}
}
