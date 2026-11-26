import UIKit
import KHComponents
import PhotosUI
import UniformTypeIdentifiers

final class ChatViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextViewDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
	weak var agent: AgentSession?
	private(set) var pendingImages: [ChatImage] = []
	private var importingImage: Bool = false
	private var imageViewer: ChatImageViewerContainer?
	private var deferredTranscript: [ChatMessage]?
	private var displayedMessages: [ChatMessage] = []
	private var rowHeights: [CGFloat] = []
	private var measuredWidth: CGFloat = -1
	override func loadView() { self.view = ChatView() }
	var _view: ChatView { return self.view as! ChatView }
	override func viewDidLoad() {
		super.viewDidLoad()
		self._view.table.dataSource = self
		self._view.table.delegate = self
		self._view.input.delegate = self
		self._view.send.addTarget(self, action: #selector(self.sendPressed), for: .touchUpInside)
		self._view.attach.addTarget(self, action: #selector(self.attachPressed), for: .touchUpInside)
		self._view.latest.addTarget(self, action: #selector(self.showLatest), for: .touchUpInside)
		self._view.images.onRemove = { [weak self] index in
			guard let self, index < self.pendingImages.count else { return }
			self.pendingImages.remove(at: index)
			self.refreshAttachments()
		}
		self._view.images.onOpen = { [weak self] index, source in
			guard let self, index < self.pendingImages.count else { return }
			self.showImage(self.pendingImages[index], source: source)
		}
		self._view.table.register(ChatCell.self, forCellReuseIdentifier: "chat")
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		self.updateTranscript(self.displayedMessages)
		self._view.table.pinToLatestIfNeeded()
	}
	@objc private func showLatest() {
		self.setFollowingLatest(true)
		self._view.table.layoutIfNeeded()
		self._view.table.pinToLatestIfNeeded(force: true)
	}
	private func setFollowingLatest(_ following: Bool) {
		self._view.table.followsLatest = following
		self._view.latest.isHidden = following || self.displayedMessages.isEmpty
	}
	@objc private func sendPressed() {
		guard let agent: AgentSession = self.agent else { return }
		if agent.busy { agent.stop(); return }
		let text: String = self._view.input.text
		guard agent.runtime.loaded else { self._view.hint.text = "Open Model → Download, then Load model."; return }
		guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !self.pendingImages.isEmpty else { return }
		guard self.pendingImages.isEmpty || FileManager.default.fileExists(atPath: ModelAsset.vision.localURL.path) else { self._view.hint.text = "Download the vision projector in Model before sending images."; return }
		self.setFollowingLatest(true)
		let images: [ChatImage] = self.pendingImages
		self.pendingImages = []
		self.refreshAttachments()
		self._view.input.text = ""
		self._view.input.resignFirstResponder()
		agent.send(text, images: images)
	}
	func addImage(from url: URL, name: String? = nil) throws {
		guard self.pendingImages.count < 4 else { throw ChatImageStore.error("Attach up to four images per message.") }
		self.pendingImages.append(try ChatImageStore.importFile(url, name: name))
		self.loadViewIfNeeded()
		self.refreshAttachments()
	}
	private func refreshAttachments() {
		self._view.images.setImages(self.pendingImages, removable: true)
		self._view.imageCount = self.pendingImages.count
		self._view.setNeedsLayout()
		self.refresh()
	}
	@objc private func attachPressed() {
		let sheet: UIAlertController = UIAlertController(title: "Attach image", message: "Images are processed by the local vision model on this iPad.", preferredStyle: .actionSheet)
		sheet.addAction(UIAlertAction(title: "Choose Photos", style: .default, handler: { [weak self] _ in
			guard let self else { return }
			var configuration: PHPickerConfiguration = PHPickerConfiguration()
			configuration.filter = .images
			configuration.selectionLimit = max(1, 4 - self.pendingImages.count)
			let picker: PHPickerViewController = PHPickerViewController(configuration: configuration)
			picker.delegate = self
			self.present(picker, animated: true)
		}))
		sheet.addAction(UIAlertAction(title: "Choose Image Files", style: .default, handler: { [weak self] _ in
			let picker: UIDocumentPickerViewController = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
			picker.allowsMultipleSelection = true
			picker.delegate = self
			self?.present(picker, animated: true)
		}))
		sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		sheet.popoverPresentationController?.sourceView = self._view.attach
		sheet.popoverPresentationController?.sourceRect = self._view.attach.bounds
		self.present(sheet, animated: true)
	}
	func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
		picker.dismiss(animated: true)
		guard !results.isEmpty else { return }
		self.importingImage = true
		self.refresh()
		Task(operation: { [weak self] in
			guard let self else { return }
			defer { self.importingImage = false; self.refresh() }
			do {
				for result: PHPickerResult in results.prefix(4 - self.pendingImages.count) {
					let file: URL = try await Self.copyPhoto(result.itemProvider)
					defer { try? FileManager.default.removeItem(at: file) }
					try self.addImage(from: file, name: result.itemProvider.suggestedName ?? "Photo")
				}
			} catch { self.imageError(error) }
		})
	}
	private nonisolated static func copyPhoto(_ provider: NSItemProvider) async throws -> URL {
		return try await withCheckedThrowingContinuation({ continuation in
			let type: String = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) ?? UTType.image.identifier
			provider.loadFileRepresentation(forTypeIdentifier: type, completionHandler: { url, error in
				do {
					guard let url: URL else { throw error ?? ChatImageStore.error("The selected photo could not be loaded.") }
					let copy: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".image")
					try FileManager.default.copyItem(at: url, to: copy)
					continuation.resume(returning: copy)
				} catch { continuation.resume(throwing: error) }
			})
		})
	}
	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		do {
			for url: URL in urls.prefix(4 - self.pendingImages.count) {
				let access: Bool = url.startAccessingSecurityScopedResource()
				defer { if access { url.stopAccessingSecurityScopedResource() } }
				try self.addImage(from: url)
			}
		} catch { self.imageError(error) }
	}
	private func imageError(_ error: Error) {
		let alert: UIAlertController = UIAlertController(title: "Image attachment", message: error.localizedDescription, preferredStyle: .alert)
		alert.addAction(UIAlertAction(title: "OK", style: .default))
		self.present(alert, animated: true)
	}
	private func showImage(_ image: ChatImage, source: UIImageView) {
		guard let stack: StackControllerViewController = self._stackController, let url: URL = try? ChatImageStore.url(for: image) else { return }
		self.view.endEditing(true)
		let viewer: ChatImageViewerContainer = ChatImageViewerContainer(imageInfo: .init(thumbnailImage: source.image, imageURL: url))
		viewer.sourceImageView = source
		viewer.loadViewIfNeeded()
		viewer.view.accessibilityIdentifier = "chat.imageViewer"
		viewer.title = image.name
		viewer.onDismiss = { [weak self] in
			guard let self else { return }
			self.imageViewer = nil
			let messages: [ChatMessage]? = self.deferredTranscript
			self.deferredTranscript = nil
			if let messages { self.updateTranscript(messages) }
		}
		self.imageViewer = viewer
		stack.presentStackContainer(viewer, animated: true)
	}
	func refresh() {
		guard self.isViewLoaded, let agent: AgentSession = self.agent else { return }
		self.updateTranscript(agent.messages)
		self._view.hint.text = agent.status
		self._view.send.setTitle(agent.busy ? "Stop" : "Send ↑", for: .normal)
		self._view.send.isEnabled = agent.busy || (agent.runtime.loaded && !self.importingImage)
		self._view.attach.isEnabled = !agent.busy && !self.importingImage && self.pendingImages.count < 4
	}
	/// Render a stable snapshot; status-only refreshes need no table reload.
	func updateTranscript(_ messages: [ChatMessage]) {
		self.loadViewIfNeeded()
		// Keep the animation source attached while generation continues behind
		// the full-screen viewer. Render the latest snapshot after zooming back.
		if self.imageViewer != nil {
			if messages != self.displayedMessages { self.deferredTranscript = messages }
			return
		}
		let table: ChatTranscriptTableView = self._view.table
		let width: CGFloat = table.bounds.width
		let widthChanged: Bool = width != self.measuredWidth
		guard widthChanged || messages != self.displayedMessages else { return }
		let newRequest: Bool = messages.filter({ $0.role == "user" }).count > self.displayedMessages.filter({ $0.role == "user" }).count
		if newRequest || messages.isEmpty { self.setFollowingLatest(true) }
		// Keep the same visible message when reading older output, including when
		// an earlier row shrinks or a resize reflows its text.
		let anchor: IndexPath? = !table.followsLatest && !table.isUserScrolling ? table.indexPathsForVisibleRows?.min() : nil
		let oldRect: CGRect = anchor.map({ table.rectForRow(at: $0) }) ?? .zero
		let oldOffset: CGFloat = table.contentOffset.y - oldRect.minY
		let heights: [CGFloat] = messages.enumerated().map({ index, message in
			if !widthChanged, index < self.displayedMessages.count, self.displayedMessages[index] == message { return self.rowHeights[index] }
			return ChatCell.height(message, width: width)
		})
		self.displayedMessages = messages
		self.rowHeights = heights
		self.measuredWidth = width
		self._view.welcome.isHidden = !messages.isEmpty
		table.reloadData()
		table.layoutIfNeeded()
		if let anchor, anchor.row < messages.count {
			let rect: CGRect = table.rectForRow(at: anchor)
			let offset: CGFloat = widthChanged && oldRect.height > 0 ? oldOffset / oldRect.height * rect.height : min(oldOffset, max(0, rect.height - 1))
			let y: CGFloat = min(table.latestOffsetY, max(-table.adjustedContentInset.top, rect.minY + offset))
			table.setContentOffset(CGPoint(x: table.contentOffset.x, y: y), animated: false)
		}
		table.pinToLatestIfNeeded(force: newRequest || messages.isEmpty)
		self._view.latest.isHidden = table.followsLatest || messages.isEmpty
	}
	func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
		guard scrollView === self._view.table else { return }
		self.setFollowingLatest(false)
	}
	func scrollViewDidScroll(_ scrollView: UIScrollView) {
		guard scrollView === self._view.table, self._view.table.isUserScrolling, !self._view.table.isPinning else { return }
		self.setFollowingLatest(self._view.table.isNearLatest)
	}
	func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
		guard scrollView === self._view.table, !decelerate else { return }
		self.setFollowingLatest(self._view.table.isNearLatest)
	}
	func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
		guard scrollView === self._view.table else { return }
		self.setFollowingLatest(self._view.table.isNearLatest)
	}
	func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
		if scrollView === self._view.table { self.setFollowingLatest(false) }
		return true
	}
	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { return self.displayedMessages.count }
	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell: ChatCell = tableView.dequeueReusableCell(withIdentifier: "chat", for: indexPath) as! ChatCell
		cell.configure(self.displayedMessages[indexPath.row])
		cell.onImageSelected = { [weak self] image, source in self?.showImage(image, source: source) }
		return cell
	}
	func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
		return self.rowHeights[indexPath.row]
	}
}

