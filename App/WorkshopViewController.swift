import UIKit
import WebKit
import KHComponents

enum WorkshopStyle {
	static let background: UIColor = UIColor(red: 0.075, green: 0.095, blue: 0.12, alpha: 1)
	static let panel: UIColor = UIColor(red: 0.115, green: 0.14, blue: 0.17, alpha: 1)
	static let raised: UIColor = UIColor(red: 0.17, green: 0.205, blue: 0.24, alpha: 1)
	static let accent: UIColor = UIColor(red: 0.48, green: 0.82, blue: 0.53, alpha: 1)
	static let border: UIColor = UIColor(white: 1, alpha: 0.17)
	static func button(_ title: String) -> UIButton {
		var configuration: UIButton.Configuration = .borderedProminent()
		configuration.title = title
		configuration.baseBackgroundColor = self.raised
		configuration.baseForegroundColor = .white
		configuration.cornerStyle = .medium
		let button: UIButton = UIButton(configuration: configuration)
		button.layer.borderWidth = 1
		button.layer.borderColor = self.border.cgColor
		button.layer.cornerRadius = 8
		button.accessibilityIdentifier = "button.\(title)"
		return button
	}
	static func editor() -> UITextView {
		let view: UITextView = UITextView()
		view.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
		view.textColor = UIColor(white: 0.9, alpha: 1)
		view.backgroundColor = self.background
		view.autocorrectionType = .no
		view.autocapitalizationType = .none
		view.smartQuotesType = .no
		view.smartDashesType = .no
		view.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 14, right: 12)
		return view
	}
}

