import UIKit
import ImageIO
import KHComponents

struct ChatImage: Codable, Equatable {
	let filename: String
	let width: Int
	let height: Int
	let name: String
}

enum ChatImageStore {
	static let directory: URL = AppPaths.documents.appendingPathComponent("Attachments", isDirectory: true)
	private static let thumbnails: NSCache<NSString, UIImage> = {
		let cache: NSCache<NSString, UIImage> = NSCache()
		cache.countLimit = 40
		return cache
	}()
	static func url(for image: ChatImage) throws -> URL {
		guard image.filename == (image.filename as NSString).lastPathComponent else { throw self.error("Invalid attachment filename.") }
		return try AppPaths.resolve(image.filename, root: self.directory)
	}
	static func importFile(_ url: URL, name: String? = nil) throws -> ChatImage {
		guard let source: CGImageSource = CGImageSourceCreateWithURL(url as CFURL, nil),
			let image: CGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1280, kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw self.error("This file could not be read as an image.") }
		return try self.save(UIImage(cgImage: image), name: name ?? url.lastPathComponent)
	}
	static func save(_ image: UIImage, name: String) throws -> ChatImage {
		try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
		let scaled: UIImage = image.kh_resized(within: CGSize(width: 1280, height: 1280), scale: 1)
		let format: UIGraphicsImageRendererFormat = UIGraphicsImageRendererFormat()
		format.scale = 1
		format.opaque = true
		let normalized: UIImage = UIGraphicsImageRenderer(size: scaled.size, format: format).image(actions: { context in
			UIColor.white.setFill()
			context.fill(CGRect(origin: .zero, size: scaled.size))
			scaled.draw(at: .zero)
		})
		guard let data: Data = normalized.jpegData(compressionQuality: 0.88) else { throw self.error("Image encoding failed.") }
		let attachment: ChatImage = ChatImage(filename: UUID().uuidString + ".jpg", width: Int(normalized.size.width), height: Int(normalized.size.height), name: name)
		try data.write(to: self.url(for: attachment), options: .atomic)
		return attachment
	}
	static func thumbnail(_ image: ChatImage) -> UIImage? {
		if let cached: UIImage = self.thumbnails.object(forKey: image.filename as NSString) { return cached }
		guard let url: URL = try? self.url(for: image), let source: CGImageSource = CGImageSourceCreateWithURL(url as CFURL, nil), let cgImage: CGImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary) else { return nil }
		let thumbnail: UIImage = UIImage(cgImage: cgImage)
		self.thumbnails.setObject(thumbnail, forKey: image.filename as NSString)
		return thumbnail
	}
	static func error(_ message: String) -> NSError { return NSError(domain: "Images", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}

struct AgentToolResult {
	let text: String
	var images: [ChatImage] = []
}

@MainActor final class PreviewSnapshotRequest {
	var completion: ((Result<UIImage, Error>) -> Void)?
	var timeout: DispatchWorkItem?
	init(completion: @escaping (Result<UIImage, Error>) -> Void) { self.completion = completion }
	func finish(_ result: Result<UIImage, Error>) {
		self.timeout?.cancel()
		self.timeout = nil
		let completion: ((Result<UIImage, Error>) -> Void)? = self.completion
		self.completion = nil
		completion?(result)
	}
}

final class ChatImageStrip: UIView {
	var onRemove: ((Int) -> Void)?
	var onOpen: ((Int, UIImageView) -> Void)?
	private var pictures: [UIImageView] = []
	private var displayedImages: [ChatImage] = []
	private var removable: Bool = false
	private var removeButtons: [UIButton] = []
	func setImages(_ images: [ChatImage], removable: Bool) {
		guard images != self.displayedImages || removable != self.removable else { return }
		self.displayedImages = images
		self.removable = removable
		for view: UIView in self.subviews { view.removeFromSuperview() }
		self.pictures = []
		self.removeButtons = []
		for (index, image): (Int, ChatImage) in images.enumerated() {
			let picture: UIImageView = UIImageView(image: ChatImageStore.thumbnail(image))
			picture.contentMode = .scaleAspectFit
			picture.backgroundColor = UIColor(white: 0.05, alpha: 1)
			picture.layer.borderWidth = 1
			picture.layer.borderColor = WorkshopStyle.border.cgColor
			picture.layer.cornerRadius = 7
			picture.clipsToBounds = true
			picture.isAccessibilityElement = true
			picture.accessibilityLabel = image.name + ", \(image.width) by \(image.height)"
			picture.tag = index
			picture.isUserInteractionEnabled = true
			picture.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.openImage(_:))))
			self.addSubview(picture)
			self.pictures.append(picture)
			if removable {
				let button: UIButton = WorkshopStyle.button("×")
				button.accessibilityLabel = "Remove image \(index + 1)"
				button.addAction(UIAction(handler: { [weak self] _ in self?.onRemove?(index) }), for: .touchUpInside)
				self.addSubview(button)
				self.removeButtons.append(button)
			}
		}
		self.setNeedsLayout()
	}
	@objc private func openImage(_ gesture: UITapGestureRecognizer) { if let source: UIImageView = gesture.view as? UIImageView { self.onOpen?(source.tag, source) } }
	override func layoutSubviews() {
		super.layoutSubviews()
		let count: CGFloat = CGFloat(max(1, self.pictures.count))
		let width: CGFloat = min(self.bounds.height * 1.5, (self.bounds.width - (count - 1) * 7) / count)
		for (index, picture): (Int, UIImageView) in self.pictures.enumerated() {
			picture.frame = CGRect(x: CGFloat(index) * (width + 7), y: 0, width: width, height: self.bounds.height)
			if index < self.removeButtons.count { self.removeButtons[index].frame = CGRect(x: picture.frame.maxX - 26, y: 1, width: 25, height: 25) }
		}
	}
}

#if DEBUG
import SwiftUI
#Preview("Chat image attachments") {
	let strip: ChatImageStrip = ChatImageStrip()
	strip.setImages([ChatImage(filename: "preview.jpg", width: 640, height: 480, name: "Selected image")], removable: true)
	return strip
}
#endif
