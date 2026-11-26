import Foundation

struct ChatMessage: Codable, Equatable {
	var role: String
	var text: String
	var kind: String = "message"
	var thinking: Bool? = nil
	var images: [ChatImage]? = nil
	// Missing values in older saved conversations decode as nil rather than
	// assigning a misleading time when the conversation is opened again.
	var timestamp: Date? = Date()
}
