import XCTest
import UIKit
import KHComponents
import WebKit
@testable import BonsaiPad

@MainActor final class WorkspaceFileActionsTests: XCTestCase {
	func testSVGDefaultsToImageAndCodeEditsPreviewWithoutSavingAndSurviveRename() async throws {
		AppPaths.prepare()
		let folder: String = "SVG Modes " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let source: String = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'><rect width='100' height='100' fill='#ff0000'/></svg>"
		try source.write(to: root.appendingPathComponent("picture with spaces.SVG"), atomically: true, encoding: .utf8)
		try "plain text".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		let fixture: Fixture = try self.mount()
		defer { fixture.close() }
		try self.select(folder, directory: true, fixture: fixture)
		let path: String = folder + "/picture with spaces.SVG"
		try self.select(path, fixture: fixture)
		let mode: UISegmentedControl = try XCTUnwrap(fixture.controller.view.subviews.compactMap({ $0 as? UISegmentedControl }).first)
		let background: TransparentBackgroundView = try XCTUnwrap(fixture.controller.view.subviews.compactMap({ $0 as? TransparentBackgroundView }).first)
		let preview: SVGPreviewView = try XCTUnwrap(background.subviews.compactMap({ $0 as? SVGPreviewView }).first)
		let save: UIButton = try self.button("Save", fixture: fixture)
		XCTAssertFalse(mode.isHidden)
		XCTAssertEqual(mode.selectedSegmentIndex, 0)
		XCTAssertTrue(fixture.editor.isHidden)
		XCTAssertFalse(background.isHidden)
		XCTAssertFalse(preview.isHidden)
		XCTAssertFalse(save.isEnabled)
		_ = try await self.waitForSVG(preview, channel: 0)
		let modeScreenshot: UIImage = UIGraphicsImageRenderer(bounds: fixture.controller.view.bounds).image(actions: { _ in fixture.controller.view.drawHierarchy(in: fixture.controller.view.bounds, afterScreenUpdates: true) })
		try modeScreenshot.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent("svg-image-mode.png"), options: .atomic)
		mode.selectedSegmentIndex = 1
		mode.sendActions(for: .valueChanged)
		XCTAssertFalse(fixture.editor.isHidden)
		XCTAssertEqual(fixture.editor.text, source)
		XCTAssertTrue(fixture.editor.isEditable)
		XCTAssertTrue(save.isEnabled)
		let edited: String = source.replacingOccurrences(of: "#ff0000", with: "#0000ff")
		fixture.editor.text = edited
		mode.selectedSegmentIndex = 0
		mode.sendActions(for: .valueChanged)
		_ = try await self.waitForSVG(preview, channel: 2)
		XCTAssertFalse(save.isEnabled)
		save.sendActions(for: .touchUpInside)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("picture with spaces.SVG"), encoding: .utf8), source)
		try await self.rename(fixture.controller, path: path, name: "renamed.svg")
		mode.selectedSegmentIndex = 1
		mode.sendActions(for: .valueChanged)
		XCTAssertEqual(fixture.editor.text, edited)
		save.sendActions(for: .touchUpInside)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("renamed.svg"), encoding: .utf8), edited)
		try self.select(folder + "/note.txt", fixture: fixture)
		XCTAssertTrue(mode.isHidden)
		XCTAssertEqual(fixture.editor.text, "plain text")
		try self.select(folder + "/renamed.svg", fixture: fixture)
		XCTAssertEqual(mode.selectedSegmentIndex, 0, "Every SVG opens as an image by default")
		XCTAssertFalse(save.isEnabled)
		_ = try await self.waitForSVG(preview, channel: 2)
	}
	private func waitForSVG(_ preview: SVGPreviewView, channel: Int) async throws -> UIImage {
		for _ in 0..<50 {
			if !preview.webView.isLoading, preview.webView.bounds.width > 0 {
				let image: UIImage? = try? await withCheckedThrowingContinuation({ (continuation: CheckedContinuation<UIImage, Error>) in
					preview.webView.takeSnapshot(with: nil, completionHandler: { image, error in
						if let image { continuation.resume(returning: image) }
						else { continuation.resume(throwing: error ?? ChatImageStore.error("SVG snapshot failed")) }
					})
				})
				if let cgImage: CGImage = image?.cgImage, let center: CGImage = cgImage.cropping(to: CGRect(x: cgImage.width / 2, y: cgImage.height / 2, width: 1, height: 1)) {
					var pixel: [UInt8] = [0, 0, 0, 0]
					let context: CGContext = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
					context.draw(center, in: CGRect(x: 0, y: 0, width: 1, height: 1))
					if pixel[channel] > 200 && pixel[2 - channel] < 50 { return image! }
				}
			}
			try await Task.sleep(nanoseconds: 100_000_000)
		}
		throw ChatImageStore.error("SVG did not render the expected color")
	}
	func testFolderTotalIncludesNestedAndHiddenFilesWithoutFollowingLinks() throws {
		let root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Folder/Nested/.Hidden"), withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Empty"), withIntermediateDirectories: true)
		try Data(repeating: 1, count: 1_000).write(to: root.appendingPathComponent("Folder/main.bin"))
		try Data(repeating: 2, count: 2_000).write(to: root.appendingPathComponent("Folder/Nested/child.bin"))
		try Data(repeating: 3, count: 321).write(to: root.appendingPathComponent("Folder/Nested/.Hidden/data.bin"))
		try Data(repeating: 4, count: 17).write(to: root.appendingPathComponent("Folder/.hidden.bin"))
		try Data(repeating: 5, count: 9_999).write(to: root.appendingPathComponent("outside.bin"))
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Folder/outside-link"), withDestinationURL: root.appendingPathComponent("outside.bin"))
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Folder/Nested/cycle"), withDestinationURL: root.appendingPathComponent("Folder"))
		let info: WorkspaceFileInfo = try WorkspaceFileOperations.info("Folder", root: root)
		let size: String = try XCTUnwrap(info.fields.first(where: { $0.name == "Total size" })).value
		XCTAssertTrue(size.contains(3_338.formatted() + " bytes"), size)
		let empty: WorkspaceFileInfo = try WorkspaceFileOperations.info("Empty", root: root)
		XCTAssertEqual(empty.fields.first(where: { $0.name == "Total size" })?.value, "0 bytes")
	}
	func testMutationsRejectTraversalAndCollisionsAndOperateOnLinksRatherThanTargets() throws {
		let root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "original".write(to: root.appendingPathComponent("target.txt"), atomically: true, encoding: .utf8)
		try "keep".write(to: root.appendingPathComponent("existing.txt"), atomically: true, encoding: .utf8)
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("target.txt"))
		XCTAssertEqual(try WorkspaceFileOperations.rename("link", to: "renamed link", root: root), "renamed link")
		XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("renamed link").path), root.appendingPathComponent("target.txt").path)
		try WorkspaceFileOperations.delete("renamed link", root: root)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("target folder"), withIntermediateDirectories: true)
		try "keep nested file".write(to: root.appendingPathComponent("target folder/keep.txt"), atomically: true, encoding: .utf8)
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("folder link"), withDestinationURL: root.appendingPathComponent("target folder"))
		XCTAssertEqual(try WorkspaceFileOperations.rename("folder link", to: "renamed folder link", root: root), "renamed folder link")
		try WorkspaceFileOperations.delete("renamed folder link", root: root)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("target folder/keep.txt"), encoding: .utf8), "keep nested file")
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("target.txt"), encoding: .utf8), "original")
		for name: String in ["", "   ", ".", "..", "../escape", "nested/name", "bad\0name", "bad\nname"] {
			XCTAssertThrowsError(try WorkspaceFileOperations.rename("target.txt", to: name, root: root))
		}
		XCTAssertThrowsError(try WorkspaceFileOperations.rename("target.txt", to: "existing.txt", root: root))
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("dangling"), withDestinationURL: root.appendingPathComponent("missing.txt"))
		XCTAssertThrowsError(try WorkspaceFileOperations.rename("target.txt", to: "dangling", root: root))
		XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("dangling").path), root.appendingPathComponent("missing.txt").path)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("existing.txt"), encoding: .utf8), "keep")
		for path: String in ["", ".", "..", "../outside", "/workspace/", "/workspace", "/absolute"] {
			XCTAssertThrowsError(try WorkspaceFileOperations.delete(path, root: root))
		}
		try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: root.deletingLastPathComponent())
		XCTAssertThrowsError(try WorkspaceFileOperations.delete("escape/outside", root: root))
		XCTAssertEqual(try WorkspaceFileOperations.rename("target.txt", to: " 🌿 file with spaces.txt ", root: root), " 🌿 file with spaces.txt ")
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(" 🌿 file with spaces.txt "), encoding: .utf8), "original")
	}
	func testFolderRenamePreservesDraftAndExpansionAndDeleteClearsOpenDescendant() async throws {
		AppPaths.prepare()
		let folder: String = "File Actions " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root.appendingPathComponent("Original/Nested"), withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		try "original".write(to: root.appendingPathComponent("Original/Nested/note.txt"), atomically: true, encoding: .utf8)
		let fixture: Fixture = try self.mount()
		defer { fixture.close() }
		try self.select(folder, directory: true, fixture: fixture)
		try self.select(folder + "/Original", directory: true, fixture: fixture)
		try self.select(folder + "/Original/Nested", directory: true, fixture: fixture)
		try self.select(folder + "/Original/Nested/note.txt", fixture: fixture)
		fixture.editor.text = "unsaved draft"
		try await self.rename(fixture.controller, path: folder + "/Original", name: "Renamed 🌿")
		let relative: String = folder + "/Renamed 🌿/Nested/note.txt"
		XCTAssertNotNil(self.row(relative, fixture: fixture))
		XCTAssertNil(self.row(folder + "/Original", directory: true, fixture: fixture))
		XCTAssertEqual(fixture.editor.text, "unsaved draft")
		XCTAssertTrue(fixture.editor.isEditable)
		let save: UIButton = try self.button("Save", fixture: fixture)
		let open: UIButton = try self.button("Preview", fixture: fixture)
		XCTAssertTrue(save.isEnabled)
		var opened: String?
		fixture.controller.onOpen = { opened = $0 }
		open.sendActions(for: .touchUpInside)
		XCTAssertEqual(opened, relative)
		save.sendActions(for: .touchUpInside)
		XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Renamed 🌿/Nested/note.txt"), encoding: .utf8), "unsaved draft")
		try await self.delete(fixture.controller, path: folder + "/Renamed 🌿")
		XCTAssertNil(self.row(relative, fixture: fixture))
		XCTAssertFalse(fixture.editor.isEditable)
		XCTAssertFalse(save.isEnabled)
		XCTAssertFalse(open.isEnabled)
		XCTAssertTrue(fixture.editor.text.contains("Deleted"))
		XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Renamed 🌿").path))
	}
	func testContextMenusAndInfoShowMetadataInContentAreaAndDiscardStaleImageLoads() async throws {
		AppPaths.prepare()
		let folder: String = "File Info " + UUID().uuidString
		let root: URL = AppPaths.workspace.appendingPathComponent(folder)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let format: UIGraphicsImageRendererFormat = UIGraphicsImageRendererFormat()
		format.scale = 1
		let image: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 40), format: format).image(actions: { context in UIColor.systemGreen.setFill(); context.fill(CGRect(x: 0, y: 0, width: 80, height: 40)) })
		try XCTUnwrap(image.pngData()).write(to: root.appendingPathComponent("sample image.png"))
		try "editable".write(to: root.appendingPathComponent("note.txt"), atomically: true, encoding: .utf8)
		let fixture: Fixture = try self.mount()
		defer { fixture.close() }
		let folderMenu: UIMenu = try XCTUnwrap(fixture.controller.contextMenu(for: folder))
		XCTAssertEqual(folderMenu.children.map({ $0.title }), ["Info", "Rename", "Delete"])
		XCTAssertTrue(try XCTUnwrap(folderMenu.children.last as? UIAction).attributes.contains(.destructive))
		try self.select(folder, directory: true, fixture: fixture)
		let relative: String = folder + "/sample image.png"
		let index: Int = try XCTUnwrap(self.row(relative, fixture: fixture))
		XCTAssertNotNil(fixture.controller.tableView(fixture.table, contextMenuConfigurationForRowAt: IndexPath(row: index, section: 0), point: .zero))
		XCTAssertNotNil(fixture.controller.contextMenu(for: relative))
		try self.select(relative, fixture: fixture)
		fixture.controller.showInfo(for: relative)
		try await self.waitForInfo(fixture.editor, containing: "80 × 40 pixels")
		XCTAssertEqual(fixture.editor.accessibilityIdentifier, "workspace.fileInfo")
		XCTAssertFalse(fixture.editor.isHidden)
		XCTAssertFalse(fixture.editor.isEditable)
		XCTAssertTrue(fixture.editor.text.contains("/workspace/" + relative))
		XCTAssertTrue(fixture.editor.text.contains("Modified"))
		XCTAssertTrue(fixture.editor.text.contains("Permissions"))
		XCTAssertFalse(try self.button("Save", fixture: fixture).isEnabled)
		let background: TransparentBackgroundView = try XCTUnwrap(fixture.controller.view.subviews.compactMap({ $0 as? TransparentBackgroundView }).first)
		XCTAssertTrue(background.isHidden)
		let snapshot: UIImage = UIGraphicsImageRenderer(bounds: fixture.controller.view.bounds).image(actions: { _ in fixture.controller.view.drawHierarchy(in: fixture.controller.view.bounds, afterScreenUpdates: true) })
		try snapshot.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent("files-info.png"), options: .atomic)
		try await self.rename(fixture.controller, path: relative, name: "renamed image.png")
		try await self.waitForInfo(fixture.editor, containing: "/renamed image.png")
		XCTAssertTrue(fixture.editor.text.contains("80 × 40 pixels"))
		fixture.controller.showInfo(for: folder)
		try await self.waitForInfo(fixture.editor, containing: "2 items")
		XCTAssertTrue(fixture.editor.text.contains("Total size"))
		XCTAssertFalse(try self.button("Preview", fixture: fixture).isEnabled)
		try self.select(folder + "/note.txt", fixture: fixture)
		XCTAssertEqual(fixture.editor.text, "editable")
		XCTAssertTrue(fixture.editor.isEditable)
	}
	private struct Fixture {
		let controller: FilesViewController
		let table: UITableView
		let editor: UITextView
		let window: UIWindow
		let previous: UIWindow?
		func close() { self.window.isHidden = true; self.window.rootViewController = nil; self.previous?.makeKeyAndVisible() }
	}
	private func mount() throws -> Fixture {
		let scene: UIWindowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first)
		let previous: UIWindow? = scene.keyWindow
		let controller: FilesViewController = FilesViewController()
		let window: UIWindow = UIWindow(windowScene: scene)
		window.overrideUserInterfaceStyle = .dark
		window.rootViewController = controller
		window.makeKeyAndVisible()
		controller.view.layoutIfNeeded()
		let table: UITableView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITableView }).first)
		let editor: UITextView = try XCTUnwrap(controller.view.subviews.compactMap({ $0 as? UITextView }).first)
		return Fixture(controller: controller, table: table, editor: editor, window: window, previous: previous)
	}
	private func row(_ path: String, directory: Bool = false, fixture: Fixture) -> Int? {
		return (0..<fixture.controller.tableView(fixture.table, numberOfRowsInSection: 0)).first(where: { index in
			fixture.controller.tableView(fixture.table, cellForRowAt: IndexPath(row: index, section: 0)).accessibilityIdentifier == "workspace.\(directory ? "folder" : "file").\(path)"
		})
	}
	private func select(_ path: String, directory: Bool = false, fixture: Fixture) throws {
		let row: Int = try XCTUnwrap(self.row(path, directory: directory, fixture: fixture))
		fixture.controller.tableView(fixture.table, didSelectRowAt: IndexPath(row: row, section: 0))
		fixture.controller.view.layoutIfNeeded()
	}
	private func button(_ title: String, fixture: Fixture) throws -> UIButton {
		return try XCTUnwrap(fixture.controller.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.\(title)" }))
	}
	private func rename(_ controller: FilesViewController, path: String, name: String) async throws {
		try await withCheckedThrowingContinuation({ (continuation: CheckedContinuation<Void, Error>) in
			controller.renameItem(at: path, to: name, completion: { error in
				if let error { continuation.resume(throwing: error) }
				else { continuation.resume() }
			})
		})
	}
	private func delete(_ controller: FilesViewController, path: String) async throws {
		try await withCheckedThrowingContinuation({ (continuation: CheckedContinuation<Void, Error>) in
			controller.deleteItem(at: path, completion: { error in
				if let error { continuation.resume(throwing: error) }
				else { continuation.resume() }
			})
		})
	}
	private func waitForInfo(_ editor: UITextView, containing text: String) async throws {
		for _ in 0..<30 { if editor.text.contains(text) { return }; try await Task.sleep(nanoseconds: 100_000_000) }
		XCTFail("Expected file metadata containing: " + text)
	}
}