private final class ChatImageViewerContainer: KHImageViewerContainerViewController {
	var onDismiss: (() -> Void)?
	override func dismissContent(animated: Bool, animatedUpdates: @escaping () -> Void, completion: @escaping () -> Void) {
		super.dismissContent(animated: animated, animatedUpdates: animatedUpdates, completion: { [weak self] in
			completion()
			self?.onDismiss?()
		})
	}
}

final class ChatView: UIView {
	let table: ChatTranscriptTableView = ChatTranscriptTableView(frame: .zero, style: .plain)
	let latest: UIButton = WorkshopStyle.button("Latest ↓")
	let input: UITextView = WorkshopStyle.editor()
	let send: UIButton = WorkshopStyle.button("Send ↑")
	let attach: UIButton = WorkshopStyle.button("＋ Image")
	let images: ChatImageStrip = ChatImageStrip()
	var imageCount: Int = 0
	let hint: UILabel = UILabel()
	let welcome: UILabel = UILabel()
	private let composer: UIView = UIView()
	override init(frame: CGRect) {
		super.init(frame: frame)
		self.backgroundColor = WorkshopStyle.panel
		self.table.backgroundColor = .clear
		self.table.separatorStyle = .none
		self.table.keyboardDismissMode = .interactive
		self.table.accessibilityIdentifier = "chat.transcript"
		self.table.contentInsetAdjustmentBehavior = .never
		self.table.estimatedRowHeight = 0
		self.table.estimatedSectionHeaderHeight = 0
		self.table.estimatedSectionFooterHeight = 0
		self.latest.isHidden = true
		self.latest.accessibilityIdentifier = "chat.latest"
		self.latest.accessibilityLabel = "Scroll to latest message"
		self.latest.layer.shadowOpacity = 0.35
		self.latest.layer.shadowRadius = 6
		self.composer.backgroundColor = WorkshopStyle.raised
		self.composer.layer.cornerRadius = 16
		self.composer.layer.borderWidth = 1
		self.composer.layer.borderColor = WorkshopStyle.border.cgColor
		self.composer.layer.shadowOpacity = 0.3
		self.composer.layer.shadowRadius = 8
		self.input.backgroundColor = WorkshopStyle.background
		self.input.layer.cornerRadius = 10
		self.input.font = .systemFont(ofSize: 16)
		self.input.accessibilityLabel = "Message Bonsai"
		self.input.accessibilityIdentifier = "chat.input"
		self.send.tintColor = WorkshopStyle.accent
		self.attach.accessibilityIdentifier = "chat.attach"
		self.attach.accessibilityLabel = "Attach image"
		self.hint.font = .systemFont(ofSize: 11)
		self.hint.textColor = .secondaryLabel
		self.hint.numberOfLines = 2
		self.welcome.text = "Your local coding workshop\n\nAsk Bonsai to build a website, make a game, or edit the files in your workspace.\n\nDownload the model once. Everything then runs on this iPad."
		self.welcome.font = .systemFont(ofSize: 18, weight: .medium)
		self.welcome.textColor = UIColor(white: 0.72, alpha: 1)
		self.welcome.numberOfLines = 0
		for view: UIView in [self.table, self.welcome, self.composer, self.hint, self.latest] { self.addSubview(view) }
		self.composer.addSubview(self.input)
		self.composer.addSubview(self.send)
		self.composer.addSubview(self.attach)
		self.composer.addSubview(self.images)
	}
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	override func layoutSubviews() {
		super.layoutSubviews()
		let width: CGFloat = self.bounds.width
		let imageHeight: CGFloat = self.imageCount > 0 ? 72 : 0
		let baseHeight: CGFloat = min(140, max(96, self.bounds.height * 0.22))
		let composerHeight: CGFloat = baseHeight + imageHeight
		self.hint.frame = CGRect(x: 16, y: self.bounds.height - 34, width: width - 32, height: 30)
		self.composer.frame = CGRect(x: 12, y: self.hint.frame.minY - composerHeight - 8, width: width - 24, height: composerHeight)
		self.images.isHidden = self.imageCount == 0
		self.images.frame = CGRect(x: 7, y: 7, width: self.composer.bounds.width - 14, height: 64)
		self.input.frame = CGRect(x: 7, y: 7 + imageHeight, width: self.composer.bounds.width - 14, height: baseHeight - 52)
		self.attach.frame = CGRect(x: 7, y: composerHeight - 39, width: 112, height: 32)
		self.send.frame = CGRect(x: self.composer.bounds.width - 91, y: composerHeight - 39, width: 84, height: 32)
		self.table.frame = CGRect(x: 0, y: 0, width: width, height: max(0, self.composer.frame.minY - 8))
		self.latest.frame = CGRect(x: max(12, width - 130), y: max(0, self.table.frame.maxY - 44), width: 114, height: 36)
		self.welcome.frame = CGRect(x: 24, y: 40, width: width - 48, height: max(0, min(300, self.table.bounds.height - 40)))
	}
}

