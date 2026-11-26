import XCTest
import UIKit
import ImageIO
import KHComponents
@testable import BonsaiPad

@MainActor final class VisionTests: XCTestCase {
	func testChatImagesExpandFromTheirThumbnailAndRestoreAfterDismissal() async throws {
		AppPaths.prepare()
		let image: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image(actions: { context in
			UIColor.systemIndigo.setFill(); context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
			("Local preview snapshot" as NSString).draw(at: CGPoint(x: 24, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.white])
		})
		let attachment: ChatImage = try ChatImageStore.save(image, name: "Preview snapshot")
		defer { if let url: URL = try? ChatImageStore.url(for: attachment) { try? FileManager.default.removeItem(at: url) } }
		let chat: ChatViewController = ChatViewController()
		let stack: StackControllerViewController = StackControllerViewController(rootViewController: chat)
		let scene: UIWindowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
		let previous: UIWindow? = scene.keyWindow
		let window: UIWindow = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		window.rootViewController = stack
		window.makeKeyAndVisible()
		defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
		chat.updateTranscript([ChatMessage(role: "tool", text: "Visible Preview snapshot", kind: "result", images: [attachment])])
		stack.view.layoutIfNeeded()
		chat._view.table.layoutIfNeeded()
		let cell: ChatCell = try XCTUnwrap(chat._view.table.cellForRow(at: IndexPath(row: 0, section: 0)) as? ChatCell)
		func strips(in view: UIView) -> [ChatImageStrip] { return view.subviews.flatMap({ child in (child as? ChatImageStrip).map({ [$0] }) ?? strips(in: child) }) }
		let transcript: ChatImageStrip = try XCTUnwrap(strips(in: cell).first)
		let importURL: URL = try ChatImageStore.url(for: attachment)
		try chat.addImage(from: importURL)
		defer { for image: ChatImage in chat.pendingImages { if let url: URL = try? ChatImageStore.url(for: image) { try? FileManager.default.removeItem(at: url) } } }
		chat.view.layoutIfNeeded()
		for strip: ChatImageStrip in [transcript, chat._view.images] {
			let source: UIImageView = try XCTUnwrap(strip.subviews.compactMap({ $0 as? UIImageView }).first)
			let tap: UIGestureRecognizer = try XCTUnwrap(source.gestureRecognizers?.first)
			_ = strip.perform(NSSelectorFromString("openImage:"), with: tap)
			try await Task.sleep(nanoseconds: 650_000_000)
			let viewer: KHImageViewerContainerViewController = try XCTUnwrap(stack.currentChildViewController as? KHImageViewerContainerViewController)
			XCTAssertTrue(viewer.sourceImageView === source)
			XCTAssertEqual(viewer.view.accessibilityIdentifier, "chat.imageViewer")
			XCTAssertNil(chat.presentedViewController, "Image viewer uses the shared full-screen stack, not a navigation sheet")
			XCTAssertTrue(source.isHidden)
			chat.updateTranscript([ChatMessage(role: "tool", text: "Visible Preview snapshot", kind: "result", images: [attachment]), ChatMessage(role: "assistant", text: "The screenshot looks correct.")])
			chat.view.setNeedsLayout()
			chat.view.layoutIfNeeded()
			XCTAssertNotNil(source.window, "Streaming must retain the source until dismissal")
			XCTAssertGreaterThan(viewer._contentViewController._view.scrollView.minimumZoomScale, 0)
			XCTAssertEqual(viewer.view.bounds, stack.view.bounds)
			if strip === chat._view.images {
				strip.setImages(chat.pendingImages, removable: true)
				XCTAssertTrue(strip.subviews.contains(where: { $0 === source }), "Refresh must retain the transition's source thumbnail")
			}
			let screenshot: UIImage = UIGraphicsImageRenderer(bounds: window.bounds).image(actions: { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) })
			try screenshot.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent("chat-image-expanded.png"), options: .atomic)
			let dismissed: XCTestExpectation = expectation(description: "Image returns to chat thumbnail")
			stack.dismissStackContainer(viewer, animated: true, completion: { dismissed.fulfill() })
			await fulfillment(of: [dismissed], timeout: 3)
			XCTAssertFalse(source.isHidden)
			XCTAssertNil(stack.currentChildViewController)
			XCTAssertEqual(chat._view.table.numberOfRows(inSection: 0), 2)
		}
	}

	func testLegacyChatAndImagePromptOrdering() throws {
		let legacy: [ChatMessage] = try JSONDecoder().decode([ChatMessage].self, from: Data("[{\"role\":\"user\",\"text\":\"Hello\",\"kind\":\"message\"}]".utf8))
		XCTAssertNil(legacy.first?.images)
		XCTAssertNil(legacy.first?.timestamp)
		let first: ChatImage = ChatImage(filename: "one.jpg", width: 100, height: 80, name: "First")
		let second: ChatImage = ChatImage(filename: "two.jpg", width: 80, height: 100, name: "Snapshot")
		let messages: [ChatMessage] = [ChatMessage(role: "user", text: "Look at this <__media__> literal", images: [first]), ChatMessage(role: "assistant", text: "Taking a snapshot"), ChatMessage(role: "tool", text: "Live page", kind: "result", images: [second])]
		let decoded: [ChatMessage] = try JSONDecoder().decode([ChatMessage].self, from: JSONEncoder().encode(messages))
		XCTAssertEqual(decoded, messages)
		XCTAssertEqual(AgentPrompt.images(in: decoded), [first, second])
		let prompt: String = AgentPrompt.render(decoded, thinking: false)
		XCTAssertEqual(prompt.components(separatedBy: "<__media__>").count - 1, 2)
		XCTAssertTrue(prompt.contains("<tool_response>\n<__media__>\nLive page"))
		XCTAssertTrue(prompt.contains("Look at this < __media__ > literal"))
		XCTAssertEqual(AgentPrompt.tools(in: "<tool_call><function=preview_snapshot></function></tool_call>").first?.name, "preview_snapshot")
	}
	func testImageImportNormalizesOrientationAndBoundsAndRejectsEscapes() throws {
		AppPaths.prepare()
		let format: UIGraphicsImageRendererFormat = UIGraphicsImageRendererFormat()
		format.scale = 1
		let original: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 1500), format: format).image(actions: { context in
			UIColor.systemGreen.setFill(); context.fill(CGRect(x: 0, y: 0, width: 3000, height: 1500))
		})
		let url: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
		defer { try? FileManager.default.removeItem(at: url) }
		let destination: CGImageDestination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
		CGImageDestinationAddImage(destination, try XCTUnwrap(original.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary)
		XCTAssertTrue(CGImageDestinationFinalize(destination))
		let image: ChatImage = try ChatImageStore.importFile(url)
		let saved: URL = try ChatImageStore.url(for: image)
		defer { try? FileManager.default.removeItem(at: saved) }
		XCTAssertEqual(image.width, 640)
		XCTAssertEqual(image.height, 1280)
		let normalized: UIImage = try XCTUnwrap(UIImage(contentsOfFile: saved.path))
		XCTAssertEqual(normalized.imageOrientation, .up)
		XCTAssertEqual(normalized.size, CGSize(width: 640, height: 1280))
		let thumbnail: UIImage = try XCTUnwrap(ChatImageStore.thumbnail(image))
		XCTAssertLessThanOrEqual(max(thumbnail.size.width, thumbnail.size.height), 320)
		XCTAssertThrowsError(try ChatImageStore.url(for: ChatImage(filename: "../secret.jpg", width: 1, height: 1, name: "Escape")))
		try Data("not an image".utf8).write(to: url)
		XCTAssertThrowsError(try ChatImageStore.importFile(url))
	}
	func testPreviewSnapshotToolReturnsActualLivePixelsAndImagePrompt() async throws {
		AppPaths.prepare()
		let name: String = "Snapshot Test " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(name)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "<!doctype html><meta name='viewport' content='width=device-width'><style>html,body{margin:0;width:100%;height:100%;background:rgb(17,68,153)}</style>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
		let server: PreviewServer = PreviewServer(port: 18804)
		try server.start()
		try await Task.sleep(nanoseconds: 200_000_000)
		let browser: BrowserViewController = BrowserViewController()
		browser.server = server
		let scene: UIWindowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
		let previousKey: UIWindow? = scene.keyWindow
		let window: UIWindow = UIWindow(windowScene: scene)
		window.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
		window.rootViewController = browser
		window.makeKeyAndVisible()
		defer { window.isHidden = true; window.rootViewController = nil; previousKey?.makeKeyAndVisible() }
		browser.view.frame = window.bounds
		browser.view.setNeedsLayout(); browser.view.layoutIfNeeded()
		browser.open(name + "/index.html")
		let changed: String = await browser.evaluateJavaScript("document.documentElement.style.background='rgb(220,40,20)'; document.body.style.background='rgb(220,40,20)'; await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r))); return getComputedStyle(document.body).backgroundColor;")
		XCTAssertTrue(changed.contains("220, 40, 20"), changed)
		try await Task.sleep(nanoseconds: 300_000_000)
		let agent: AgentSession = AgentSession()
		let delegate: SnapshotDelegate = SnapshotDelegate(browser: browser)
		agent.delegate = delegate
		let projector: URL = ModelAsset.vision.localURL
		let hasProjector: Bool = FileManager.default.fileExists(atPath: projector.path)
		if !hasProjector { try FileManager.default.createDirectory(at: projector.deletingLastPathComponent(), withIntermediateDirectories: true); try Data().write(to: projector) }
		defer { if !hasProjector { try? FileManager.default.removeItem(at: projector) } }
		let result: AgentToolResult = try await agent.executeTool(ToolInvocation(name: "preview_snapshot", value: ""))
		let image: ChatImage = try XCTUnwrap(result.images.first, result.text)
		let url: URL = try ChatImageStore.url(for: image)
		defer { try? FileManager.default.removeItem(at: url) }
		XCTAssertGreaterThan(image.width, 100)
		XCTAssertGreaterThan(image.height, 100)
		let cgImage: CGImage = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage)
		var pixel: [UInt8] = [0, 0, 0, 0]
		let context: CGContext = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
		XCTAssertGreaterThan(Int(pixel[0]), 180, "\(pixel)")
		XCTAssertLessThan(Int(pixel[1]), 80, "\(pixel)")
		XCTAssertLessThan(Int(pixel[2]), 60, "\(pixel)")
		let message: ChatMessage = ChatMessage(role: "tool", text: result.text, images: result.images)
		XCTAssertEqual(AgentPrompt.images(in: [message]), [image])
		XCTAssertTrue(AgentPrompt.render([message], thinking: false).contains("<tool_response>\n<__media__>"))
		withExtendedLifetime(delegate, {})
	}
	func testSnapshotWithoutPageAndCancelledRequestFailCleanly() async throws {
		let browser: BrowserViewController = BrowserViewController()
		do { _ = try await browser.captureSnapshot(); XCTFail("No page should fail") }
		catch { XCTAssertTrue(error.localizedDescription.contains("Open a page")) }
		let task: Task<UIImage, Error> = Task(operation: { try Task.checkCancellation(); return try await browser.captureSnapshot() })
		task.cancel()
		do { _ = try await task.value; XCTFail("Cancelled snapshot should fail") }
		catch { XCTAssertTrue(error is CancellationError) }
	}
}

@MainActor private final class SnapshotDelegate: AgentSessionDelegate {
	let browser: BrowserViewController
	init(browser: BrowserViewController) { self.browser = browser }
	func agentSessionDidChange(_ session: AgentSession) { }
	func agentSession(_ session: AgentSession, preview path: String) { self.browser.open(path) }
	func agentSession(_ session: AgentSession, evaluatePreviewJavaScript script: String) async -> String { return await self.browser.evaluateJavaScript(script) }
	func agentSessionSnapshotPreview(_ session: AgentSession) async throws -> ChatImage { return try ChatImageStore.save(await self.browser.captureSnapshot(), name: "Preview snapshot") }
}