final class WorkshopViewController: UIViewController, AgentSessionDelegate, ModelStoreDelegate, KeyboardManagerObserver {
	private enum Tab: Int { case files, preview, browserLogs, console, terminal, model }
	let agent: AgentSession = AgentSession()
	let models: ModelStore = (UIApplication.shared.delegate as! AppDelegate).models
	let server: PreviewServer = PreviewServer()
	let tabs: KHSmoothTabsViewController = KHSmoothTabsViewController()
	let chat: ChatViewController = ChatViewController()
	let files: FilesViewController = FilesViewController()
	let preview: BrowserViewController = BrowserViewController()
	let browserLogs: ConsoleViewController = ConsoleViewController(source: .browser)
	let console: ConsoleViewController = ConsoleViewController()
	lazy var terminal: TerminalViewController = TerminalViewController(shell: self.agent.shell)
	let modelPanel: ModelViewController = ModelViewController()
	private var keyboardHeight: CGFloat = 0
	private var autoStarted: Bool = false
	private var debugBridge: WorkshopDebugBridge?
	private var setupConfigured: Bool = false
	private var demoStartTimer: Timer?
	private var demoMessageTimer: Timer?
	private var demoSentInitial: Bool = false
	override func loadView() { self.view = WorkshopView() }
	var _view: WorkshopView { return self.view as! WorkshopView }
	override func viewDidLoad() {
		super.viewDidLoad()
		self.agent.delegate = self
		let memory: String = BonsaiRuntime.memoryReport()
		EventLog.shared.append(memory)
		try? memory.write(to: AppPaths.diagnostics.appendingPathComponent("memory.txt"), atomically: true, encoding: .utf8)
		self.models.delegate = self
		self.modelPanel.store = self.models
		self.modelPanel.agent = self.agent
		self.chat.agent = self.agent
		self.preview.server = self.server
		if ProcessInfo.processInfo.arguments.contains("--app-xplorer") {
			let bridge: WorkshopDebugBridge = WorkshopDebugBridge(executeTool: { [weak self] call in
				guard let self, let tool: ToolInvocation = AgentPrompt.tool(in: call) else { return "Invalid tool call" }
				do { return try await self.agent.execute(tool) } catch { return error.localizedDescription }
			}, openPreview: { [weak self] path in self?.showPreview(path) }, evaluatePreview: { [weak self] script in await self?.preview.evaluateJavaScript(script) ?? "Preview unavailable" })
			self.debugBridge = bridge
			do { try bridge.install(on: self.server) } catch { EventLog.shared.append("App Xplorer: \(error.localizedDescription)") }
		}
		else { try? FileManager.default.removeItem(at: AppPaths.diagnostics.appendingPathComponent("app-xplorer.json")) }
		do { try self.server.start() } catch { EventLog.shared.append("HTTP startup failed: \(error)") }
		let controllers: [UIViewController] = [self.files, self.preview, self.browserLogs, self.console, self.terminal, self.modelPanel]
		for (index, pair) in zip(["Files", "Preview", "Browser Logs", "App Console", "Terminal", "Model"], ["folder.fill", "globe", "list.bullet.rectangle", "text.alignleft", "terminal.fill", "cpu"]).enumerated() {
			let item: KHSmoothTabItem = KHSmoothTabItem(title: pair.0, image: UIImage(systemName: pair.1), tag: index)
			item.canClose = false
			controllers[index].tabBarItem = item
		}
		self.tabs.theme = .codeEditor
		var metrics: KHSmoothTabsMetrics = KHSmoothTabsMetrics()
		metrics.preferredTabWidth = 140
		metrics.minimumTabWidth = 95
		self.tabs.metrics = metrics
		self.tabs._view.tabsBarView.newTabButtonEnabled = false
		self.tabs._view.tabsBarView.newTabButton.isHidden = true
		self.tabs.setTabViewControllers(controllers, selectedIndex: (self.models.languageReady ? Tab.files : Tab.model).rawValue, animated: false)
		for controller: UIViewController in [self.chat, self.tabs] {
			self.addChild(controller)
			self.view.addSubview(controller.view)
			controller.didMove(toParent: self)
		}
		self._view.modelButton.addTarget(self, action: #selector(self.showModel), for: .touchUpInside)
		self._view.newButton.addTarget(self, action: #selector(self.newChat), for: .touchUpInside)
		self._view.mode.addTarget(self, action: #selector(self.modeChanged), for: .valueChanged)
		self.files.onOpen = { [weak self] path in self?.showPreview(path) }
		self.modelPanel.onLoad = { [weak self] in self?.agent.load() }
		self.modelPanel.onDownload = { [weak self] in self?.models.download() }
		self.agentSessionDidChange(self.agent)
		self.modelStoreDidChange(self.models)
		UIApplication.shared.isIdleTimerDisabled = true
		let arguments: [String] = ProcessInfo.processInfo.arguments
		if let index: Int = arguments.firstIndex(of: "--mtp-mirror"), index + 1 < arguments.count, let url: URL = URL(string: arguments[index + 1]) {
			self.models.downloadMTPFromMirror(url)
		}
		else if let index: Int = arguments.firstIndex(of: "--model-mirror"), index + 1 < arguments.count, let url: URL = URL(string: arguments[index + 1]) {
			self.models.downloadFromMirror(url)
		}
		else if arguments.contains("--verify-models") { self.models.verifyInstalledAssets() }
		else {
			if arguments.contains("--download-model") { self.models.download() }
			if arguments.contains("--run-demo"), self.models.languageReady { self.startDemo() }
			else if arguments.contains("--load-model"), self.models.languageReady { self.startLoadOnly() }
		}
		if arguments.contains("--shell-test") { self.runShellTest() }
		if arguments.contains("--preview-js-test") {
			Task(operation: { await PreviewJavaScriptDiagnostics.run(agent: self.agent, browser: self.preview); self.captureUI() })
		}
		if let index: Int = arguments.firstIndex(of: "--shell-command"), index + 1 < arguments.count {
			Task(operation: {
				let result: String = await self.agent.shell.run(arguments[index + 1])
				try? result.write(to: AppPaths.diagnostics.appendingPathComponent("shell-command.txt"), atomically: true, encoding: .utf8)
				self.files.refresh()
			})
		}
		if arguments.contains("--runtimes-test") {
			Task(operation: {
				_ = await RuntimeDiagnostics.run(shell: self.agent.shell)
				self.files.refresh()
				self.showPreview("Runtime Examples/index.html")
			})
		}
		if arguments.contains("--files-test") { self.runFilesTest() }
		if arguments.contains("--chat-scroll-test") {
			Task(operation: { await ChatScrollDiagnostics.run(chat: self.chat) })
		}
		if let index: Int = arguments.firstIndex(of: "--open-file"), index + 1 < arguments.count { self.showPreview(arguments[index + 1]) }
		if arguments.contains("--show-browser-logs") { self.tabs.selectViewController(index: Tab.browserLogs.rawValue); self._view.mode.selectedSegmentIndex = 1; self.view.setNeedsLayout() }
		if arguments.contains("--capture-ui") {
			self.captureUI()
		}
		#if DEBUG
		if arguments.contains("--replay-tools") { self.replayTools() }
		#endif
		self.setupConfigured = true
		if arguments.contains("--record-demo") { self.prepareRecordedDemo() }
	}
	private func prepareRecordedDemo() {
		DemoTimeline.record("recording_session_ready")
		let trigger: URL = AppPaths.diagnostics.appendingPathComponent("demo-start")
		try? FileManager.default.removeItem(at: trigger)
		let messageTrigger: URL = AppPaths.diagnostics.appendingPathComponent("demo-message-start")
		try? FileManager.default.removeItem(at: messageTrigger)
		let stopTrigger: URL = AppPaths.diagnostics.appendingPathComponent("demo-stop")
		try? FileManager.default.removeItem(at: stopTrigger)
		self.demoMessageTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true, block: { [weak self] timer in
			Task(operation: { @MainActor [weak self] in
				DemoTimeline.respondToClockProbe()
				guard let self else { timer.invalidate(); return }
				guard self.demoSentInitial, self.agent.runtime.loaded else { return }
				if FileManager.default.fileExists(atPath: stopTrigger.path) {
					try? FileManager.default.removeItem(at: stopTrigger)
					if self.agent.busy { self.agent.stop() }
					return
				}
				guard !self.agent.busy, FileManager.default.fileExists(atPath: messageTrigger.path),
					let text: String = try? String(contentsOf: AppPaths.diagnostics.appendingPathComponent("demo-message.txt"), encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
				do { try FileManager.default.removeItem(at: messageTrigger) }
				catch { return }
				self.chat._view.input.text = text
				self.chat._view.send.sendActions(for: .touchUpInside)
			})
		})
		self.tabs.selectViewController(index: Tab.model.rawValue)
		let prompt: String = (try? String(contentsOf: AppPaths.diagnostics.appendingPathComponent("demo-prompt.txt"), encoding: .utf8)) ?? "In SimpleDemo/, create hello.py containing print('Hello from Python!') and run it with python3. Then create index.html in that folder: just a heading 'Made on iPad', a sentence 'Python ran successfully.', and minimal inline CSS with a dark navy background and a gold border around a centered card. Keep both files very simple. Open the page with preview, read browser_logs, and finish with one sentence."
		self.chat._view.input.text = prompt
		let arguments: [String] = ProcessInfo.processInfo.arguments
		if let index: Int = arguments.firstIndex(of: "--demo-image"), index + 1 < arguments.count {
			do { try self.chat.addImage(from: AppPaths.resolve(arguments[index + 1])) }
			catch { EventLog.shared.append("Demo image: \(error.localizedDescription)") }
		}
		DispatchQueue.main.async(execute: { [weak self] in
			self?.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
		})
		self.demoStartTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true, block: { [weak self] timer in
			Task(operation: { @MainActor [weak self] in
				guard FileManager.default.fileExists(atPath: trigger.path), let self else { return }
				timer.invalidate()
				self.demoStartTimer = nil
				self.agent.load(completion: { [weak self] in
					guard let self else { return }
					self.tabs.selectViewController(index: Tab.files.rawValue)
					DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: { [weak self] in
						self?.chat._view.send.sendActions(for: .touchUpInside)
						self?.demoSentInitial = true
					})
				})
			})
		})
	}
	override func viewWillAppear(_ animated: Bool) {
		super.viewWillAppear(animated)
		KeyboardManager.shared.addObserver(self)
		self.keyboardHeight = KeyboardManager.shared.keyboardBottomOffset
	}
	func keyboardManager(_ manager: KeyboardManager, animateKeyboardHeight keyboardBottomOffset: CGFloat) {
		self.keyboardHeight = keyboardBottomOffset
		self.view.setNeedsLayout()
	}
	override func viewDidLayoutSubviews() {
		super.viewDidLayoutSubviews()
		let top: CGFloat = self.view.safeAreaInsets.top + 58
		let height: CGFloat = max(0, self.view.bounds.height - top - max(self.view.safeAreaInsets.bottom, self.keyboardHeight))
		let narrow: Bool = self.view.bounds.width < 700
		let chatWidth: CGFloat = narrow ? self.view.bounds.width : min(440, max(310, self.view.bounds.width * 0.36))
		self.chat.view.frame = CGRect(x: 0, y: top, width: chatWidth, height: height)
		self.tabs.view.frame = CGRect(x: narrow ? 0 : chatWidth + 1, y: top, width: self.view.bounds.width - (narrow ? 0 : chatWidth + 1), height: height)
		self.chat.view.isHidden = narrow && self._view.mode.selectedSegmentIndex == 1
		self.tabs.view.isHidden = narrow && self._view.mode.selectedSegmentIndex == 0
		self._view.mode.isHidden = !narrow
		self._view.titleLabel.isHidden = narrow
	}
	@objc private func showModel() { self.tabs.selectViewController(index: Tab.model.rawValue); self._view.mode.selectedSegmentIndex = 1; self.view.setNeedsLayout() }
	@objc private func newChat() { self.agent.reset() }
	@objc private func modeChanged() { self.view.setNeedsLayout() }
	func agentSessionDidChange(_ session: AgentSession) {
		self.chat.refresh()
		self.modelPanel.refresh()
		self.files.refresh()
		self._view.subtitle.text = session.status
		if !session.busy && session.runtime.loaded { self.captureUI() }
	}
	func agentSession(_ session: AgentSession, preview path: String) { self.showPreview(path) }
	func agentSession(_ session: AgentSession, evaluatePreviewJavaScript script: String) async -> String { return await self.preview.evaluateJavaScript(script) }
	func agentSessionSnapshotPreview(_ session: AgentSession) async throws -> ChatImage {
		self.tabs.selectViewController(index: Tab.preview.rawValue)
		self._view.mode.selectedSegmentIndex = 1
		self.view.setNeedsLayout()
		self.view.layoutIfNeeded()
		self.tabs.view.layoutIfNeeded()
		try await Task.sleep(nanoseconds: 150_000_000)
		let image: UIImage = try await self.preview.captureSnapshot()
		return try ChatImageStore.save(image, name: "Preview snapshot")
	}
	func showPreview(_ path: String) {
		self.preview.open(path)
		self.tabs.selectViewController(index: Tab.preview.rawValue)
		self._view.mode.selectedSegmentIndex = 1
		self.view.setNeedsLayout()
		self.captureUI()
	}
	func modelStoreDidChange(_ store: ModelStore) {
		self.modelPanel.refresh()
		if self.setupConfigured && store.languageReady && !store.downloading && ProcessInfo.processInfo.arguments.contains("--run-demo") { self.startDemo() }
		else if self.setupConfigured && store.languageReady && !store.downloading && ProcessInfo.processInfo.arguments.contains("--load-model") { self.startLoadOnly() }
	}
	private func startLoadOnly() {
		guard !self.autoStarted else { return }
		self.autoStarted = true
		self.agent.load(completion: { [weak self] in
			let verify: (() -> Void)? = ProcessInfo.processInfo.arguments.contains("--verify-game") ? { [weak self] in
				self?.agent.send("The game file index.html has already been written successfully. Continue by opening index.html with preview and checking browser_logs. Do not rewrite files. Give a concise final summary.")
			} : nil
			let smoke: (() -> Void)? = (ProcessInfo.processInfo.arguments.contains("--agent-smoke") || ProcessInfo.processInfo.arguments.contains("--agent-python-smoke")) ? { [weak self] in self?.agent.runAgentSmoke(completion: verify) } : verify
			if ProcessInfo.processInfo.arguments.contains("--benchmark") { self?.agent.runSpeedBenchmark() }
			else if ProcessInfo.processInfo.arguments.contains("--cache-test") { self?.agent.runCacheSmoke(completion: smoke) }
			else { smoke?() }
		})
	}
	private func captureUI() {
		guard ProcessInfo.processInfo.arguments.contains("--capture-ui") else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: { [weak self] in
			guard let window: UIWindow = self?.view.window else { return }
			let renderer: UIGraphicsImageRenderer = UIGraphicsImageRenderer(bounds: window.bounds)
			let image: UIImage = renderer.image(actions: { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) })
			try? image.pngData()?.write(to: AppPaths.diagnostics.appendingPathComponent("workshop-screen.png"), options: .atomic)
		})
	}
	private func startDemo() {
		guard !self.autoStarted else { return }
		self.autoStarted = true
		self.agent.load(completion: { [weak self] in
			self?.agent.send("Create a complete offline playable tic-tac-toe game in index.html with attractive styling, a reset button, and no external dependencies. Write the file using bash, then open it with preview and check browser_logs.")
		})
	}
	private func runShellTest() {
		Task(operation: {
			let result: String = await self.agent.shell.run("mkdir -p smoke; printf 'hello\\n' > smoke/test.txt; cat smoke/test.txt; node -e 'console.log(6 * 7)'; cat /etc/passwd; ls /Users")
			try? result.write(to: AppPaths.diagnostics.appendingPathComponent("shell-test.txt"), atomically: true, encoding: .utf8)
		})
	}
	private func runFilesTest() {
		Task(operation: {
			let relative: String = "Path With Spaces/Nested Folder/hello world.html"
			let result: String = await self.agent.shell.run("mkdir -p 'Path With Spaces/Nested Folder'; printf '<h1>Path test OK</h1>' > 'Path With Spaces/Nested Folder/hello world.html'")
			self.files.refresh()
			guard let table: UITableView = self.files.view.subviews.compactMap({ $0 as? UITableView }).first else { return }
			let editor: UITextView? = self.files.view.subviews.compactMap({ $0 as? UITextView }).first
			let initialText: String = editor?.text ?? ""
			let findRow: (String, Bool) -> Int? = { path, directory in
				(0..<self.files.tableView(table, numberOfRowsInSection: 0)).first(where: { index in
					self.files.tableView(table, cellForRowAt: IndexPath(row: index, section: 0)).accessibilityIdentifier == "workspace.\(directory ? "folder" : "file").\(path)"
				})
			}
			for folder: String in ["Path With Spaces", "Path With Spaces/Nested Folder"] {
				guard let row: Int = findRow(folder, true) else { return }
				self.files.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
			}
			let foldersPreservedEditor: Bool = editor?.text == initialText
			guard let row: Int = findRow(relative, false) else { return }
			let depth: Int = self.files.tableView(table, cellForRowAt: IndexPath(row: row, section: 0)).indentationLevel
			self.files.tableView(table, didSelectRowAt: IndexPath(row: row, section: 0))
			guard let rootRow: Int = findRow("Path With Spaces", true) else { return }
			self.files.tableView(table, didSelectRowAt: IndexPath(row: rootRow, section: 0))
			let collapsed: Bool = findRow(relative, false) == nil
			self.files.tableView(table, didSelectRowAt: IndexPath(row: rootRow, section: 0))
			self.files.refresh()
			let restored: Bool = findRow(relative, false) != nil
			let report: [String: Any] = ["selected": relative, "editor": editor?.text ?? "", "shell": result, "folderTapsPreservedEditor": foldersPreservedEditor, "collapsedHidesChildren": collapsed, "expansionSurvivesRefresh": restored, "depth": depth, "passed": foldersPreservedEditor && collapsed && restored && depth == 2 && editor?.text == "<h1>Path test OK</h1>"]
			try? JSONSerialization.data(withJSONObject: report, options: .prettyPrinted).write(to: AppPaths.diagnostics.appendingPathComponent("files-path-test.json"), options: .atomic)
			self.files.view.subviews.compactMap({ $0 as? UIButton }).first(where: { $0.accessibilityIdentifier == "button.Preview" })?.sendActions(for: .touchUpInside)
			try? await Task.sleep(nanoseconds: 2_000_000_000)
			if let status: Data = try? Data(contentsOf: AppPaths.diagnostics.appendingPathComponent("browser-status.json")) { try? status.write(to: AppPaths.diagnostics.appendingPathComponent("files-path-browser-status.json")) }
			self.tabs.selectViewController(index: Tab.files.rawValue)
			self.captureUI()
		})
	}
	#if DEBUG
	private func replayTools() {
		Task(operation: {
			guard let text: String = try? String(contentsOf: AppPaths.diagnostics.appendingPathComponent("tool-replay.txt"), encoding: .utf8) else { return }
			for tool: ToolInvocation in AgentPrompt.tools(in: text) {
				if tool.name == "bash" {
					let result: String = await self.agent.shell.run(tool.value)
					try? result.write(to: AppPaths.diagnostics.appendingPathComponent("tool-replay-result.txt"), atomically: true, encoding: .utf8)
				}
				else if tool.name == "preview" { self.showPreview(tool.value) }
			}
			self.files.refresh()
		})
	}
	#endif
}

