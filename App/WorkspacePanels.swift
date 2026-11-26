import UIKit
import KHComponents

final class FilesViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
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
		self.openButton.addTarget(self, action: #selector(self.open), for: .touchUpInside)
		self.refreshButton.addTarget(self, action: #selector(self.refreshPressed), for: .touchUpInside)
		for view: UIView in [self.table, self.editor, self.pathLabel, self.saveButton, self.openButton, self.refreshButton] { self.view.addSubview(view) }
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
		if let selected: String = self.selected, let row: Int = self.rows.firstIndex(where: { $0.path == selected && !$0.isDirectory }) {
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
	@objc private func refreshPressed() { self.refresh() }
	@objc private func save() {
		guard self.saveButton.isEnabled, let selected: String = self.selected else { return }
		do {
			let url: URL = try AppPaths.resolve(selected)
			guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false else { return }
			try self.editor.text.write(to: url, atomically: true, encoding: .utf8)
			self.pathLabel.text = "Saved · \(selected)"
		}
		catch { self.pathLabel.text = error.localizedDescription }
	}
	@objc private func open() {
		guard self.openButton.isEnabled, let selected: String = self.selected, let url: URL = try? AppPaths.resolve(selected), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false else { return }
		self.onOpen?(selected)
	}
	func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { return self.rows.count }
	func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
		let cell: UITableViewCell = tableView.dequeueReusableCell(withIdentifier: "file", for: indexPath)
		let row: Row = self.rows[indexPath.row]
		var configuration: UIListContentConfiguration = cell.defaultContentConfiguration()
		configuration.text = row.name
		configuration.textProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
		configuration.textProperties.numberOfLines = 2
		configuration.image = UIImage(systemName: row.isDirectory ? (self.expandedPaths.contains(row.path) ? "folder" : "folder.fill") : "doc.text")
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
		guard self.rows.indices.contains(indexPath.row) else { return }
		let row: Row = self.rows[indexPath.row]
		if row.isDirectory {
			if self.expandedPaths.contains(row.path) { self.expandedPaths.remove(row.path) }
			else { self.expandedPaths.insert(row.path) }
			tableView.deselectRow(at: indexPath, animated: false)
			self.refresh()
			return
		}
		let path: String = row.path
		self.selected = path
		self.saveButton.isEnabled = false
		self.openButton.isEnabled = true
		self.editor.isEditable = false
		self.pathLabel.text = path
		do {
			let url: URL = try AppPaths.resolve(path)
			guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == false else { self.selected = nil; self.openButton.isEnabled = false; self.refresh(); return }
			guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 < 2_000_000 else { self.editor.text = "File is too large for this editor. Use the terminal."; return }
			self.editor.text = try String(contentsOf: url, encoding: .utf8)
			self.saveButton.isEnabled = true
			self.editor.isEditable = true
		}
		catch { self.editor.text = "Cannot display as UTF-8 text.\n\(error.localizedDescription)" }
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width: CGFloat = self.view.bounds.width
		let sidebar: CGFloat = min(220, width * 0.34)
		self.pathLabel.frame = CGRect(x: 12, y: 8, width: width - 24, height: 23)
		self.refreshButton.frame = CGRect(x: 8, y: 37, width: 96, height: 32)
		self.saveButton.frame = CGRect(x: width - 176, y: 37, width: 70, height: 32)
		self.openButton.frame = CGRect(x: width - 98, y: 37, width: 90, height: 32)
		self.table.frame = CGRect(x: 0, y: 78, width: sidebar, height: max(0, self.view.bounds.height - 78))
		self.editor.frame = CGRect(x: sidebar + 1, y: 78, width: width - sidebar - 1, height: max(0, self.view.bounds.height - 78))
	}
}

final class ConsoleViewController: UIViewController {
	enum Source { case application, browser }
	private let source: Source
	private let textView: UITextView = WorkshopStyle.editor()
	private var timer: Timer?
	init(source: Source = .application) { self.source = source; super.init(nibName: nil, bundle: nil) }
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	override func loadView() {
		self.view = self.textView
		self.textView.isEditable = false
		self.textView.accessibilityLabel = self.source == .browser ? "Browser logs" : "Application console"
	}
	override func viewDidAppear(_ animated: Bool) {
		super.viewDidAppear(animated)
		self.update()
		self.timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true, block: { [weak self] _ in self?.update() })
	}
	override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); self.timer?.invalidate(); self.timer = nil }
	private func update() {
		let text: String
		switch self.source {
		case .browser:
			let logs: String = EventLog.shared.browserText()
			text = logs.isEmpty ? "Browser console messages, JavaScript errors, and Preview HTTP requests will appear here." : logs
		case .application:
			let runtime: String = (try? String(contentsOf: AppPaths.diagnostics.appendingPathComponent("runtime.log"), encoding: .utf8)) ?? ""
			text = EventLog.shared.text() + "\n\n── INFERENCE RUNTIME ──\n" + String(runtime.suffix(24000))
		}
		guard self.textView.text != text else { return }
		let followTail: Bool = self.textView.contentOffset.y + self.textView.bounds.height >= self.textView.contentSize.height - 40
		self.textView.text = text
		if followTail { self.textView.scrollRangeToVisible(NSRange(location: (text as NSString).length, length: 0)) }
	}
}

