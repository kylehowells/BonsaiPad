import Foundation

struct ChatMessage: Codable, Equatable {
	var role: String
	var text: String
	var kind: String = "message"
	var thinking: Bool? = nil
	var images: [ChatImage]? = nil
}
