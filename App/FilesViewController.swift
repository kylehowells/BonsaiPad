import UIKit
import KHComponents
import QuickLook
import UniformTypeIdentifiers
import ImageIO

final class FilesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, QLPreviewControllerDataSource {
	var onOpen: ((String) -> Void)?
	private struct Row {
		let path: String
		let name: String
		let isDirectory: Bool
		let depth: Int
	}
	private var rows: [Row] = []
	private var expandedPaths: Set<String> = []
	private var selected: String?
	private enum Content { case text, image, svg, native, other, info }
	private var svgSource: String?
	private let svgPreview: SVGPreviewView = SVGPreviewView()
	private let svgMode: UISegmentedControl = UISegmentedControl(items: ["Image", "Code"])
	private var performingFileOperation: Bool = false
	private var loadingContent: Bool = false
	private static let fileQueue: DispatchQueue = DispatchQueue(label: "Bonsai.FileOperations", qos: .userInitiated)
	private var content: Content = .other
	private var selectionID: UUID = UUID()
	private var previewURL: URL?
	private var nativePreview: QLPreviewController?
	private static let imageQueue: DispatchQueue = DispatchQueue(label: "Bonsai.FileImages", qos: .userInitiated)
	private let imageBackground: TransparentBackgroundView = TransparentBackgroundView()
	private let imageView: UIImageView = UIImageView()
	private let table: UITableView = UITableView(frame: .zero, style: .plain)
	private let editor: UITextView = WorkshopStyle.editor()
	private let pathLabel: UILabel = UILabel()
	private let saveButton: UIButton = WorkshopStyle.button("Save")
	private let openButton: UIButton = WorkshopStyle.button("Preview")
	private let refreshButton: UIButton = WorkshopStyle.button("Refresh")
	override func viewDidLoad() {
		super.viewDidLoad()
		self.view.backgroundColor = WorkshopStyle.panel
		self.table.backgroundColor = WorkshopStyle.panel
		self.table.dataSource = self
		self.table.delegate = self
		self.table.register(UITableViewCell.self, forCellReuseIdentifier: "file")
		self.pathLabel.text = "Workspace · shared in Files → Bonsai Workshop"
		self.pathLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
		self.pathLabel.textColor = .secondaryLabel
		self.editor.text = "Select a file to inspect or edit it.\n\nThe agent's /workspace is this folder.\nFiles persist on the iPad and are visible in the Files app."
		self.saveButton.addTarget(self, action: #selector(self.save), for: .touchUpInside)
		self.saveButton.isEnabled = false
		self.openButton.isEnabled = false
		self.editor.isEditable = false
		self.editor.accessibilityIdentifier = "workspace.fileEditor"
		self.openButton.addTarget(self, action: #selector(self.open), for: .touchUpInside)
		self.refreshButton.addTarget(self, action: #selector(self.refreshPressed), for: .touchUpInside)
		self.svgMode.isHidden = true
		self.svgMode.accessibilityIdentifier = "workspace.svgMode"
		self.svgMode.accessibilityLabel = "SVG display mode"
		self.svgMode.addTarget(self, action: #selector(self.svgModeChanged), for: .valueChanged)
		self.svgPreview.isHidden = true
		self.imageBackground.isHidden = true
		self.imageBackground.lightColor = UIColor(white: 0.20, alpha: 1)
		self.imageBackground.darkColor = UIColor(white: 0.15, alpha: 1)
		self.imageView.contentMode = .scaleAspectFit
		self.imageView.isUserInteractionEnabled = true
		self.imageView.accessibilityIdentifier = "workspace.imagePreview"
		self.imageView.isAccessibilityElement = true
		self.imageView.accessibilityTraits = [.image, .button]
		self.imageView.accessibilityHint = "Opens the full screen image viewer"
		self.imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.expandImage)))
		self.imageBackground.addSubview(self.imageView)
		self.imageBackground.addSubview(self.svgPreview)
		for view: UIView in [self.table, self.editor, self.imageBackground, self.pathLabel, self.saveButton, self.openButton, self.refreshButton, self.svgMode] { self.view.addSubview(view) }
		self.refresh()
	}
	override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); self.refresh() }
	func refresh() {
		guard self.isViewLoaded else { return }
		let root: URL = AppPaths.workspace.standardizedFileURL.resolvingSymlinksInPath()
		do { self.rows = try self.visibleRows(in: root, parent: "", depth: 0, ancestors: [root.path]) }
		catch { self.pathLabel.text = "Cannot list workspace: \(error.localizedDescription)"; return }
		self.table.reloadData()
		self.table.selectRow(at: nil, animated: false, scrollPosition: .none)
		if let selected: String = self.selected, let row: Int = self.rows.firstIndex(where: { $0.path == selected }) {
			self.table.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
		}
	}
	private func visibleRows(in directory: URL, parent: String, depth: Int, ancestors: Set<String>) throws -> [Row] {
		let children: [URL] = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
		let entries: [Row] = children.compactMap({ child in
			let path: String = parent.isEmpty ? child.lastPathComponent : parent + "/" + child.lastPathComponent
			guard let url: URL = try? AppPaths.resolve(path), let isDirectory: Bool = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else { return nil }
			return Row(path: path, name: child.lastPathComponent, isDirectory: isDirectory, depth: depth)
		}).sorted(by: { lhs, rhs in
			if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
			return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
		})
		var result: [Row] = []
		for entry: Row in entries {
			result.append(entry)
			guard entry.isDirectory, self.expandedPaths.contains(entry.path), let url: URL = try? AppPaths.resolve(entry.path), !ancestors.contains(url.path) else { continue }
			do { result += try self.visibleRows(in: url, parent: entry.path, depth: depth + 1, ancestors: ancestors.union([url.path])) }
			catch { EventLog.shared.append("Cannot list \(entry.path): \(error.localizedDescription)") }
		}
		return result
	}
	@objc private func refreshPressed() {
		if self.content == .info, let selected: String = self.selected { self.showInfo(for: selected) }
		else { self.refresh() }
	}
	@objc private func save() {
		guard !self.performingFileOperation, self.saveButton.isEnabled, let selected: String = self.selected else { return }
		do {
			let url: URL = try AppPaths.resolve(selected)
			guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false else { return }
			try self.editor.text.write(to: url, atomically: true, encoding: .utf8)
			if !self.svgMode.isHidden { self.svgSource = self.editor.text }
			self.pathLabel.text = "Saved · \(selected)"
		}
		catch { self.pathLabel.text = error.localizedDescription }
	}
	@objc private func open() {
		guard !self.performingFileOperation, self.openButton.isEnabled, let selected: String = self.selected, let url: URL = try? AppPaths.resolve(selected), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false else { return }
		switch self.content {
		case .text, .svg: self.onOpen?(selected)
		case .info: self.showFile(selected)
		case .image: self.expandImage()
		case .native:
			let preview: QLPreviewController = QLPreviewController()
			preview.dataSource = self
			self.present(preview, animated: true)
		case .other:
			let share: UIActivityViewController = UIActivityViewController(activityItems: [url], applicationActivities: nil)
			share.popoverPresentationController?.sourceView = self.openButton
			share.popoverPresentationController?.sourceRect = self.openButton.bounds
			self.present(share, animated: true)
		}
	}
	@objc private func expandImage() {
		guard self.content == .image, let image: UIImage = self.imageView.image else { return }
		let viewer: KHImageViewerContainerViewController = KHImageViewerContainerViewController(imageInfo: .init(fullSizeImage: image))
		viewer.sourceImageView = self.imageView
		viewer.loadViewIfNeeded()
		viewer.view.accessibilityIdentifier = "workspace.imageViewer"
		self._stackController?.presentStackContainer(viewer, animated: true)
	}
	func numberOfPreviewItems(in controller: QLPreviewController) -> Int { return self.previewURL == nil ? 0 : 1 }
	func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { return self.previewURL! as NSURL }
	func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
		guard !self.performingFileOperation, self.rows.indices.contains(indexPath.row) else { return nil }
		let path: String = self.rows[indexPath.row].path
		return UIContextMenuConfiguration(identifier: path as NSString, previewProvider: nil, actionProvider: { [weak self] _ in self?.contextMenu(for: path) })
	}
	func contextMenu(for path: String) -> UIMenu? {
		guard !self.performingFileOperation, let row: Row = self.rows.first(where: { $0.path == path }) else { return nil }
		return UIMenu(title: row.name, children: [
			UIAction(title: "Info", image: UIImage(systemName: "info.circle"), handler: { [weak self] _ in self?.showInfo(for: path) }),
			UIAction(title: "Rename", image: UIImage(systemName: "pencil"), handler: { [weak self] _ in self?.presentRename(row) }),
			UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive, handler: { [weak self] _ in self?.presentDelete(row) })
		])
	}
	private func presentRename(_ row: Row) {
		let alert: UIAlertController = UIAlertController(title: row.isDirectory ? "Rename Folder" : "Rename File", message: nil, preferredStyle: .alert)
		alert.addTextField(configurationHandler: { field in
			field.text = row.name
			field.autocapitalizationType = .none
			field.autocorrectionType = .no
			field.accessibilityLabel = "New name"
		})
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		let rename: UIAlertAction = UIAlertAction(title: "Rename", style: .default, handler: { [weak self, weak alert] _ in
			guard let name: String = alert?.textFields?.first?.text else { return }
			self?.renameItem(at: row.path, to: name)
		})
		rename.isEnabled = false
		alert.addAction(rename)
		alert.preferredAction = rename
		alert.textFields?.first?.addAction(UIAction(handler: { [weak alert, weak rename] _ in
			let name: String = alert?.textFields?.first?.text ?? ""
			rename?.isEnabled = WorkspaceFileOperations.validName(name) && name != row.name
		}), for: .editingChanged)
		self.present(alert, animated: true)
	}
	private func presentDelete(_ row: Row) {
		let url: URL? = try? WorkspaceFileOperations.entryURL(row.path)
		let link: Bool = url.flatMap({ try? FileManager.default.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType }) == .typeSymbolicLink
		let message: String = row.isDirectory && !link ? "This permanently deletes the folder and everything inside it." : "This permanently deletes the item from your workspace."
		let alert: UIAlertController = UIAlertController(title: "Delete “\(row.name)”?", message: message, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		alert.addAction(UIAlertAction(title: "Delete", style: .destructive, handler: { [weak self] _ in self?.deleteItem(at: row.path) }))
		self.present(alert, animated: true)
	}
	func renameItem(at path: String, to name: String, completion: ((Error?) -> Void)? = nil) {
		self.performFileOperation({ try WorkspaceFileOperations.rename(path, to: name) }, completion: { [weak self] result in
			guard let self else { return }
			if case .success(let destination) = result {
				self.expandedPaths = Set(self.expandedPaths.map({ Self.relocatedPath($0, from: path, to: destination) }))
				if let selected: String = self.selected, Self.contains(selected, in: path) {
					let relocated: String = Self.relocatedPath(selected, from: path, to: destination)
					if self.content == .text || self.content == .svg {
						self.selected = relocated
						self.pathLabel.text = relocated
						self.previewURL = try? AppPaths.resolve(relocated)
					}
					else if self.content == .info { self.showInfo(for: relocated) }
					else { self.showFile(relocated) }
				}
			}
			self.updateFileActions()
			self.refresh()
			if case .failure(let error) = result { self.showFileError("Cannot Rename", error: error); completion?(error) }
			else { completion?(nil) }
		})
	}
	func deleteItem(at path: String, completion: ((Error?) -> Void)? = nil) {
		self.performFileOperation({ try WorkspaceFileOperations.delete(path); return path }, completion: { [weak self] result in
			guard let self else { return }
			if case .success = result {
				self.expandedPaths = self.expandedPaths.filter({ !Self.contains($0, in: path) })
				if let selected: String = self.selected, Self.contains(selected, in: path) {
					self.prepareContent(for: nil)
					self.openButton.isEnabled = false
					self.editor.text = "Deleted “\((path as NSString).lastPathComponent)”."
				}
			}
			self.refresh()
			if case .failure(let error) = result { self.showFileError("Cannot Delete", error: error); completion?(error) }
			else { completion?(nil) }
		})
	}
	private static func contains(_ path: String, in parent: String) -> Bool { return path == parent || path.hasPrefix(parent + "/") }
	private static func relocatedPath(_ path: String, from source: String, to destination: String) -> String {
		return self.contains(path, in: source) ? destination + String(path.dropFirst(source.count)) : path
	}
	private func performFileOperation(_ operation: @escaping () throws -> String, completion: @escaping (Result<String, Error>) -> Void) {
		guard !self.performingFileOperation else {
			completion(.failure(NSError(domain: "WorkspaceFiles", code: 2, userInfo: [NSLocalizedDescriptionKey: "Another file operation is still running."])))
			return
		}
		self.performingFileOperation = true
		self.svgMode.isEnabled = false
		self.table.isUserInteractionEnabled = false
		self.refreshButton.isEnabled = false
		self.saveButton.isEnabled = false
		self.openButton.isEnabled = false
		self.editor.isEditable = false
		Self.fileQueue.async(execute: { [weak self] in
			let result: Result<String, Error> = Result(catching: operation)
			DispatchQueue.main.async(execute: { [weak self] in
				guard let self else { return }
				self.performingFileOperation = false
				self.svgMode.isEnabled = true
				self.table.isUserInteractionEnabled = true
				self.refreshButton.isEnabled = true
				self.updateFileActions()
				completion(result)
			})
		})
	}
	private func showFileError(_ title: String, error: Error) {
		let alert: UIAlertController = UIAlertController(title: title, message: error.localizedDescription, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: "OK", style: .default))
		if let presented: UIViewController = self.presentedViewController, presented.isBeingDismissed, let transition: UIViewControllerTransitionCoordinator = presented.transitionCoordinator {
			transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.present(alert, animated: true) })
		}
		else { self.present(alert, animated: true) }
	}
	func showInfo(for path: String) {
		guard !self.performingFileOperation else { return }
		self.prepareContent(for: path)
		self.content = .info
		self.loadingContent = true
		self.editor.accessibilityIdentifier = "workspace.fileInfo"
		self.editor.text = "Loading file information…"
		self.openButton.setTitle("Open", for: .normal)
		self.openButton.isEnabled = false
		let selectionID: UUID = self.selectionID
		Self.fileQueue.async(execute: { [weak self] in
			let result: Result<WorkspaceFileInfo, Error> = Result(catching: { try WorkspaceFileOperations.info(path) })
			DispatchQueue.main.async(execute: { [weak self] in
				guard let self, self.selectionID == selectionID else { return }
				self.loadingContent = false
				switch result {
				case .success(let info):
					let text: NSMutableAttributedString = NSMutableAttributedString(string: info.name + "\n\n", attributes: [.font: UIFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: UIColor.white])
					for field: (name: String, value: String) in info.fields {
						text.append(NSAttributedString(string: field.name + "\n", attributes: [.font: UIFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: UIColor.secondaryLabel]))
						text.append(NSAttributedString(string: field.value + "\n\n", attributes: [.font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular), .foregroundColor: UIColor(white: 0.93, alpha: 1)]))
					}
					self.editor.attributedText = text
					self.editor.setContentOffset(.zero, animated: false)
					self.updateFileActions()
				case .failure(let error): self.editor.text = "Cannot read file information.\n\(error.localizedDescription)"
					self.updateFileActions()
				}
			})
		})
		self.refresh()
	}
	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { return self.rows.count }
	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell: UITableViewCell = tableView.dequeueReusableCell(withIdentifier: "file", for: indexPath)
		let row: Row = self.rows[indexPath.row]
		var configuration: UIListContentConfiguration = cell.defaultContentConfiguration()
		configuration.text = row.name
		configuration.textProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
		configuration.textProperties.numberOfLines = 2
		configuration.image = UIImage(systemName: row.isDirectory ? (self.expandedPaths.contains(row.path) ? "folder" : "folder.fill") : Self.fileIcon(row.path))
		configuration.imageProperties.tintColor = row.isDirectory ? WorkshopStyle.accent : .secondaryLabel
		cell.contentConfiguration = configuration
		cell.backgroundColor = WorkshopStyle.panel
		cell.indentationLevel = row.depth
		cell.indentationWidth = 14
		cell.accessibilityIdentifier = "workspace.\(row.isDirectory ? "folder" : "file").\(row.path)"
		cell.accessibilityValue = row.isDirectory ? (self.expandedPaths.contains(row.path) ? "Expanded" : "Collapsed") : nil
		if row.isDirectory {
			let arrow: UIImageView = UIImageView(image: UIImage(systemName: self.expandedPaths.contains(row.path) ? "chevron.down" : "chevron.right"))
			arrow.tintColor = .secondaryLabel
			arrow.frame.size = CGSize(width: 12, height: 14)
			arrow.contentMode = .scaleAspectFit
			cell.accessoryView = arrow
		}
		else { cell.accessoryView = nil }
		return cell
	}
	func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
		guard !self.performingFileOperation, self.rows.indices.contains(indexPath.row) else { return }
		let row: Row = self.rows[indexPath.row]
		if row.isDirectory {
			if self.expandedPaths.contains(row.path) { self.expandedPaths.remove(row.path) }
			else { self.expandedPaths.insert(row.path) }
			tableView.deselectRow(at: indexPath, animated: false)
			self.refresh()
			return
		}
		self.showFile(row.path)
	}
	private func prepareContent(for path: String?) {
		self.selected = path
		self.loadingContent = false
		self.selectionID = UUID()
		self.content = .other
		self.previewURL = nil
		self.clearNativePreview()
		self.svgSource = nil
		self.svgMode.isHidden = true
		self.svgPreview.isHidden = true
		self.svgPreview.clear()
		self.imageBackground.isHidden = true
		self.imageView.isHidden = false
		self.imageView.image = nil
		self.editor.isHidden = false
		self.saveButton.isEnabled = false
		self.openButton.isEnabled = true
		self.openButton.setTitle("Share", for: .normal)
		self.editor.isEditable = false
		self.editor.attributedText = nil
		self.editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
		self.editor.textColor = UIColor(white: 0.9, alpha: 1)
		self.editor.accessibilityIdentifier = "workspace.fileEditor"
		self.pathLabel.text = path ?? "Workspace · shared in Files → Bonsai Workshop"
		self.view.setNeedsLayout()
	}
	private func showFile(_ path: String) {
		self.prepareContent(for: path)
		do {
			let url: URL = try AppPaths.resolve(path)
			guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false else { self.selected = nil; self.openButton.isEnabled = false; self.refresh(); return }
			self.previewURL = url
			let type: UTType? = UTType(filenameExtension: url.pathExtension)
			if type?.conforms(to: .svg) == true || url.pathExtension.lowercased() == "svg" {
				guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 32 * 1024 * 1024 else { throw ChatImageStore.error("SVG is too large to preview (32 MB limit).") }
				self.svgSource = try String(contentsOf: url, encoding: .utf8)
				self.svgMode.isHidden = false
				self.svgMode.selectedSegmentIndex = 0
				self.showSVGMode()
			}
			else if type?.conforms(to: .image) == true {
				self.loadImage(url)
			}
			else if Self.isDocument(type), QLPreviewController.canPreview(url as NSURL) {
				self.showNativePreview()
			}
			else if (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) < 2_000_000,
				let data: Data = try? Data(contentsOf: url), !data.contains(0), let text: String = String(data: data, encoding: .utf8) {
				self.content = .text
				self.editor.text = text
				self.saveButton.isEnabled = true
				self.editor.isEditable = true
				self.openButton.setTitle("Preview", for: .normal)
			}
			else { self.showNativeOrInfo() }
		}
		catch { self.openButton.isEnabled = false; self.editor.text = "Cannot open file.\n\(error.localizedDescription)" }
	}
	@objc private func svgModeChanged() {
		guard !self.performingFileOperation else { return }
		if self.content == .text { self.svgSource = self.editor.text }
		self.showSVGMode()
	}
	private func showSVGMode() {
		guard let source: String = self.svgSource else { return }
		let image: Bool = self.svgMode.selectedSegmentIndex == 0
		self.content = image ? .svg : .text
		self.editor.isHidden = image
		self.imageBackground.isHidden = !image
		self.imageView.isHidden = true
		self.svgPreview.isHidden = !image
		if image { self.svgPreview.show(source) }
		else { self.editor.text = source; self.svgPreview.clear() }
		self.openButton.setTitle("Preview", for: .normal)
		self.updateFileActions()
		self.view.setNeedsLayout()
	}
	private static func isDocument(_ type: UTType?) -> Bool {
		guard let type: UTType else { return false }
		return [UTType.image, .pdf, .audiovisualContent, .presentation, .spreadsheet, .rtf, .archive].contains(where: { type.conforms(to: $0) }) || type.identifier.hasPrefix("org.openxmlformats.") || type.identifier.hasPrefix("com.microsoft.") || type.identifier.hasPrefix("com.apple.iwork.")
	}
	private static func fileIcon(_ path: String) -> String {
		guard let type: UTType = UTType(filenameExtension: (path as NSString).pathExtension) else { return "doc" }
		if type.conforms(to: .image) { return "photo" }
		if type.conforms(to: .pdf) { return "doc.richtext" }
		if type.conforms(to: .movie) { return "film" }
		if type.conforms(to: .audio) { return "waveform" }
		if type.conforms(to: .archive) { return "archivebox" }
		return type.conforms(to: .text) || type.conforms(to: .sourceCode) ? "doc.text" : "doc"
	}
	private func loadImage(_ url: URL) {
		self.loadingContent = true
		self.editor.text = "Loading image…"
		self.openButton.isEnabled = false
		let selectionID: UUID = self.selectionID
		Self.imageQueue.async(execute: { [weak self] in
			let image: UIImage? = autoreleasepool(invoking: {
				guard let source: CGImageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
					let image: CGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
				return UIImage(cgImage: image)
			})
			DispatchQueue.main.async(execute: { [weak self] in
				guard let self, self.selectionID == selectionID else { return }
				self.loadingContent = false
				guard let image: UIImage else { self.showNativeOrInfo(); self.updateFileActions(); return }
				self.content = .image
				self.imageView.image = image
				self.imageView.accessibilityLabel = url.lastPathComponent
				self.imageBackground.isHidden = false
				self.editor.isHidden = true
				self.openButton.setTitle("Expand", for: .normal)
				self.updateFileActions()
			})
		})
	}
	private func updateFileActions() {
		self.saveButton.isEnabled = !self.performingFileOperation && self.content == .text && self.selected != nil
		self.editor.isEditable = self.saveButton.isEnabled
		self.openButton.isEnabled = !self.performingFileOperation && !self.loadingContent && self.selected.flatMap({ try? AppPaths.resolve($0).resourceValues(forKeys: [.isDirectoryKey]).isDirectory }) == false
	}
	private func clearNativePreview() {
		guard let preview: QLPreviewController = self.nativePreview else { return }
		preview.willMove(toParent: nil)
		preview.view.removeFromSuperview()
		preview.removeFromParent()
		self.nativePreview = nil
	}
	private func showNativePreview() {
		self.content = .native
		self.editor.isHidden = true
		self.openButton.setTitle("Expand", for: .normal)
		let preview: QLPreviewController = QLPreviewController()
		preview.dataSource = self
		self.addChild(preview)
		self.view.addSubview(preview.view)
		preview.view.accessibilityIdentifier = "workspace.nativePreview"
		preview.didMove(toParent: self)
		self.nativePreview = preview
		self.view.setNeedsLayout()
	}
	private func showNativeOrInfo() {
		guard let url: URL = self.previewURL else { return }
		if QLPreviewController.canPreview(url as NSURL) { self.showNativePreview(); return }
		let size: Int64 = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
		let type: String = UTType(filenameExtension: url.pathExtension)?.localizedDescription ?? "File"
		self.editor.text = "\(url.lastPathComponent)\n\n\(type) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))\n\nThis file has no built-in preview. Use Share to open it in another app, or inspect it in Terminal."
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width: CGFloat = self.view.bounds.width
		let sidebar: CGFloat = min(220, width * 0.34)
		self.pathLabel.frame = CGRect(x: 12, y: 8, width: max(0, width - (self.svgMode.isHidden ? 24 : 180)), height: 23)
		self.svgMode.zeroedContextualFrame = CGRect(x: width - 158, y: 7, width: 150, height: 26)
		self.refreshButton.frame = CGRect(x: 8, y: 37, width: 96, height: 32)
		self.saveButton.frame = CGRect(x: width - 176, y: 37, width: 70, height: 32)
		self.openButton.frame = CGRect(x: width - 98, y: 37, width: 90, height: 32)
		self.table.frame = CGRect(x: 0, y: 78, width: sidebar, height: max(0, self.view.bounds.height - 78))
		self.editor.frame = CGRect(x: sidebar + 1, y: 78, width: width - sidebar - 1, height: max(0, self.view.bounds.height - 78))
		self.imageBackground.zeroedContextualFrame = self.editor.frame
		self.imageView.zeroedContextualFrame = self.imageBackground.bounds.insetBy(dx: 12, dy: 12)
		self.svgPreview.zeroedContextualFrame = self.imageView.frame
		self.nativePreview?.view.zeroedContextualFrame = self.editor.frame
	}
}

#if DEBUG
import SwiftUI
#Preview("Workspace files") {
	StackControllerViewController(rootViewController: FilesViewController())
}
#endif
