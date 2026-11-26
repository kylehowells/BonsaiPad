import XCTest
import WebKit
import QuickLook
import KHComponents
@testable import BonsaiPad

final class BonsaiPadTests: XCTestCase {
	func testInterpretedSwiftAndLinuxToolchainCreateSharedPreviewFiles() async throws {
		AppPaths.prepare()
		let results: [String: String] = await RuntimeDiagnostics.run(shell: WorkspaceShell())
		XCTAssertTrue(results["swift"]?.contains("20") == true, results["swift"] ?? "missing")
		XCTAssertTrue(results["python"]?.contains("PYTHON_OK 126") == true, results["python"] ?? "missing")
		XCTAssertTrue(results["lua"]?.contains("LUA_OK") == true, results["lua"] ?? "missing")
		XCTAssertEqual(results["c"]?.components(separatedBy: "C_OK 42").count, 3, results["c"] ?? "missing")
		XCTAssertTrue(results["go"]?.contains("GO_OK 42") == true, results["go"] ?? "missing")
		XCTAssertTrue(results["exit"]?.contains("ExitStatus(7)") == true, results["exit"] ?? "missing")
		let json: URL = AppPaths.workspace.appendingPathComponent("Runtime Examples/data.json")
		let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
		XCTAssertEqual(value["total"] as? Int, 126)
		let shell: WorkspaceShell = WorkspaceShell()
		_ = await shell.run("python3 -c 'import json; print(json.dumps({\"ok\":42}))' > 'Runtime Examples/redirect.json'")
		let redirected: Data = try Data(contentsOf: AppPaths.workspace.appendingPathComponent("Runtime Examples/redirect.json"))
		XCTAssertEqual((try JSONSerialization.jsonObject(with: redirected) as? [String: Int])?["ok"], 42)
		let timedOut: String = await LinuxShell.shared.run("sleep 5", timeout: 1)
		XCTAssertTrue(timedOut.contains("timed out"), timedOut)
		let recovery: String = await LinuxShell.shared.run("printf RECOVERED")
		XCTAssertTrue(recovery.contains("RECOVERED"), recovery)
		XCTAssertTrue(recovery.contains("[exit 0]"), recovery)
	}
	func testNativeToolCallPreservesHeredoc() throws {
		let command: String = "cat <<'EOF' > index.html\n<html><h1>Hello & welcome</h1></html>\nEOF"
		let output: String = "thinking\n</think>\n<tool_call>\n<function=bash>\n<parameter=command>\n\(command)\n</parameter>\n</function>\n</tool_call>"
		let invocation: ToolInvocation = try XCTUnwrap(AgentPrompt.tool(in: output))
		XCTAssertEqual(invocation.name, "bash")
		XCTAssertEqual(invocation.value, command)
		XCTAssertNil(AgentPrompt.tool(in: "<tool_call><function=bash><parameter=command>rm"))
	}
	func testReasoningToolExampleIsNotExecuted() {
		XCTAssertNil(AgentPrompt.tool(in: "<think><tool_call><function=bash><parameter=command>bad</parameter></function></tool_call></think>\nDone"))
	}
	func testMultipleCallsStayInOrder() {
		let text: String = "<tool_call><function=bash><parameter=command>echo hello</parameter></function></tool_call>\n<tool_call><function=preview><parameter=path>index.html</parameter></function></tool_call>"
		let calls: [ToolInvocation] = AgentPrompt.tools(in: text)
		XCTAssertEqual(calls.map({ $0.name }), ["bash", "preview"])
		XCTAssertEqual(calls.map({ $0.value }), ["echo hello", "index.html"])
	}
	func testNextPromptPreservesEvaluatedAssistantPrefix() {
		let initial: [ChatMessage] = [ChatMessage(role: "user", text: "Make a page")]
		let output: String = "<tool_call><function=bash><parameter=command>ls</parameter></function></tool_call>\n"
		for thinking: Bool in [false, true] {
			let generated: String = thinking ? "Reasoning\n</think>\n\n" + output : output
			let previous: String = AgentPrompt.render(initial, thinking: thinking) + generated
			let next: String = AgentPrompt.render(initial + [ChatMessage(role: "assistant", text: generated, thinking: thinking), ChatMessage(role: "tool", text: "index.html")], thinking: thinking)
			XCTAssertTrue(next.hasPrefix(previous))
		}
	}
	func testPathTraversalAndSymlinkEscapeAreRejected() throws {
		let root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		XCTAssertThrowsError(try AppPaths.resolve("../../outside", root: root))
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: root.deletingLastPathComponent())
		XCTAssertThrowsError(try AppPaths.resolve("escape/secret", root: root))
		XCTAssertEqual(try AppPaths.resolve("folder/../index.html", root: root).lastPathComponent, "index.html")
	}
	func testRelativePathsSurviveRootAliasesAndSpaces() throws {
		let parent: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		let root: URL = parent.appendingPathComponent("Real Workspace")
		let alias: URL = parent.appendingPathComponent("Workspace Alias")
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder With Spaces"), withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: parent) }
		try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
		let file: URL = root.appendingPathComponent("Folder With Spaces/hello world.html")
		try "<h1>Hello</h1>".write(to: file, atomically: true, encoding: .utf8)
		let relative: String = try AppPaths.relativePath(for: file, root: alias)
		XCTAssertEqual(relative, "Folder With Spaces/hello world.html")
		let resolved: URL = try AppPaths.resolve(relative, root: alias)
		XCTAssertEqual(try String(contentsOf: resolved, encoding: .utf8), "<h1>Hello</h1>")
		XCTAssertThrowsError(try AppPaths.relativePath(for: parent.appendingPathComponent("outside.html"), root: alias))
	}
	@MainActor func testFilesTabReadsAndPreviewsFileWithSpaces() async throws {
		AppPaths.prepare()
		let folder: String = "Files Test " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let relative: String = folder + "/hello world.html"
		let html: String = "<!doctype html><h1>Paths with spaces work</h1>"
		try html.write(to: root.appendingPathComponent("hello world.html"), atomically: true, encoding: .utf8)
		let controller: FilesViewController = FilesViewController()
		controller.loadViewIfNeeded()
		controller.refresh()
		let table: UITableView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITableView }).first)
		let editor: UITextView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITextView }).first)
		let initialText: String = editor.text
		let save: UIButton = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.Save" }))
		let button: UIButton = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.Preview" }))
		XCTAssertNil(self.fileRow(controller, table: table, path: relative))
		let folderRow: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: folder, directory: true))
		controller.tableView(table, didSelectRowAt: IndexPath(row: folderRow, section: 0))
		XCTAssertEqual(editor.text, initialText)
		XCTAssertFalse(save.isEnabled)
		XCTAssertFalse(button.isEnabled)
		let row: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: relative))
		XCTAssertEqual(controller.tableView(table, cellForRowAt: IndexPath(row: row, section: 0)).indentationLevel, 1)
		controller.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
		XCTAssertEqual(editor.text, html)
		var opened: String?
		controller.onOpen = { path in opened = path }
		button.sendActions(for: .touchUpInside)
		XCTAssertEqual(opened, relative)
		let server: PreviewServer = PreviewServer(port: 18789)
		try server.start()
		try await Task.sleep(nanoseconds: 200_000_000)
		let (data, response) = try await URLSession.shared.data(from: server.baseURL.appendingPathComponent(try XCTUnwrap(opened)))
		XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
		XCTAssertEqual(String(decoding: data, as: UTF8.self), html)
	}
	@MainActor func testFilesSwitchBetweenImagesPDFTextAndBinaryWithoutCorruptingFiles() async throws {
		AppPaths.prepare()
		let folder: String = "File Previews " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let image: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image(actions: { context in
			UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
			("Bonsai image preview" as NSString).draw(at: CGPoint(x: 32, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32), .foregroundColor: UIColor.white])
		})
		let png: Data = try XCTUnwrap(image.pngData())
		try png.write(to: root.appendingPathComponent("image with spaces.png"))
		let pdf: Data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800)).pdfData(actions: { context in
			context.beginPage()
			("Native PDF preview" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
		})
		try pdf.write(to: root.appendingPathComponent("document.pdf"))
		try "editable text".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		let binary: Data = Data([0, 255, 1, 128, 0, 25])
		try binary.write(to: root.appendingPathComponent("opaque.bonsaibinary"))
		let controller: FilesViewController = FilesViewController()
		let scene: UIWindowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
		let previous: UIWindow? = scene.keyWindow
		let stack: StackControllerViewController = StackControllerViewController(rootViewController: controller)
		let window: UIWindow = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		window.rootViewController = stack
		window.makeKeyAndVisible()
		defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
		stack.view.layoutIfNeeded()
		let table: UITableView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITableView }).first)
		let editor: UITextView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITextView }).first)
		let save: UIButton = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.Save" }))
		let open: UIButton = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.Preview" }))
		let select: (String, Bool) throws -> Void = { name, directory in
			let path: String = name.isEmpty ? folder : folder + "/" + name
			let row: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: path, directory: directory))
			controller.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
			controller.view.layoutIfNeeded()
		}
		try select("", true)
		try select("image with spaces.png", false)
		let background: TransparentBackgroundView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? TransparentBackgroundView }).first)
		let picture: UIImageView = try XCTUnwrap(background.subviews.compactMap({ $0 as? UIImageView }).first)
		for _ in 0..<50 { if picture.image != nil { break }; try await Task.sleep(nanoseconds: 100_000_000) }
		XCTAssertNotNil(picture.image)
		XCTAssertFalse(background.isHidden)
		XCTAssertTrue(editor.isHidden)
		XCTAssertFalse(save.isEnabled)
		XCTAssertEqual(open.currentTitle, "Expand")
		self.capturePreview(window, name: "files-image")
		open.sendActions(for: .touchUpInside)
		try await Task.sleep(nanoseconds: 650_000_000)
		let viewer: KHImageViewerContainerViewController = try XCTUnwrap(stack.currentChildViewController as? KHImageViewerContainerViewController)
		XCTAssertTrue(viewer.sourceImageView === picture)
		XCTAssertTrue(picture.isHidden)
		self.capturePreview(window, name: "files-image-expanded")
		let dismissed: XCTestExpectation = expectation(description: "Image zooms back to source")
		stack.dismissStackContainer(viewer, animated: true, completion: { dismissed.fulfill() })
		await fulfillment(of: [dismissed], timeout: 3)
		XCTAssertFalse(picture.isHidden)
		try select("document.pdf", false)
		XCTAssertNotNil(controller.children.first(where: { $0 is QLPreviewController }))
		XCTAssertEqual(controller.numberOfPreviewItems(in: QLPreviewController()), 1)
		XCTAssertTrue(editor.isHidden)
		XCTAssertFalse(save.isEnabled)
		try await Task.sleep(nanoseconds: 600_000_000)
		self.capturePreview(window, name: "files-pdf")
		try select("opaque.bonsaibinary", false)
		XCTAssertTrue(controller.children.isEmpty)
		XCTAssertTrue(background.isHidden)
		XCTAssertFalse(editor.isHidden)
		XCTAssertFalse(editor.isEditable)
		XCTAssertFalse(save.isEnabled)
		XCTAssertEqual(open.currentTitle, "Share")
		XCTAssertTrue(editor.text.contains("no built-in preview"))
		save.sendActions(for: .touchUpInside)
		XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("opaque.bonsaibinary")), binary)
		try select("image with spaces.png", false)
		try select("note.txt", false)
		try await Task.sleep(nanoseconds: 500_000_000)
		XCTAssertEqual(editor.text, "editable text")
		XCTAssertTrue(editor.isEditable)
		XCTAssertTrue(save.isEnabled)
		XCTAssertTrue(background.isHidden, "Late image decode must not replace the selected text file")
		XCTAssertEqual(open.currentTitle, "Preview")
		XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("image with spaces.png")), png)
	}
	@MainActor private func capturePreview(_ window: UIWindow, name: String) {
		let image: UIImage = UIGraphicsImageRenderer(bounds: window.bounds).image(actions: { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) })
		try? image.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent(name + ".png"), options: .atomic)
	}
	@MainActor private func fileRow(_ controller: FilesViewController, table: UITableView, path: String, directory: Bool = false) -> Int? {
		return (0..<controller.tableView(table, numberOfRowsInSection: 0)).first(where: { index in
			controller.tableView(table, cellForRowAt: IndexPath(row: index, section: 0)).accessibilityIdentifier == "workspace.\(directory ? "folder" : "file").\(path)"
		})
	}
	@MainActor func testNestedFoldersCollapseAndRefreshWithoutReplacingUnsavedEditor() throws {
		AppPaths.prepare()
		let folder: String = "Folder Tree " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Nested Folder/Empty Folder"), withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "original".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		try "<h1>nested</h1>".write(to: root.appendingPathComponent("Nested Folder/hello.html"), atomically: true, encoding: .utf8)
		let controller: FilesViewController = FilesViewController()
		controller.loadViewIfNeeded()
		let table: UITableView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITableView }).first)
		let editor: UITextView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITextView }).first)
		let tap: (String, Bool) throws -> Void = { path, directory in
			let row: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: path, directory: directory))
			controller.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
		}
		try tap(folder, true)
		try tap(folder + "/note.txt", false)
		editor.text = "unsaved changes"
		try tap(folder + "/Nested Folder", true)
		let nested: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: folder + "/Nested Folder/hello.html"))
		XCTAssertEqual(controller.tableView(table, cellForRowAt: IndexPath(row: nested, section: 0)).indentationLevel, 2)
		try tap(folder + "/Nested Folder/Empty Folder", true)
		XCTAssertEqual(editor.text, "unsaved changes")
		try tap(folder, true)
		XCTAssertNil(self.fileRow(controller, table: table, path: folder + "/note.txt"))
		XCTAssertNil(table.indexPathForSelectedRow)
		XCTAssertNil(self.fileRow(controller, table: table, path: folder + "/Nested Folder", directory: true))
		controller.refresh()
		XCTAssertNil(self.fileRow(controller, table: table, path: folder + "/note.txt"))
		XCTAssertEqual(editor.text, "unsaved changes")
		try "new".write(to: root.appendingPathComponent("Nested Folder/new.txt"), atomically: true, encoding: .utf8)
		try tap(folder, true)
		XCTAssertNotNil(self.fileRow(controller, table: table, path: folder + "/Nested Folder/new.txt"))
		var opened: String?
		controller.onOpen = { opened = $0 }
		let buttons: [UIButton] = controller.view.subviews.compactMap({ $0 as? UIButton })
		let preview: UIButton = try XCTUnwrap(buttons.first(where: { $0.accessibilityIdentifier == "button.Preview" }))
		let save: UIButton = try XCTUnwrap(buttons.first(where: { $0.accessibilityIdentifier == "button.Save" }))
		XCTAssertTrue(save.isEnabled)
		preview.sendActions(for: .touchUpInside)
		XCTAssertEqual(opened, folder + "/note.txt")
		save.sendActions(for: .touchUpInside)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("note.txt"), encoding: .utf8), "unsaved changes")
		XCTAssertTrue(try root.appendingPathComponent("Nested Folder").resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
	}
	@MainActor func testFolderTreeDoesNotFollowEscapingOrCyclicSymlinks() throws {
		AppPaths.prepare()
		let folder: String = "Folder Links " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("back"), withDestinationURL: root)
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("outside"), withDestinationURL: AppPaths.documents)
		let controller: FilesViewController = FilesViewController()
		controller.loadViewIfNeeded()
		let table: UITableView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITableView }).first)
		let row: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: folder, directory: true))
		controller.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
		XCTAssertNil(self.fileRow(controller, table: table, path: folder + "/outside", directory: true))
		let count: Int = controller.tableView(table, numberOfRowsInSection: 0)
		let back: Int = try XCTUnwrap(self.fileRow(controller, table: table, path: folder + "/back", directory: true))
		controller.tableView(table, didSelectRowAt: IndexPath(row: back, section: 0))
		XCTAssertEqual(controller.tableView(table, numberOfRowsInSection: 0), count)
	}
	func testShellWritesAndRunsJavaScriptInsideWorkspace() async throws {
		AppPaths.prepare()
		let shell: WorkspaceShell = WorkspaceShell()
		let folder: String = "test-" + UUID().uuidString
		defer { try? FileManager.default.removeItem(at: AppPaths.workspace.appendingPathComponent(folder)) }
		let result: String = await shell.run("mkdir -p \(folder); printf 'hello\\n' > \(folder)/test.txt; cat \(folder)/test.txt; node -e 'console.log(6 * 7)'")
		XCTAssertTrue(result.contains("hello\n"), result)
		XCTAssertTrue(result.contains("42"), result)
		let forbidden: String = await shell.run("cat /etc/passwd")
		XCTAssertFalse(forbidden.contains("root:"), forbidden)
		XCTAssertTrue(forbidden.contains("No such file") || forbidden.contains("not found"), forbidden)
	}
	func testHTTPServesStylesAndRejectsTraversal() async throws {
		AppPaths.prepare()
		let name: String = "test-" + UUID().uuidString + ".css"
		try "body { color: red; }".write(to: AppPaths.workspace.appendingPathComponent(name), atomically: true, encoding: .utf8)
		defer { try? FileManager.default.removeItem(at: AppPaths.workspace.appendingPathComponent(name)) }
		let server: PreviewServer = PreviewServer(port: 18787)
		try server.start()
		try await Task.sleep(nanoseconds: 200_000_000)
		let (data, response) = try await URLSession.shared.data(from: server.baseURL.appendingPathComponent(name))
		XCTAssertEqual(String(decoding: data, as: UTF8.self), "body { color: red; }")
		XCTAssertTrue(response.mimeType == "text/css")
		let (_, forbidden) = try await URLSession.shared.data(from: URL(string: server.baseURL.absoluteString + "%2e%2e/Diagnostics/status.json")!)
		XCTAssertEqual((forbidden as? HTTPURLResponse)?.statusCode, 404)
	}
	@MainActor func testPreviewLoadsRelativeAssetsAndCapturesJavaScriptErrors() async throws {
		AppPaths.prepare()
		let name: String = "browser-" + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(name)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "body { color: rgb(1, 2, 3); }".write(to: root.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)
		try "{\"answer\":42}".write(to: root.appendingPathComponent("data.json"), atomically: true, encoding: .utf8)
		try "fetch('./data.json').then(r=>r.json()).then(x=>console.log('\(name)-fetch',x.answer,getComputedStyle(document.body).color)); fetch('./missing.json'); console.warn('\(name)-warning'); Promise.reject(new Error('\(name)-rejection')); setTimeout(()=>{throw new Error('\(name)-error')},100);".write(to: root.appendingPathComponent("app.js"), atomically: true, encoding: .utf8)
		try "<!doctype html><html><head><link rel='stylesheet' href='./style.css'></head><body><h1>Offline test</h1><script src='./app.js'></script></body></html>".write(to: root.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
		let server: PreviewServer = PreviewServer(port: 18788)
		try server.start()
		try await Task.sleep(nanoseconds: 200_000_000)
		let browser: BrowserViewController = BrowserViewController()
		browser.server = server
		browser.open(name + "/index.html")
		for _ in 0..<50 {
			let logs: String = EventLog.shared.browserText()
			if logs.contains(name + "-error") && logs.contains(name + "-fetch") && logs.contains(name + "-rejection") && logs.contains("/\(name)/missing.json → 404") { break }
			try await Task.sleep(nanoseconds: 100_000_000)
		}
		let logs: String = EventLog.shared.text()
		XCTAssertTrue(logs.contains(name + "-error"), logs)
		XCTAssertTrue(logs.contains(name + "-fetch 42 rgb(1, 2, 3)"), logs)
		EventLog.shared.append("Runtime-only marker \(name)")
		let browserLogs: ConsoleViewController = ConsoleViewController(source: .browser)
		browserLogs.loadViewIfNeeded()
		browserLogs.beginAppearanceTransition(true, animated: false)
		browserLogs.endAppearanceTransition()
		defer { browserLogs.beginAppearanceTransition(false, animated: false); browserLogs.endAppearanceTransition() }
		let textView: UITextView = try XCTUnwrap(browserLogs.view as? UITextView)
		XCTAssertFalse(textView.isEditable)
		XCTAssertTrue(textView.text.contains(name + "-error"))
		XCTAssertTrue(textView.text.contains(name + "-warning"))
		XCTAssertTrue(textView.text.contains(name + "-rejection"))
		XCTAssertTrue(textView.text.contains(name + "-fetch 42 rgb(1, 2, 3)"))
		XCTAssertTrue(textView.text.contains("/\(name)/missing.json → 404"))
		XCTAssertFalse(textView.text.contains("Runtime-only marker"))
		XCTAssertFalse(textView.text.contains("INFERENCE RUNTIME"))
		EventLog.shared.append("Browser \(name)-live-update")
		for _ in 0..<30 {
			if textView.text.contains(name + "-live-update") { break }
			try await Task.sleep(nanoseconds: 100_000_000)
		}
		XCTAssertTrue(textView.text.contains(name + "-live-update"))
	}
}