final class WorkshopView: UIView {
	let titleLabel: UILabel = UILabel()
	let subtitle: UILabel = UILabel()
	let modelButton: UIButton = WorkshopStyle.button("Model")
	let newButton: UIButton = WorkshopStyle.button("New chat")
	let mode: UISegmentedControl = UISegmentedControl(items: ["Chat", "Workspace"])
	private let gradient: CAGradientLayer = CAGradientLayer()
	override init(frame: CGRect) {
		super.init(frame: frame)
		self.backgroundColor = WorkshopStyle.panel
		self.gradient.colors = [WorkshopStyle.raised.cgColor, WorkshopStyle.panel.cgColor]
		self.layer.addSublayer(self.gradient)
		self.titleLabel.text = "🌳  BONSAI WORKSHOP"
		self.titleLabel.font = .systemFont(ofSize: 17, weight: .bold)
		self.titleLabel.textColor = .white
		self.titleLabel.accessibilityIdentifier = "workshop.title"
		self.subtitle.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
		self.subtitle.textColor = WorkshopStyle.accent
		self.subtitle.accessibilityIdentifier = "workshop.status"
		self.mode.selectedSegmentIndex = 0
		for view: UIView in [self.titleLabel, self.subtitle, self.modelButton, self.newButton, self.mode] { self.addSubview(view) }
	}
	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
	override func layoutSubviews() {
		super.layoutSubviews()
		let y: CGFloat = self.safeAreaInsets.top
		self.gradient.frame = CGRect(x: 0, y: 0, width: self.bounds.width, height: y + 58)
		self.titleLabel.frame = CGRect(x: 16, y: y + 6, width: max(100, self.bounds.width - 240), height: 23)
		self.subtitle.frame = CGRect(x: 16, y: y + 32, width: self.bounds.width - 32, height: 16)
		self.modelButton.frame = CGRect(x: self.bounds.width - 88, y: y + 5, width: 76, height: 30)
		self.newButton.frame = CGRect(x: self.bounds.width - 196, y: y + 5, width: 98, height: 30)
		self.mode.frame = CGRect(x: 16, y: y + 3, width: min(230, self.bounds.width - 215), height: 30)
		self.titleLabel.isHidden = self.bounds.width < 700
	}
}

#if DEBUG
import SwiftUI
#Preview("Workshop") { WorkshopViewController() }
#endif
