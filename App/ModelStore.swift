import Foundation
import CryptoKit

struct ModelAsset {
	let name: String
	let repository: String
	let revision: String
	let bytes: Int64
	let sha256: String
	var url: URL { return URL(string: "https://huggingface.co/\(self.repository)/resolve/\(self.revision)/\(self.name)")! }
	var localURL: URL { return AppPaths.models.appendingPathComponent(self.name) }
	static let language: ModelAsset = ModelAsset(name: "Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf", repository: "AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF", revision: "500fdfc33ca0baaa2e59230b8d20a9062ab188fa", bytes: 5993834848, sha256: "f6b5f856c3981ff5ba1db1ce13cdf1ca85f2f701d26ce287e03983b659b681b4")
	static let vision: ModelAsset = ModelAsset(name: "Ternary-Bonsai-2.5-27B-mmproj-Q8_0.gguf", repository: "prism-ml/Ternary-Bonsai-2.5-27B-GGUF", revision: "28a7093cc25bc151cc2b284c5570f12ce343fdcf", bytes: 629246976, sha256: "6807ede61d570bb86ba34b756a0fa109edc33668604de867c6ea6d8f1d631903")
	static var optimizedURL: URL { AppPaths.models.appendingPathComponent("Ternary-Bonsai-2.5-27B-Uncensored-PQ2_0.gguf") }
	static let optimizedSHA256: String = "ffcdbf8f3e13c9138831f0a6adef5c75b4edfd3fee003b46674f0a38268eb0c4"
	static var optimizedReady: Bool { (try? self.optimizedURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 7253354848 }
	// Locally assembled from the exact target plus the compatible base-model draft head.
	// This experimental asset is served by the Mac mirror; it is not an upstream published checkpoint.
	static let mtp: ModelAsset = ModelAsset(name: "Ternary-Bonsai-2.5-27B-Uncensored-PQ2_0-mtp.gguf", repository: "", revision: "", bytes: 7492338944, sha256: "959c83c8437be459a69fb1b39d48c35312f134efc2d063b361a68857178a5fd0")
	static var mtpReady: Bool { (try? self.mtp.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(self.mtp.bytes) }
	static var all: [ModelAsset] { [.language, .vision, .mtp] }
}

protocol ModelStoreDelegate: AnyObject {
	func modelStoreDidChange(_ store: ModelStore)
}

final class ModelStore: NSObject, URLSessionDownloadDelegate {
	weak var delegate: ModelStoreDelegate?
	var backgroundCompletion: (() -> Void)?
	private(set) var status: String = "Download the 5.99 GB language model and 629 MB vision projector."
	private(set) var progress: Double = 0
	private(set) var downloading: Bool = false
	private var current: ModelAsset?
	private var task: URLSessionDownloadTask?
	private var lastSavedPercent: Int = -1
	var mirrorURL: URL?
	private var forcedAssets: Set<String> = []
	func downloadFromMirror(_ url: URL) {
		self.mirrorURL = url
		self.forcedAssets = Set([ModelAsset.language.name, ModelAsset.vision.name])
		self.downloading = true
		self.changed("Connecting to model mirror on your Mac…")
		self.session.getAllTasks(completionHandler: { tasks in
			for task: URLSessionTask in tasks { task.cancel() }
			DispatchQueue.main.async(execute: { self.next() })
		})
	}
	func downloadMTPFromMirror(_ url: URL) {
		self.mirrorURL = url
		self.forcedAssets = Set([ModelAsset.mtp.name])
		self.downloading = true
		self.changed("Downloading the experimental MTP model from your Mac…")
		self.session.getAllTasks(completionHandler: { tasks in
			for task: URLSessionTask in tasks { task.cancel() }
			DispatchQueue.main.async(execute: { self.next() })
		})
	}
	func verifyInstalledAssets() {
		self.downloading = true
		self.changed("Verifying local model files on this iPad…")
		DispatchQueue.global(qos: .userInitiated).async(execute: {
			do {
				for asset: ModelAsset in [ModelAsset.language, .vision] {
					let hash: String = try Self.hashFile(asset.localURL)
					guard hash == asset.sha256 else { throw NSError(domain: "Models", code: 1, userInfo: [NSLocalizedDescriptionKey: "Checksum mismatch: \(asset.name)"]) }
					EventLog.shared.append("SHA-256 verified on iPad: \(asset.name) \(hash)")
				}
				if ModelAsset.optimizedReady {
					let hash: String = try Self.hashFile(ModelAsset.optimizedURL)
					guard hash == ModelAsset.optimizedSHA256 else { throw NSError(domain: "Models", code: 4, userInfo: [NSLocalizedDescriptionKey: "Optimized model checksum mismatch."]) }
					EventLog.shared.append("SHA-256 verified on iPad: \(ModelAsset.optimizedURL.lastPathComponent) \(hash)")
				}
				self.session.getAllTasks(completionHandler: { tasks in
					for task: URLSessionTask in tasks { task.cancel() }
					DispatchQueue.main.async(execute: { self.next() })
				})
			}
			catch { DispatchQueue.main.async(execute: { self.downloading = false; self.changed(error.localizedDescription) }) }
		})
	}
	static func hashFile(_ url: URL) throws -> String {
		let handle: FileHandle = try FileHandle(forReadingFrom: url)
		defer { try? handle.close() }
		var hash: SHA256 = SHA256()
		while let data: Data = try handle.read(upToCount: 8 * 1024 * 1024), !data.isEmpty { hash.update(data: data) }
		return hash.finalize().map({ String(format: "%02x", $0) }).joined()
	}
	// Called on the inference queue before model allocation, with bounded conversion memory.
	static func prepareLanguage(progress: @escaping (Double) -> Void) throws -> URL {
		if ProcessInfo.processInfo.arguments.contains("--original-model") { return ModelAsset.language.localURL }
		let arguments: [String] = ProcessInfo.processInfo.arguments
		if arguments.contains("--enable-mtp") { UserDefaults.standard.set(true, forKey: "preferMTP") }
		if arguments.contains("--disable-mtp") { UserDefaults.standard.set(false, forKey: "preferMTP") }
		if ModelAsset.mtpReady && (arguments.contains("--mtp") || UserDefaults.standard.bool(forKey: "preferMTP")) && !arguments.contains("--no-mtp") { return ModelAsset.mtp.localURL }
		if ModelAsset.optimizedReady { return ModelAsset.optimizedURL }
		let free: Int64 = (try? AppPaths.models.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
		guard free > 7_600_000_000 else {
			EventLog.shared.append("Using compact PTQ1 model: Metal optimization needs 7.6 GB of free storage.")
			return ModelAsset.language.localURL
		}
		guard try self.hashFile(ModelAsset.language.localURL) == ModelAsset.language.sha256 else {
			throw NSError(domain: "Models", code: 1, userInfo: [NSLocalizedDescriptionKey: "Original model checksum mismatch. Download the model again."])
		}
		let temporary: URL = ModelAsset.optimizedURL.appendingPathExtension("repacking")
		defer { try? FileManager.default.removeItem(at: temporary) }
		var error: NSError?
		guard BonsaiRuntime.repackModel(ModelAsset.language.localURL.path, output: temporary.path, progress: progress, error: &error) else {
			throw error ?? NSError(domain: "Models", code: 2)
		}
		guard (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 7253354848 else {
			throw NSError(domain: "Models", code: 3, userInfo: [NSLocalizedDescriptionKey: "Optimized model has an unexpected size."])
		}
		let optimizedHash: String = try self.hashFile(temporary)
		guard optimizedHash == ModelAsset.optimizedSHA256 else {
			throw NSError(domain: "Models", code: 4, userInfo: [NSLocalizedDescriptionKey: "Optimized model checksum mismatch."])
		}
		if FileManager.default.fileExists(atPath: ModelAsset.optimizedURL.path) { try FileManager.default.removeItem(at: ModelAsset.optimizedURL) }
		try FileManager.default.moveItem(at: temporary, to: ModelAsset.optimizedURL)
		EventLog.shared.append("Prepared lossless PQ2 Metal packing on this device. SHA-256 \(optimizedHash). Original uncensored model retained.")
		return ModelAsset.optimizedURL
	}
	private lazy var session: URLSession = URLSession(configuration: {
		let config: URLSessionConfiguration = .background(withIdentifier: "me.ikyle.BonsaiPad.models")
		config.isDiscretionary = false
		config.sessionSendsLaunchEvents = true
		config.timeoutIntervalForResource = 86400
		return config
	}(), delegate: self, delegateQueue: nil)
	var languageReady: Bool { return self.exists(.language) }
	var visionReady: Bool { return self.exists(.vision) }
	override init() {
		super.init()
		self.session.getAllTasks(completionHandler: { tasks in
			guard let task: URLSessionDownloadTask = tasks.first as? URLSessionDownloadTask else { return }
			DispatchQueue.main.async(execute: {
				self.task = task
				self.current = ModelAsset.all.first(where: { $0.name == (task.taskDescription ?? task.originalRequest?.url?.lastPathComponent) })
				self.downloading = true
				self.changed("Restored background model download…")
			})
		})
	}
	private func exists(_ asset: ModelAsset) -> Bool {
		return (try? asset.localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(asset.bytes)
	}
	func download() {
		guard !self.downloading else { return }
		self.downloading = true
		_ = self.session
		self.session.getAllTasks(completionHandler: { tasks in
			DispatchQueue.main.async(execute: {
				if let task: URLSessionDownloadTask = tasks.first as? URLSessionDownloadTask {
					self.task = task
					self.current = ModelAsset.all.first(where: { $0.name == (task.taskDescription ?? task.originalRequest?.url?.lastPathComponent) })
					self.downloading = true
					task.resume()
					self.changed("Resuming download…")
				}
				else { self.next() }
			})
		})
	}
	private func next() {
		guard let asset: ModelAsset = ModelAsset.all.first(where: { self.forcedAssets.contains($0.name) }) ?? [ModelAsset.language, .vision].first(where: { !self.exists($0) }) else {
			self.downloading = false
			self.current = nil
			self.progress = 1
			self.changed("Both models are on this iPad. Ready for offline use.")
			return
		}
		self.downloading = true
		if asset.name == ModelAsset.mtp.name && self.mirrorURL == nil {
			self.downloading = false
			self.changed("The experimental MTP model must be installed from the Mac mirror.")
			return
		}
		self.current = asset
		let resumeURL: URL = AppPaths.models.appendingPathComponent(asset.name + ".resume")
		if self.mirrorURL == nil, let data: Data = try? Data(contentsOf: resumeURL) { self.task = self.session.downloadTask(withResumeData: data) }
		else { self.task = self.session.downloadTask(with: self.mirrorURL?.appendingPathComponent(asset.name) ?? asset.url) }
		self.task?.taskDescription = asset.name
		self.task?.resume()
		self.changed("Downloading \(asset.name)…")
	}
	func pause() {
		let asset: ModelAsset? = self.current
		self.task?.cancel(byProducingResumeData: { data in
			if let data: Data = data, let asset: ModelAsset = asset { try? data.write(to: AppPaths.models.appendingPathComponent(asset.name + ".resume"), options: .atomic) }
		})
		self.downloading = false
		self.changed("Download paused. Tap Download to resume.")
	}
	private func changed(_ text: String) {
		self.status = text
		EventLog.shared.append(text)
		self.delegate?.modelStoreDidChange(self)
		try? text.write(to: AppPaths.diagnostics.appendingPathComponent("download-status.txt"), atomically: true, encoding: .utf8)
	}
	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
		DispatchQueue.main.async(execute: {
			self.progress = Double(totalBytesWritten) / Double(max(1, totalBytesExpectedToWrite))
			self.status = "\(self.current?.name ?? "Model")\n\(ByteCountFormatter.string(fromByteCount: totalBytesWritten, countStyle: .decimal)) / \(ByteCountFormatter.string(fromByteCount: totalBytesExpectedToWrite, countStyle: .decimal)) · \(Int(self.progress * 100))%"
			self.delegate?.modelStoreDidChange(self)
			let percent: Int = Int(self.progress * 100)
			if percent != self.lastSavedPercent {
				self.lastSavedPercent = percent
				try? self.status.write(to: AppPaths.diagnostics.appendingPathComponent("download-status.txt"), atomically: true, encoding: .utf8)
			}
		})
	}
	func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
		guard let asset: ModelAsset = ModelAsset.all.first(where: { $0.name == (downloadTask.taskDescription ?? downloadTask.originalRequest?.url?.lastPathComponent) }) else { return }
		do {
			let status: Int = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
			guard status == 200 || status == 206 else { throw NSError(domain: "Download", code: status, userInfo: [NSLocalizedDescriptionKey: "Model download returned HTTP \(status)"]) }
			guard try location.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(asset.bytes) else { throw NSError(domain: "Download", code: 1, userInfo: [NSLocalizedDescriptionKey: "Downloaded size does not match model manifest"]) }
			DispatchQueue.main.async(execute: { self.changed("Verifying SHA-256 for \(asset.name)…") })
			guard try Self.hashFile(location) == asset.sha256 else { throw NSError(domain: "Download", code: 2, userInfo: [NSLocalizedDescriptionKey: "SHA-256 mismatch"]) }
			EventLog.shared.append("SHA-256 verified: \(asset.name) \(asset.sha256)")
			try? FileManager.default.removeItem(at: asset.localURL)
			try FileManager.default.moveItem(at: location, to: asset.localURL)
			try? FileManager.default.removeItem(at: AppPaths.models.appendingPathComponent(asset.name + ".resume"))
			DispatchQueue.main.async(execute: { self.forcedAssets.remove(asset.name); self.next() })
		}
		catch { DispatchQueue.main.async(execute: { self.downloading = false; self.changed(error.localizedDescription) }) }
	}
	func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard let error: NSError = error as NSError?, error.code != NSURLErrorCancelled else { return }
		if let data: Data = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, let asset: ModelAsset = self.current { try? data.write(to: AppPaths.models.appendingPathComponent(asset.name + ".resume")) }
		DispatchQueue.main.async(execute: { self.downloading = false; self.changed("Download failed: \(error.localizedDescription). Tap Download to retry.") })
	}
	func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
		DispatchQueue.main.async(execute: {
			let completion: (() -> Void)? = self.backgroundCompletion
			self.backgroundCompletion = nil
			completion?()
		})
	}
}
