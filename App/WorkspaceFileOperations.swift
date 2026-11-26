import Foundation
import UniformTypeIdentifiers
import ImageIO

struct WorkspaceFileInfo {
	let name: String
	let fields: [(name: String, value: String)]
}

enum WorkspaceFileOperations {
	static func validName(_ name: String) -> Bool {
		return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".." && !name.contains("/") && name.rangeOfCharacter(from: .controlCharacters) == nil
	}
	/// Resolve the parent, preserving the final entry so renaming/deleting a link
	/// operates on that link rather than on the file it points to.
	static func entryURL(_ path: String, root: URL = AppPaths.workspace) throws -> URL {
		let relative: String = self.relativePath(path)
		let components: [String] = relative.components(separatedBy: "/")
		guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }), let name: String = components.last else { throw self.error("Choose an item inside the workspace.") }
		let parent: URL = try AppPaths.resolve(components.dropLast().joined(separator: "/"), root: root)
		return parent.appendingPathComponent(name, isDirectory: false)
	}
	static func rename(_ path: String, to name: String, root: URL = AppPaths.workspace) throws -> String {
		guard self.validName(name) else { throw self.error("Enter a file name without slashes or control characters. The name cannot be empty, “.” or “..”.") }
		let source: URL = try self.entryURL(path, root: root)
		_ = try FileManager.default.attributesOfItem(atPath: source.path)
		let destination: URL = source.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
		if source.path != destination.path {
			guard (try? FileManager.default.attributesOfItem(atPath: destination.path)) == nil else { throw self.error("An item named “\(name)” already exists in this folder.") }
			try FileManager.default.moveItem(at: source, to: destination)
		}
		let components: [String] = self.relativePath(path).components(separatedBy: "/")
		return (Array(components.dropLast()) + [name]).joined(separator: "/")
	}
	static func delete(_ path: String, root: URL = AppPaths.workspace) throws {
		try FileManager.default.removeItem(at: self.entryURL(path, root: root))
	}
	static func info(_ path: String, root: URL = AppPaths.workspace) throws -> WorkspaceFileInfo {
		let url: URL = try self.entryURL(path, root: root)
		let attributes: [FileAttributeKey: Any] = try FileManager.default.attributesOfItem(atPath: url.path)
		let kind: FileAttributeType? = attributes[.type] as? FileAttributeType
		let type: UTType? = kind == .typeDirectory ? .folder : UTType(filenameExtension: url.pathExtension)
		var fields: [(name: String, value: String)] = [
			("Location", "/workspace/" + self.relativePath(path)),
			("Kind", kind == .typeSymbolicLink ? "Symbolic link" : type?.localizedDescription ?? "File")
		]
		if kind == .typeDirectory {
			let children: [String] = try FileManager.default.contentsOfDirectory(atPath: url.path)
			fields.append(("Contents", "\(children.count) item\(children.count == 1 ? "" : "s")"))
			fields.append(("Total size", self.formattedSize(try self.folderSize(url))))
		}
		else {
			let size: Int64 = (attributes[.size] as? NSNumber)?.int64Value ?? 0
			fields.append(("Size", self.formattedSize(size)))
		}
		if kind == .typeSymbolicLink {
			fields.append(("Links to", try FileManager.default.destinationOfSymbolicLink(atPath: url.path)))
		}
		else if type?.conforms(to: .image) == true,
			let source: CGImageSource = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
			let properties: [CFString: Any] = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
			let width: Int = properties[kCGImagePropertyPixelWidth] as? Int,
			let height: Int = properties[kCGImagePropertyPixelHeight] as? Int {
			let rotated: Bool = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
			fields.append(("Dimensions", "\(rotated ? height : width) × \(rotated ? width : height) pixels"))
		}
		if let created: Date = attributes[.creationDate] as? Date { fields.append(("Created", created.formatted(date: .long, time: .standard))) }
		if let modified: Date = attributes[.modificationDate] as? Date { fields.append(("Modified", modified.formatted(date: .long, time: .standard))) }
		if let permissions: NSNumber = attributes[.posixPermissions] as? NSNumber { fields.append(("Permissions", String(format: "%03o", permissions.intValue & 0o777))) }
		if let type { fields.append(("Type identifier", type.identifier)) }
		return WorkspaceFileInfo(name: url.lastPathComponent, fields: fields)
	}
	/// Logical file bytes, including nested and hidden contents. Links are not
	/// followed, so cycles and external targets are excluded.
	private static func folderSize(_ url: URL) throws -> Int64 {
		let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
		var enumerationError: Error?
		guard let enumerator: FileManager.DirectoryEnumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, error in
			enumerationError = error
			return false
		}) else { throw CocoaError(.fileReadUnknown) }
		var total: Int64 = 0
		for case let file as URL in enumerator {
			let values: URLResourceValues = try file.resourceValues(forKeys: keys)
			// Enumeration already avoids link targets. skipDescendants() on a
			// link can also suppress later real directories at the same level.
			if values.isSymbolicLink == true { continue }
			guard values.isRegularFile == true else { continue }
			guard let size: Int = values.fileSize else { throw CocoaError(.fileReadUnknown) }
			total += Int64(size)
		}
		if let enumerationError { throw enumerationError }
		return total
	}
	private static func formattedSize(_ size: Int64) -> String {
		let exact: String = "\(size.formatted()) \(size == 1 ? "byte" : "bytes")"
		return size < 1_000 ? exact : ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " (" + exact + ")"
	}
	private static func relativePath(_ path: String) -> String { return path.hasPrefix("/workspace/") ? String(path.dropFirst(11)) : path }
	private static func error(_ message: String) -> NSError { return NSError(domain: "WorkspaceFiles", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
}
