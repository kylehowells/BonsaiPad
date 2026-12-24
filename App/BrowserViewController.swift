import UIKit
import WebKit

final class BrowserViewController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
	var server: PreviewServer?
	private let webView: WKWebView = {
		let configuration: WKWebViewConfiguration = WKWebViewConfiguration()
		configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
		return WKWebView(frame: .zero, configuration: configuration)
	}()
	private let address: UITextField = UITextField()
	private let reloadButton: UIButton = WorkshopStyle.button("Reload")
	private let goButton: UIButton = WorkshopStyle.button("Open")
	private var javaScriptRequests: [UUID: PreviewJavaScriptRequest] = [:]
	private var snapshotRequests: [UUID: PreviewSnapshotRequest] = [:]
	override func viewDidLoad() {
		super.viewDidLoad()
		self.view.backgroundColor = WorkshopStyle.panel
		self.webView.navigationDelegate = self
		self.webView.isInspectable = true
		self.webView.configuration.userContentController.add(self, name: "bonsaiConsole")
		self.webView.configuration.userContentController.addUserScript(WKUserScript(source: Self.consoleScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
		self.address.text = "index.html"
		self.address.textColor = .white
		self.address.backgroundColor = WorkshopStyle.background
		self.address.borderStyle = .roundedRect
		self.address.autocorrectionType = .no
		self.address.autocapitalizationType = .none
		self.address.accessibilityLabel = "Preview file path or localhost URL"
		self.reloadButton.addTarget(self, action: #selector(self.reloadPage), for: .touchUpInside)
		self.goButton.addTarget(self, action: #selector(self.go), for: .touchUpInside)
		for view: UIView in [self.webView, self.address, self.reloadButton, self.goButton] { self.view.addSubview(view) }
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		self.address.frame = CGRect(x: 10, y: 8, width: max(50, self.view.bounds.width - 180), height: 34)
		self.goButton.frame = CGRect(x: self.view.bounds.width - 164, y: 8, width: 66, height: 34)
		self.reloadButton.frame = CGRect(x: self.view.bounds.width - 90, y: 8, width: 80, height: 34)
		self.webView.frame = CGRect(x: 0, y: 50, width: self.view.bounds.width, height: max(0, self.view.bounds.height - 50))
	}
	func open(_ path: String) {
		self.loadViewIfNeeded()
		self.address.text = path
		if let url: URL = URL(string: path), url.scheme != nil {
			guard url.scheme == "http", ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "") else { EventLog.shared.append("Preview requires a workspace path or localhost HTTP URL."); return }
			self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
			return
		}
		guard let base: URL = self.server?.baseURL, (try? AppPaths.resolve(path)) != nil else { return }
		let url: URL = base.appendingPathComponent(path.hasPrefix("/workspace/") ? String(path.dropFirst(11)) : path)
		self.webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
	}
	@objc private func go() { self.open(self.address.text ?? "index.html") }
	@objc private func reloadPage() { if self.webView.url == nil { self.go() } else { self.webView.reloadFromOrigin() } }
	/// Runs in the current page's main world, preserving its real DOM and state.
	func evaluateJavaScript(_ script: String, timeout: TimeInterval = 10) async -> String {
		self.loadViewIfNeeded()
		guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return PreviewJavaScript.error("Provide a nonempty script. Use return to return a value.") }
		guard script.utf8.count <= 64000 else { return PreviewJavaScript.error("Script exceeds the 64 KB limit.") }
		let deadline: Date = Date(timeIntervalSinceNow: timeout)
		while self.webView.isLoading && Date() < deadline {
			do { try await Task.sleep(nanoseconds: 50_000_000) }
			catch { return PreviewJavaScript.error("JavaScript evaluation cancelled.", name: "Cancelled") }
		}
		guard !Task.isCancelled else { return PreviewJavaScript.error("JavaScript evaluation cancelled.", name: "Cancelled") }
		guard !self.webView.isLoading else { return PreviewJavaScript.error("Preview is still loading. Try again after navigation completes.", name: "Timeout", url: self.webView.url) }
		guard let url: URL = self.webView.url, url.scheme != "about" else { return PreviewJavaScript.error("No Preview page is open. Use preview to open a workspace HTML file first.") }
		let identifier: UUID = UUID()
		EventLog.shared.append("Browser preview_js: evaluating script in \(url.absoluteString)")
		return await withTaskCancellationHandler(operation: {
			return await withCheckedContinuation({ continuation in
				let request: PreviewJavaScriptRequest = PreviewJavaScriptRequest(completion: { result in continuation.resume(returning: result) })
				self.javaScriptRequests[identifier] = request
				let work: DispatchWorkItem = DispatchWorkItem(block: { [weak self] in
					self?.finishJavaScript(identifier, result: PreviewJavaScript.error("JavaScript timed out. Pending code may continue; reopen Preview to reset the page if needed.", name: "Timeout", url: url))
				})
				request.timeout = work
				DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, deadline.timeIntervalSinceNow), execute: work)
				self.webView.callAsyncJavaScript(PreviewJavaScript.body(script), arguments: [:], in: nil, in: .page, completionHandler: { [weak self] result in
					switch result {
					case .success(let value): self?.finishJavaScript(identifier, result: (value as? String) ?? PreviewJavaScript.error("No serializable result was returned.", url: url))
					case .failure(let error):
						let detail: String = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
						self?.finishJavaScript(identifier, result: PreviewJavaScript.error(detail, name: "JavaScriptError", url: url))
					}
				})
			})
		}, onCancel: { [weak self] in
			Task(operation: { @MainActor [weak self] in
				self?.finishJavaScript(identifier, result: PreviewJavaScript.error("JavaScript evaluation cancelled. Already-running code may continue.", name: "Cancelled", url: url))
			})
		})
	}
	private func finishJavaScript(_ identifier: UUID, result: String) {
		guard let request: PreviewJavaScriptRequest = self.javaScriptRequests.removeValue(forKey: identifier) else { return }
		EventLog.shared.append("Browser preview_js result: \(String(result.prefix(16000)))")
		request.finish(result)
	}
	private func cancelJavaScript(_ message: String) {
		for identifier: UUID in Array(self.javaScriptRequests.keys) { self.finishJavaScript(identifier, result: PreviewJavaScript.error(message, name: "NavigationChanged", url: self.webView.url)) }
		for identifier: UUID in Array(self.snapshotRequests.keys) { self.finishSnapshot(identifier, result: .failure(ChatImageStore.error(message))) }
	}
	func captureSnapshot(timeout: TimeInterval = 10) async throws -> UIImage {
		self.loadViewIfNeeded()
		let deadline: Date = Date(timeIntervalSinceNow: timeout)
		while self.webView.isLoading && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
		try Task.checkCancellation()
		guard self.webView.url != nil, !self.webView.isLoading else { throw ChatImageStore.error("Open a page in Preview and wait for it to finish loading.") }
		self.view.layoutIfNeeded()
		guard self.webView.bounds.width > 0, self.webView.bounds.height > 0 else { throw ChatImageStore.error("Preview has no visible viewport. Open the Preview tab first.") }
		let identifier: UUID = UUID()
		return try await withTaskCancellationHandler(operation: {
			return try await withCheckedThrowingContinuation({ continuation in
				let request: PreviewSnapshotRequest = PreviewSnapshotRequest(completion: { continuation.resume(with: $0) })
				self.snapshotRequests[identifier] = request
				let work: DispatchWorkItem = DispatchWorkItem(block: { [weak self] in self?.finishSnapshot(identifier, result: .failure(ChatImageStore.error("Preview snapshot timed out."))) })
				request.timeout = work
				DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, deadline.timeIntervalSinceNow), execute: work)
				let configuration: WKSnapshotConfiguration = WKSnapshotConfiguration()
				configuration.rect = self.webView.bounds
				configuration.snapshotWidth = NSNumber(value: min(1024, self.webView.bounds.width))
				configuration.afterScreenUpdates = true
				self.webView.takeSnapshot(with: configuration, completionHandler: { [weak self] image, error in
					if let image: UIImage { self?.finishSnapshot(identifier, result: .success(image)) }
					else { self?.finishSnapshot(identifier, result: .failure(error ?? ChatImageStore.error("WebKit could not capture this page."))) }
				})
			})
		}, onCancel: { [weak self] in
			Task(operation: { @MainActor [weak self] in self?.finishSnapshot(identifier, result: .failure(CancellationError())) })
		})
	}
	private func finishSnapshot(_ identifier: UUID, result: Result<UIImage, Error>) {
		guard let request: PreviewSnapshotRequest = self.snapshotRequests.removeValue(forKey: identifier) else { return }
		if case .success = result { EventLog.shared.append("Browser preview_snapshot: captured visible viewport") }
		else { EventLog.shared.append("Browser preview_snapshot: capture failed") }
		request.finish(result)
	}
	func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { self.cancelJavaScript("Preview navigated while JavaScript was running. Run the tool again in the new page.") }
	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { self.cancelJavaScript("The Preview web process exited. Reopen the page before running JavaScript again.") }
	func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) { EventLog.shared.append("Browser \(message.body)") }
	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		EventLog.shared.append("Browser loaded \(webView.url?.absoluteString ?? "")")
		webView.evaluateJavaScript("JSON.stringify({title:document.title,url:location.href,ready:document.readyState,buttons:document.querySelectorAll('button').length,resources:performance.getEntriesByType('resource').map(x=>x.name)})", completionHandler: { result, error in
			if let result: String = result as? String {
				try? result.write(to: AppPaths.diagnostics.appendingPathComponent("browser-status.json"), atomically: true, encoding: .utf8)
			}
			if let error: Error = error { EventLog.shared.append("Browser inspection: \(error.localizedDescription)") }
		})
		if ProcessInfo.processInfo.arguments.contains("--browser-test"), let script: String = try? String(contentsOf: AppPaths.diagnostics.appendingPathComponent("browser-test.js"), encoding: .utf8) {
			webView.callAsyncJavaScript("return await eval(script)", arguments: ["script": script], in: nil, in: .page, completionHandler: { result in
				let text: String
				switch result {
				case .success(let value): text = (value as? String) ?? "No result"
				case .failure(let error): text = error.localizedDescription
				}
				try? text.write(to: AppPaths.diagnostics.appendingPathComponent("browser-test-result.json"), atomically: true, encoding: .utf8)
			})
		}
	}
	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { EventLog.shared.append("Browser navigation failed: \(error.localizedDescription)") }
	static let consoleScript: String = """
(() => {
const report = (level, args) => { try { window.webkit.messageHandlers.bonsaiConsole.postMessage(JSON.stringify({level, text: Array.from(args).map(v => {try{return typeof v === 'string' ? v : JSON.stringify(v)}catch{return String(v)}}).join(' '), url: location.href})); } catch {} };
for (const level of ['log','info','warn','error','debug']) { const original = console[level]; console[level] = function(...args) { report(level,args); original.apply(console,args); }; }
addEventListener('error', e => report('error', [e.message || 'Resource failed', e.filename || e.target?.src || e.target?.href || '', e.lineno || '']), true);
addEventListener('unhandledrejection', e => report('unhandledrejection', [String(e.reason)]));
})();
"""
}

#if DEBUG
import SwiftUI
#Preview("Preview") { BrowserViewController() }
#endif