/// Pin after UIKit resolves row heights/content size, rather than aligning a
/// possibly oversized last row against stale estimated geometry.
final class ChatTranscriptTableView: UITableView {
	var followsLatest: Bool = true {
		didSet { if self.followsLatest { self.setNeedsLayout() } }
	}
	private(set) var isPinning: Bool = false
	var isUserScrolling: Bool { return self.isTracking || self.isDragging || self.isDecelerating }
	var latestOffsetY: CGFloat { return max(-self.adjustedContentInset.top, self.contentSize.height - self.bounds.height + self.adjustedContentInset.bottom) }
	var isNearLatest: Bool { return self.latestOffsetY - self.contentOffset.y <= 44 }
	override var contentSize: CGSize {
		didSet { if oldValue != self.contentSize { self.setNeedsLayout() } }
	}
	override func layoutSubviews() {
		super.layoutSubviews()
		self.pinToLatestIfNeeded()
	}
	override func adjustedContentInsetDidChange() {
		super.adjustedContentInsetDidChange()
		self.setNeedsLayout()
	}
	func pinToLatestIfNeeded(force: Bool = false) {
		guard self.followsLatest, !self.isPinning, force || !self.isUserScrolling, self.bounds.width > 0, self.bounds.height > 0 else { return }
		let y: CGFloat = self.latestOffsetY
		guard abs(self.contentOffset.y - y) > 0.5 else { return }
		self.isPinning = true
		self.setContentOffset(CGPoint(x: self.contentOffset.x, y: y), animated: false)
		self.isPinning = false
	}
}

