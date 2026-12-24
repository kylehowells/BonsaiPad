import Foundation
import Network
import UniformTypeIdentifiers

/// Serves workspace resources from loopback, preserving browser URL and fetch semantics.
final class PreviewServer {
	/// Enabled explicitly for paired-device development; never a normal launch.
	var developmentHandler: ((String) -> (status: Int, type: String, body: Data)?)?
	private let queue: DispatchQueue = DispatchQueue(label: "Bonsai.PreviewHTTP")
	private var listener: NWListener?
	private(set) var port: UInt16 = 8787
	init(port: UInt16 = 8787) { self.port = port }
	var baseURL: URL { return URL(string: "http://127.0.0.1:\(self.port)/")! }
	func start() throws {
		let parameters: NWParameters = .tcp
		parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: self.port)!)
		let listener: NWListener = try NWListener(using: parameters)
		listener.newConnectionHandler = { [weak self] connection in
			guard let self: PreviewServer = self else { return }
			connection.start(queue: self.queue)
			self.receive(connection, accumulated: Data())
		}
		listener.stateUpdateHandler = { state in EventLog.shared.append("Preview HTTP: \(state)") }
		listener.start(queue: self.queue)
		self.listener = listener
	}
	private func receive(_ connection: NWConnection, accumulated: Data) {
		connection.receive(minimumIncompleteLength: 1, maximumLength: 16384, completion: { [weak self] data, _, complete, error in
			guard let self: PreviewServer = self else { connection.cancel(); return }
			var request: Data = accumulated
			request.append(data ?? Data())
			if request.count > 32768 { connection.cancel(); return }
			if request.range(of: Data("\r\n\r\n".utf8)) != nil { self.respond(connection, request: String(decoding: request, as: UTF8.self)) }
			else if complete || error != nil { connection.cancel() }
			else { self.receive(connection, accumulated: request) }
		})
	}
	private func respond(_ connection: NWConnection, request: String) {
		let parts: [Substring] = (request.components(separatedBy: "\r\n").first ?? "").split(separator: " ")
		guard parts.count >= 2 else { connection.cancel(); return }
		let method: String = String(parts[0])
		if let response = self.developmentHandler?(String(parts[1])) {
			self.send(connection, status: "\(response.status) \(response.status == 200 ? "OK" : "Error")", type: response.type, body: response.body, method: method)
			return
		}
		let rawPath: String = String(parts[1]).components(separatedBy: "?")[0]
		var path: String = (rawPath.removingPercentEncoding ?? rawPath).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
		if path.isEmpty { path = "index.html" }
		var status: String = "200 OK"
		var body: Data = Data()
		var type: String = "text/plain; charset=utf-8"
		do {
			guard method == "GET" || method == "HEAD" else { throw NSError(domain: "HTTP", code: 405) }
			var url: URL = try AppPaths.resolve(path)
			var isDirectory: ObjCBool = false
			if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue { url = try AppPaths.resolve(path + "/index.html") }
			guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= 32 * 1024 * 1024 else { throw NSError(domain: "HTTP", code: 413) }
			body = try Data(contentsOf: url)
			type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
			if ["js", "mjs"].contains(url.pathExtension) { type = "application/javascript" }
			if type.hasPrefix("text/") || type == "application/javascript" { type += "; charset=utf-8" }
		}
		catch {
			status = "404 Not Found"
			body = Data("Cannot serve \(path): \(error.localizedDescription)".utf8)
		}
		EventLog.shared.append("HTTP \(method) /\(path) → \(status) (\(body.count) bytes)")
		self.send(connection, status: status, type: type, body: body, method: method)
	}
	private func send(_ connection: NWConnection, status: String, type: String, body: Data, method: String) {
		let header: String = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
		var response: Data = Data(header.utf8)
		if method != "HEAD" { response.append(body) }
		connection.send(content: response, completion: .contentProcessed({ _ in connection.cancel() }))
	}
}
