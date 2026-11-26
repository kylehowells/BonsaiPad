import XCTest
import UIKit
@testable import BonsaiPad

@MainActor final class ChatScrollingTests: XCTestCase {
	func testMessageTimesPersistThroughStreamingAndFitBesideRoleLabels() async throws {
		let before: Date = Date()
		var message: ChatMessage = ChatMessage(role: "assistant", text: "")
		let created: Date = try XCTUnwrap(message.timestamp)
		XCTAssertGreaterThanOrEqual(created, before)
		XCTAssertLessThanOrEqual(created, Date())
		message.text = "Generated code and tool call"
		message.kind = "tool"
		let restored: ChatMessage = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
		XCTAssertEqual(restored.timestamp, created)
		let legacy: ChatMessage = try JSONDecoder().decode(ChatMessage.self, from: Data("{\"role\":\"assistant\",\"text\":\"Earlier message\",\"kind\":\"message\"}".utf8))
		XCTAssertNil(legacy.timestamp)
		let fixture: Fixture = try self.mount(ChatViewController())
		defer { fixture.close() }
		fixture.window.overrideUserInterfaceStyle = .dark
		let history: [ChatMessage] = [ChatMessage(role: "user", text: "Create a simple page.", timestamp: created.addingTimeInterval(-120)), message, ChatMessage(role: "tool", text: "File saved successfully.", kind: "result", timestamp: created.addingTimeInterval(60)), legacy]
		fixture.chat.updateTranscript(history)
		await self.settle(fixture.chat)
		let cell: ChatCell = ChatCell(style: .default, reuseIdentifier: nil)
		for width: CGFloat in [220, 320, 420] {
			for item: ChatMessage in history {
				cell.configure(item)
				cell.frame = CGRect(x: 0, y: 0, width: width, height: ChatCell.height(item, width: width))
				cell.setNeedsLayout()
				cell.layoutIfNeeded()
				let bubble: UIView = try XCTUnwrap(cell.contentView.subviews.first)
				let labels: [UILabel] = bubble.subviews.compactMap({ $0 as? UILabel })
				let timestamp: UILabel = try XCTUnwrap(labels.first(where: { $0.accessibilityIdentifier == "chat.messageTimestamp" }))
				let role: UILabel = try XCTUnwrap(labels.first)
				XCTAssertEqual(timestamp.frame.maxX, bubble.bounds.width - 14, accuracy: 0.5)
				XCTAssertLessThanOrEqual(role.frame.maxX + 8, timestamp.frame.minX)
				XCTAssertEqual(timestamp.text == "—", item.timestamp == nil)
			}
		}
		let image: UIImage = UIGraphicsImageRenderer(bounds: fixture.chat.view.bounds).image(actions: { _ in fixture.chat.view.drawHierarchy(in: fixture.chat.view.bounds, afterScreenUpdates: true) })
		try image.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent("chat-timestamps.png"), options: .atomic)
	}
	func testRestoredChatPinsAfterFirstNonzeroLayout() async throws {
		let chat: ChatViewController = ChatViewController()
		chat.updateTranscript(self.history())
		XCTAssertEqual(chat._view.table.bounds.size, .zero)
		let fixture: Fixture = try self.mount(chat)
		defer { fixture.close() }
		await self.settle(chat)
		self.assertAtBottom(chat)
		XCTAssertTrue(chat._view.latest.isHidden)
	}
	func testStreamingOversizedRowThenToolStyleAndImageResultsStayPinned() async throws {
		let fixture: Fixture = try self.mount(ChatViewController())
		defer { fixture.close() }
		let chat: ChatViewController = fixture.chat
		var messages: [ChatMessage] = self.history()
		messages.append(ChatMessage(role: "assistant", text: ""))
		for step: Int in 0..<30 {
			messages[messages.count - 1].text += String(repeating: "Streaming chunk \(step): const button = document.createElement('button');\n", count: 8)
			chat.updateTranscript(messages)
			await self.settle(chat)
			self.assertAtBottom(chat)
		}
		XCTAssertGreaterThan(chat._view.table.rectForRow(at: IndexPath(row: messages.count - 1, section: 0)).height, chat._view.table.bounds.height)
		messages[messages.count - 1].kind = "tool"
		chat.updateTranscript(messages)
		await self.settle(chat)
		self.assertAtBottom(chat)
		messages.append(ChatMessage(role: "tool", text: "Preview snapshot captured.", kind: "result", images: [ChatImage(filename: "scroll-test-placeholder.jpg", width: 1280, height: 1110, name: "Snapshot")]))
		messages.append(ChatMessage(role: "assistant", text: "The final board is correct."))
		chat.updateTranscript(messages)
		await self.settle(chat)
		self.assertAtBottom(chat)
	}
	func testViewportReflowInsetsAndAttachmentTrayDoNotLoseBottom() async throws {
		let fixture: Fixture = try self.mount(ChatViewController())
		defer { fixture.close() }
		let chat: ChatViewController = fixture.chat
		chat.updateTranscript(self.history())
		for size: CGSize in [CGSize(width: 420, height: 720), CGSize(width: 420, height: 340), CGSize(width: 760, height: 500), CGSize(width: 320, height: 700), CGSize(width: 420, height: 720)] {
			chat.view.frame = CGRect(origin: .zero, size: size)
			await self.settle(chat)
			self.assertAtBottom(chat)
		}
		chat._view.table.contentInset = UIEdgeInsets(top: 17, left: 0, bottom: 29, right: 0)
		for count: Int in [1, 0, 4, 0] {
			chat._view.imageCount = count
			await self.settle(chat)
			self.assertAtBottom(chat)
		}
		chat.view.frame.size.height = 0
		chat.updateTranscript(self.history() + [ChatMessage(role: "tool", text: "Output appended while hidden.", kind: "result")])
		chat.view.frame.size.height = 720
		await self.settle(chat)
		self.assertAtBottom(chat)
	}
	func testReadingOlderOutputKeepsAnchorAndLatestButtonResumesStreaming() async throws {
		let fixture: Fixture = try self.mount(ChatViewController())
		defer { fixture.close() }
		let chat: ChatViewController = fixture.chat
		var messages: [ChatMessage] = self.history()
		chat.updateTranscript(messages)
		await self.settle(chat)
		let table: ChatTranscriptTableView = chat._view.table
		let row: IndexPath = IndexPath(row: 6, section: 0)
		chat.scrollViewWillBeginDragging(table)
		table.setContentOffset(CGPoint(x: 0, y: table.rectForRow(at: row).minY + 15), animated: false)
		chat.scrollViewDidEndDragging(table, willDecelerate: false)
		let anchorY: CGFloat = table.rectForRow(at: row).minY - table.contentOffset.y
		XCTAssertFalse(table.followsLatest)
		XCTAssertFalse(chat._view.latest.isHidden)
		for _ in 0..<8 {
			messages[messages.count - 1].text += "More streamed output\n"
			chat.updateTranscript(messages)
			await self.settle(chat)
			XCTAssertEqual(table.rectForRow(at: row).minY - table.contentOffset.y, anchorY, accuracy: 1)
			XCTAssertFalse(table.followsLatest)
		}
		messages[1].text = "An earlier row became shorter."
		chat.updateTranscript(messages)
		await self.settle(chat)
		XCTAssertEqual(table.rectForRow(at: row).minY - table.contentOffset.y, anchorY, accuracy: 1)
		let fraction: CGFloat = (table.contentOffset.y - table.rectForRow(at: row).minY) / table.rectForRow(at: row).height
		chat.view.frame.size.width = 520
		await self.settle(chat)
		XCTAssertFalse(table.followsLatest)
		XCTAssertEqual((table.contentOffset.y - table.rectForRow(at: row).minY) / table.rectForRow(at: row).height, fraction, accuracy: 0.01)
		chat._view.latest.sendActions(for: .touchUpInside)
		await self.settle(chat)
		self.assertAtBottom(chat)
		XCTAssertTrue(chat._view.latest.isHidden)
		messages.append(ChatMessage(role: "tool", text: "More output after resuming.", kind: "result"))
		chat.updateTranscript(messages)
		await self.settle(chat)
		self.assertAtBottom(chat)
	}
	func testReturningToBottomOrSendingNewRequestAndResetResumeFollowing() async throws {
		let fixture: Fixture = try self.mount(ChatViewController())
		defer { fixture.close() }
		let chat: ChatViewController = fixture.chat
		var messages: [ChatMessage] = self.history()
		chat.updateTranscript(messages)
		await self.settle(chat)
		let table: ChatTranscriptTableView = chat._view.table
		chat.scrollViewWillBeginDragging(table)
		table.setContentOffset(.zero, animated: false)
		chat.scrollViewDidEndDragging(table, willDecelerate: false)
		XCTAssertFalse(table.followsLatest)
		table.setContentOffset(CGPoint(x: 0, y: table.contentSize.height - table.bounds.height), animated: false)
		chat.scrollViewDidEndDragging(table, willDecelerate: false)
		await self.settle(chat)
		self.assertAtBottom(chat)
		chat.scrollViewWillBeginDragging(table)
		table.setContentOffset(.zero, animated: false)
		chat.scrollViewDidEndDragging(table, willDecelerate: false)
		messages.append(ChatMessage(role: "user", text: "Now test the page."))
		chat.updateTranscript(messages)
		await self.settle(chat)
		self.assertAtBottom(chat)
		chat.scrollViewWillBeginDragging(table)
		table.setContentOffset(.zero, animated: false)
		chat.scrollViewDidEndDragging(table, willDecelerate: false)
		chat.updateTranscript([])
		await self.settle(chat)
		XCTAssertTrue(table.followsLatest)
		XCTAssertTrue(chat._view.latest.isHidden)
	}
	private func history() -> [ChatMessage] {
		return (0..<24).map({ index in ChatMessage(role: index == 0 ? "user" : "assistant", text: String(repeating: "Message \(index): long coding output that wraps across the chat pane.\n", count: 12)) })
	}
	private func assertAtBottom(_ chat: ChatViewController, file: StaticString = #filePath, line: UInt = #line) {
		let table: UITableView = chat._view.table
		let row: Int = table.numberOfRows(inSection: 0) - 1
		XCTAssertGreaterThanOrEqual(row, 0, file: file, line: line)
		guard row >= 0 else { return }
		let bottom: CGFloat = table.rectForRow(at: IndexPath(row: row, section: 0)).maxY
		let visibleBottom: CGFloat = table.contentOffset.y + table.bounds.height - table.adjustedContentInset.bottom
		XCTAssertEqual(visibleBottom, bottom, accuracy: 1, file: file, line: line)
		XCTAssertTrue(table.indexPathsForVisibleRows?.contains(IndexPath(row: row, section: 0)) == true, file: file, line: line)
		XCTAssertTrue(chat._view.table.followsLatest, file: file, line: line)
	}
	private func settle(_ chat: ChatViewController) async {
		for _ in 0..<3 {
			chat.view.setNeedsLayout()
			chat.view.layoutIfNeeded()
			chat._view.table.layoutIfNeeded()
			await withCheckedContinuation({ continuation in DispatchQueue.main.async(execute: { continuation.resume() }) })
		}
	}
	private struct Fixture {
		let chat: ChatViewController
		let window: UIWindow
		let previous: UIWindow?
		func close() { self.window.isHidden = true; self.window.rootViewController = nil; self.previous?.makeKeyAndVisible() }
	}
	private func mount(_ chat: ChatViewController) throws -> Fixture {
		let scene: UIWindowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
		let previous: UIWindow? = scene.keyWindow
		let host: UIViewController = UIViewController()
		let window: UIWindow = UIWindow(windowScene: scene)
		window.rootViewController = host
		window.makeKeyAndVisible()
		host.addChild(chat)
		host.view.addSubview(chat.view)
		chat.didMove(toParent: host)
		chat.view.frame = CGRect(x: 0, y: 0, width: 420, height: 720)
		return Fixture(chat: chat, window: window, previous: previous)
	}
}