final class TerminalViewController: UIViewController {
	private let shell: WorkspaceShell
	private let output: UITextView = WorkshopStyle.editor()
	private let input: UITextView = WorkshopStyle.editor()
	private let runButton: UIButton = WorkshopStyle.button("Run")
	private let stopButton: UIButton = WorkshopStyle.button("Stop")
	private var task: Task<Void, Never>?
	init(shell: WorkspaceShell) { self.shell = shell; super.init(nibName: nil, bundle: nil) }
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	override func viewDidLoad() {
		super.viewDidLoad()
		self.view.backgroundColor = WorkshopStyle.panel
		self.output.isEditable = false
		self.output.text = "On-device workshop · /workspace → Documents/Workspace\nSwiftBash + JavaScriptCore node + SwiftScript swift\nLinux ARM64: python3, lua, go, gcc, tcc, make\nUse linux -c 'command' for a Linux shell. Offline packages included.\n\n"
		self.input.text = "ls -la"
		self.input.layer.borderColor = WorkshopStyle.border.cgColor
		self.input.layer.borderWidth = 1
		self.input.accessibilityLabel = "Shell command"
		self.runButton.addTarget(self, action: #selector(self.run), for: .touchUpInside)
		self.stopButton.addTarget(self, action: #selector(self.stop), for: .touchUpInside)
		for view: UIView in [self.output, self.input, self.runButton, self.stopButton] { self.view.addSubview(view) }
	}
	@objc private func run() {
		guard self.task == nil else { return }
		let command: String = self.input.text
		self.output.text += "$ \(command)\n"
		self.runButton.isEnabled = false
		self.task = Task(operation: {
			let result: String = await self.shell.run(command)
			self.output.text += result + "\n"
			self.output.scrollRangeToVisible(NSRange(location: self.output.text.utf16.count, length: 0))
			self.runButton.isEnabled = true
			self.task = nil
		})
	}
	@objc private func stop() { self.task?.cancel() }
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width: CGFloat = self.view.bounds.width
		let height: CGFloat = self.view.bounds.height
		self.output.frame = CGRect(x: 0, y: 0, width: width, height: max(0, height - 150))
		self.input.frame = CGRect(x: 10, y: max(0, height - 140), width: width - 110, height: 130)
		self.runButton.frame = CGRect(x: width - 90, y: max(0, height - 136), width: 80, height: 38)
		self.stopButton.frame = CGRect(x: width - 90, y: max(0, height - 88), width: 80, height: 38)
	}
}

final class ModelViewController: UIViewController {
	weak var store: ModelStore?
	weak var agent: AgentSession?
	var onLoad: (() -> Void)?
	var onDownload: (() -> Void)?
	private let titleLabel: UILabel = UILabel()
	private let detail: UILabel = UILabel()
	private let progress: UIProgressView = UIProgressView(progressViewStyle: .default)
	private let download: UIButton = WorkshopStyle.button("Download models")
	private let load: UIButton = WorkshopStyle.button("Load model")
	private let mirror: UIButton = WorkshopStyle.button("Download from Mac…")
	private let thinking: UISwitch = UISwitch()
	private let thinkLabel: UILabel = UILabel()
	private let speculation: UISwitch = UISwitch()
	private let speculationLabel: UILabel = UILabel()
	private let scrollView: UIScrollView = UIScrollView()
	override func viewDidLoad() {
		super.viewDidLoad()
		self.view.backgroundColor = WorkshopStyle.background
		self.view.addSubview(self.scrollView)
		self.titleLabel.text = "Ternary Bonsai 2.5 · 27B"
		self.titleLabel.font = .systemFont(ofSize: 24, weight: .bold)
		self.titleLabel.textColor = .white
		self.titleLabel.numberOfLines = 2
		self.detail.numberOfLines = 0
		self.detail.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
		self.detail.textColor = .secondaryLabel
		self.progress.progressTintColor = WorkshopStyle.accent
		self.thinkLabel.text = "Reasoning · medium effort\nOff gives faster direct answers"
		self.thinkLabel.numberOfLines = 2
		self.thinkLabel.font = .systemFont(ofSize: 14)
		self.thinkLabel.textColor = .white
		self.speculationLabel.numberOfLines = 0
		self.speculationLabel.font = .systemFont(ofSize: 14)
		self.speculationLabel.textColor = .white
		self.speculation.accessibilityLabel = "MTP speculative decoding"
		self.download.addTarget(self, action: #selector(self.downloadPressed), for: .touchUpInside)
		self.load.addTarget(self, action: #selector(self.loadPressed), for: .touchUpInside)
		self.mirror.addTarget(self, action: #selector(self.mirrorPressed), for: .touchUpInside)
		self.thinking.addTarget(self, action: #selector(self.thinkingChanged), for: .valueChanged)
		self.speculation.addTarget(self, action: #selector(self.speculationChanged), for: .valueChanged)
		for view: UIView in [self.titleLabel, self.detail, self.progress, self.download, self.load, self.mirror, self.thinking, self.thinkLabel, self.speculation, self.speculationLabel] { self.scrollView.addSubview(view) }
		self.refresh()
	}
	func refresh() {
		guard self.isViewLoaded, let store: ModelStore = self.store else { return }
		self.detail.text = "AtomicChat Uncensored · PTQ1_0 · 5.99 GB\n\(ModelAsset.optimizedReady ? "Faster PQ2 Metal packing · 7.25 GB ✓" : "First load prepares faster Metal packing (7.25 GB extra).")\nPrismML Q8 vision projector · 629 MB\nPrism llama.cpp · 03ec600 · Metal\n\n\(store.status)\n\nLanguage: \(store.languageReady ? "on device ✓" : "not downloaded")\nVision: \(store.visionReady ? "image inputs ready ✓" : "download projector for images")\n\n\(BonsaiRuntime.memoryReport())\n\n\(self.agent?.status ?? "")"
		self.progress.progress = Float(store.progress)
		self.download.setTitle(store.downloading ? "Pause download" : "Download models", for: .normal)
		self.load.isEnabled = store.languageReady && !(self.agent?.busy ?? true)
		self.load.setTitle(self.agent?.runtime.loaded == true ? "Reload model" : "Load model", for: .normal)
		self.speculation.isOn = UserDefaults.standard.bool(forKey: "preferMTP")
		self.speculation.isEnabled = ModelAsset.mtpReady && !(self.agent?.busy ?? true)
		self.speculationLabel.text = ModelAsset.mtpReady ? "MTP speculative decoding\nReload the model to apply" : "MTP prediction head not installed\nAvailable from the Mac mirror"
		self.view.setNeedsLayout()
	}
	@objc private func downloadPressed() { if self.store?.downloading == true { self.store?.pause() } else { self.onDownload?() } }
	@objc private func loadPressed() { self.onLoad?() }
	@objc private func mirrorPressed() {
		let alert: UIAlertController = UIAlertController(title: "Download from your Mac", message: "Run Scripts/serve-models.py on your Mac, then enter its local HTTP address. Models are verified against their pinned SHA-256 hashes. The optional MTP build must first be prepared on the Mac.", preferredStyle: .alert)
		alert.addTextField(configurationHandler: { field in
			field.text = self.store?.mirrorURL?.absoluteString ?? "http://your-mac.local:8766/"
			field.keyboardType = .URL
			field.autocapitalizationType = .none
			field.autocorrectionType = .no
		})
		alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
		alert.addAction(UIAlertAction(title: "Download", style: .default, handler: { [weak self, weak alert] _ in
			guard let text: String = alert?.textFields?.first?.text, let url: URL = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else { return }
			self?.store?.downloadFromMirror(url)
		}))
		alert.addAction(UIAlertAction(title: "Download MTP build", style: .default, handler: { [weak self, weak alert] _ in
			guard let text: String = alert?.textFields?.first?.text, let url: URL = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else { return }
			self?.store?.downloadMTPFromMirror(url)
		}))
		self.present(alert, animated: true)
	}
	@objc private func thinkingChanged() { self.agent?.thinking = self.thinking.isOn }
	@objc private func speculationChanged() {
		UserDefaults.standard.set(self.speculation.isOn, forKey: "preferMTP")
		self.refresh()
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let width: CGFloat = self.view.bounds.width - 40
		self.scrollView.frame = self.view.bounds
		self.titleLabel.frame = CGRect(x: 20, y: 24, width: width, height: 62)
		let detailHeight: CGFloat = self.detail.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
		self.detail.frame = CGRect(x: 20, y: 100, width: width, height: detailHeight)
		let controlsY: CGFloat = self.detail.frame.maxY + 28
		self.progress.frame = CGRect(x: 20, y: controlsY, width: width, height: 8)
		self.download.frame = CGRect(x: 20, y: controlsY + 25, width: min(220, width * 0.56), height: 42)
		self.load.frame = CGRect(x: min(250, width * 0.56 + 30), y: controlsY + 25, width: min(160, width * 0.40), height: 42)
		self.mirror.frame = CGRect(x: 20, y: controlsY + 80, width: min(300, width), height: 42)
		self.thinking.frame = CGRect(x: 20, y: controlsY + 150, width: 52, height: 32)
		self.thinkLabel.frame = CGRect(x: 86, y: controlsY + 145, width: width - 66, height: 44)
		self.speculation.zeroedContextualFrame = CGRect(x: 20, y: controlsY + 210, width: self.speculation.intrinsicContentSize.width, height: self.speculation.intrinsicContentSize.height)
		let labelHeight: CGFloat = self.speculationLabel.sizeThatFits(CGSize(width: width - 66, height: .greatestFiniteMagnitude)).height
		self.speculationLabel.zeroedContextualFrame = CGRect(x: 86, y: controlsY + 205, width: width - 66, height: max(44, labelHeight))
		self.scrollView.contentSize = CGSize(width: self.view.bounds.width, height: self.speculationLabel.frame.maxY + 30)
	}
}

#if DEBUG
import SwiftUI
#Preview("Files") { FilesViewController() }
#Preview("Console") { ConsoleViewController() }
#Preview("Terminal") { TerminalViewController(shell: WorkspaceShell()) }
#Preview("Model") { ModelViewController() }
#endif
