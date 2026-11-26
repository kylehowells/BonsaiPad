import UIKit

/// UI-only replay of recorded conversation data; does not run inference/tools
/// or alter either saved conversation. Enabled only by --chat-scroll-test.
@MainActor enum ChatScrollDiagnostics {
	static func run(chat: ChatViewController) async {
		var checks: [[String: Any]] = []
		var failures: [String] = []
		let originalFrame: CGRect = chat.view.frame
		do {
			for _ in 0..<100 {
				if chat.view.window != nil && chat.view.bounds.height > 0 { break }
				try await Task.sleep(nanoseconds: 20_000_000)
			}
			guard chat.view.window != nil else { throw ChatImageStore.error("Chat window did not appear.") }
			let recorded: URL = AppPaths.diagnostics.appendingPathComponent("demo-conversation.json")
			let history: [ChatMessage] = (try? JSONDecoder().decode([ChatMessage].self, from: Data(contentsOf: recorded))) ?? [ChatMessage(role: "user", text: "Create an offline game."), ChatMessage(role: "assistant", text: String(repeating: "const button = document.createElement('button');\n", count: 150), kind: "tool"), ChatMessage(role: "tool", text: "All 10 browser checks passed.", kind: "result"), ChatMessage(role: "assistant", text: "The completed board is correct.")]
			var messages: [ChatMessage] = []
			chat.updateTranscript(messages)
			for (index, message): (Int, ChatMessage) in history.enumerated() {
				if message.role == "assistant" && message.text.count > 600 {
					var partial: ChatMessage = message
					partial.kind = "message"
					partial.text = ""
					messages.append(partial)
					for count: Int in stride(from: 160, to: message.text.count, by: 160) {
						messages[messages.count - 1].text = String(message.text.prefix(count))
						chat.updateTranscript(messages)
						await self.settle(chat)
						self.checkBottom(chat, stage: "stream-\(index)-\(count)", checks: &checks, failures: &failures)
					}
					messages[messages.count - 1] = message
				}
				else { messages.append(message) }
				chat.updateTranscript(messages)
				await self.settle(chat)
				self.checkBottom(chat, stage: "message-\(index)", checks: &checks, failures: &failures)
			}
			self.capture(chat, name: "chat-scroll-pinned.png")
			let table: ChatTranscriptTableView = chat._view.table
			chat.scrollViewWillBeginDragging(table)
			table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
			chat.scrollViewDidEndDragging(table, willDecelerate: false)
			let pausedY: CGFloat = table.contentOffset.y
			messages.append(ChatMessage(role: "assistant", text: String(repeating: "New output arrives while reading older messages.\n", count: 30)))
			chat.updateTranscript(messages)
			await self.settle(chat)
			let paused: Bool = !table.followsLatest && !chat._view.latest.isHidden && abs(pausedY - table.contentOffset.y) < 1
			checks.append(["stage": "manual-reading", "passed": paused])
			if !paused { failures.append("manual-reading") }
			self.capture(chat, name: "chat-scroll-reading.png")
			chat._view.latest.sendActions(for: .touchUpInside)
			await self.settle(chat)
			self.checkBottom(chat, stage: "latest-button", checks: &checks, failures: &failures)
			let frame: CGRect = chat.view.frame
			for size: CGSize in [CGSize(width: frame.width, height: max(260, frame.height * 0.5)), CGSize(width: max(300, frame.width * 0.8), height: frame.height)] {
				chat.view.frame.size = size
				await self.settle(chat)
				self.checkBottom(chat, stage: "viewport-reflow", checks: &checks, failures: &failures)
			}
			chat.view.frame = frame
			chat._view.imageCount = 1
			await self.settle(chat)
			self.checkBottom(chat, stage: "attachment-tray", checks: &checks, failures: &failures)
			chat._view.imageCount = 0
			chat._view.table.contentInset.bottom = 25
			await self.settle(chat)
			self.checkBottom(chat, stage: "bottom-inset", checks: &checks, failures: &failures)
			chat._view.table.contentInset.bottom = 0
			chat.view.frame = frame
			await self.settle(chat)
			chat._view.hint.text = "Chat replay finished · \(checks.count) scroll checks · \(failures.isEmpty ? "passed" : "FAILED") · no inference"
			self.capture(chat, name: "chat-scroll-final.png")
		} catch { failures.append(error.localizedDescription) }
		if chat.view.frame.size == .zero { chat.view.frame = originalFrame }
		let report: [String: Any] = ["passed": failures.isEmpty, "failures": failures, "checks": checks, "mode": "UI replay; no inference or tool execution"]
		try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: AppPaths.diagnostics.appendingPathComponent("chat-scroll-test.json"), options: .atomic)
	}
	private static func settle(_ chat: ChatViewController) async {
		chat.view.setNeedsLayout()
		chat.view.layoutIfNeeded()
		chat._view.table.layoutIfNeeded()
		await withCheckedContinuation({ continuation in DispatchQueue.main.async(execute: { continuation.resume() }) })
	}
	private static func checkBottom(_ chat: ChatViewController, stage: String, checks: inout [[String: Any]], failures: inout [String]) {
		let table: ChatTranscriptTableView = chat._view.table
		let count: Int = table.numberOfRows(inSection: 0)
		let last: CGFloat = count > 0 ? table.rectForRow(at: IndexPath(row: count - 1, section: 0)).maxY : 0
		let overflowing: Bool = table.contentSize.height + table.adjustedContentInset.top + table.adjustedContentInset.bottom > table.bounds.height
		let gap: CGFloat = overflowing ? last - (table.contentOffset.y + table.bounds.height - table.adjustedContentInset.bottom) : table.contentOffset.y + table.adjustedContentInset.top
		let passed: Bool = table.followsLatest && abs(gap) < 1
		checks.append(["stage": stage, "passed": passed, "gap": gap, "width": table.bounds.width, "height": table.bounds.height])
		if !passed { failures.append(stage) }
	}
	private static func capture(_ chat: ChatViewController, name: String) {
		guard let window: UIWindow = chat.view.window else { return }
		let image: UIImage = UIGraphicsImageRenderer(bounds: window.bounds).image(actions: { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) })
		try? image.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent(name), options: .atomic)
	}
}