final class ChatCell: UITableViewCell {
	var onImageSelected: ((ChatImage, UIImageView) -> Void)?
	private let bubble: UIView = UIView()
	private let roleLabel: UILabel = UILabel()
	private let timestampLabel: UILabel = UILabel()
	private static let timeFormatter: DateFormatter = {
		let formatter: DateFormatter = DateFormatter()
		formatter.locale = .autoupdatingCurrent
		formatter.timeZone = .autoupdatingCurrent
		formatter.timeStyle = .medium
		return formatter
	}()
	private let body: UILabel = UILabel()
	private let images: ChatImageStrip = ChatImageStrip()
	private var message: ChatMessage = ChatMessage(role: "assistant", text: "")
	override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
		super.init(style: style, reuseIdentifier: reuseIdentifier)
		self.backgroundColor = .clear
		self.selectionStyle = .none
		self.bubble.layer.cornerRadius = 12
		self.bubble.layer.borderWidth = 1
		self.bubble.layer.borderColor = WorkshopStyle.border.cgColor
		self.roleLabel.font = .systemFont(ofSize: 10, weight: .bold)
		self.timestampLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
		self.timestampLabel.textColor = .secondaryLabel
		self.timestampLabel.textAlignment = .right
		self.timestampLabel.accessibilityIdentifier = "chat.messageTimestamp"
		self.body.numberOfLines = 0
		self.body.textColor = UIColor(white: 0.93, alpha: 1)
		self.contentView.addSubview(self.bubble)
		self.bubble.addSubview(self.roleLabel)
		self.bubble.addSubview(self.timestampLabel)
		self.bubble.addSubview(self.body)
		self.bubble.addSubview(self.images)
		self.images.onOpen = { [weak self] index, source in
			guard let self, let images: [ChatImage] = self.message.images, index < images.count else { return }
			self.onImageSelected?(images[index], source)
		}
	}
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	static func display(_ message: ChatMessage) -> String {
		if message.role == "tool" { return String(message.text.prefix(2500)) }
		return message.text.isEmpty ? "Working…" : message.text
	}
	static func font(_ message: ChatMessage) -> UIFont { return message.kind == "message" ? .systemFont(ofSize: 15) : .monospacedSystemFont(ofSize: 12, weight: .regular) }
	static func height(_ message: ChatMessage, width: CGFloat) -> CGFloat {
		let rect: CGRect = (self.display(message) as NSString).boundingRect(with: CGSize(width: max(50, width - 52), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: self.font(message)], context: nil)
		return ceil(rect.height) + 58 + ((message.images ?? []).isEmpty ? 0 : 148)
	}
	func configure(_ message: ChatMessage) {
		self.message = message
		self.body.text = Self.display(message)
		self.body.font = Self.font(message)
		self.images.setImages(message.images ?? [], removable: false)
		self.images.isHidden = (message.images ?? []).isEmpty
		self.roleLabel.text = message.role == "user" ? "YOU" : message.role == "tool" ? "TOOL RESULT" : message.kind == "tool" ? "BONSAI · TOOL" : "BONSAI"
		self.roleLabel.textColor = message.role == "user" ? .systemTeal : WorkshopStyle.accent
		self.timestampLabel.text = message.timestamp.map({ Self.timeFormatter.string(from: $0) }) ?? "—"
		self.timestampLabel.accessibilityLabel = message.timestamp.map({ "Message time: " + $0.formatted(date: .abbreviated, time: .standard) }) ?? "Message time not recorded"
		self.bubble.backgroundColor = message.role == "user" ? UIColor(red: 0.13, green: 0.23, blue: 0.29, alpha: 1) : WorkshopStyle.background
		self.setNeedsLayout()
	}
	override func layoutSubviews() {
		super.layoutSubviews()
		self.bubble.frame = self.contentView.bounds.insetBy(dx: 12, dy: 6)
		let headerWidth: CGFloat = max(0, self.bubble.bounds.width - 28)
		let timestampWidth: CGFloat = min(ceil(self.timestampLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: 14)).width), headerWidth * 0.55)
		self.timestampLabel.zeroedContextualFrame = CGRect(x: self.bubble.bounds.width - 14 - timestampWidth, y: 10, width: timestampWidth, height: 14)
		self.roleLabel.zeroedContextualFrame = CGRect(x: 14, y: 10, width: max(0, headerWidth - timestampWidth - 8), height: 14)
		let imageHeight: CGFloat = (self.message.images ?? []).isEmpty ? 0 : 148
		self.images.frame = CGRect(x: 14, y: 29, width: self.bubble.bounds.width - 28, height: 140)
		self.body.frame = CGRect(x: 14, y: 29 + imageHeight, width: self.bubble.bounds.width - 28, height: self.bubble.bounds.height - 39 - imageHeight)
	}
}

#if DEBUG
import SwiftUI
#Preview("Pinned streaming chat") {
	let controller: ChatViewController = ChatViewController()
	controller.updateTranscript([ChatMessage(role: "user", text: "Create an offline game and test it in Preview."), ChatMessage(role: "assistant", text: String(repeating: "const cell = document.createElement('button');\n", count: 80)), ChatMessage(role: "tool", text: "All 10 browser checks passed.", kind: "result"), ChatMessage(role: "assistant", text: "The game is ready. The final snapshot confirms the completed board.")])
	return controller
}
#endif
