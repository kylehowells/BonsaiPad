import Foundation

/// Uses the app's actual prompt serializer for an optional Mac runtime smoke test.
@main struct PromptSmoke {
	static func main() throws {
		if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--render" {
			let data: Data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
			let messages: [ChatMessage] = try JSONDecoder().decode([ChatMessage].self, from: data)
			print(AgentPrompt.render(messages, thinking: false), terminator: "")
		}
		else if CommandLine.arguments.count > 1 {
			let output: String = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
			for tool: ToolInvocation in AgentPrompt.tools(in: output) { print("TOOL: \(tool.name)\n\(tool.value)\n") }
		}
		else {
			print(AgentPrompt.render([ChatMessage(role: "user", text: "Create a complete, attractive, offline tic-tac-toe game in index.html. Use bash to write the file. Do not just describe it. First list the workspace.")], thinking: false), terminator: "")
		}
	}
}
