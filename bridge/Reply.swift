import Foundation

private func write(_ text: String, to output: FileHandle = .standardOutput) {
  output.write(Data(text.utf8))
}

private final class ChatChannel {
  let json: Bool
  let initial: String?
  var interactive: Bool { !json && isatty(STDIN_FILENO) != 0 }
  var conversation = Conversation()
  private var usedTags: Set<String> = []

  init(json: Bool, arguments: ArraySlice<String>) {
    self.json = json
    initial = arguments.isEmpty ? nil : arguments.joined(separator: " ")
    if interactive { write("Skydive chat · /quit to exit\n", to: .standardError) }
  }

  func prompt() {
    if interactive { write("You > ", to: .standardError) }
  }

  func prepare(_ line: String) -> ChatTurn? {
    let request: ChatRequest
    if json {
      guard let message = try? JSONDecoder().decode(ChatRequest.self, from: Data(line.utf8)) else {
        emit(.error(nil, "invalid_request", "Expected one JSON object with id and text per line."))
        return nil
      }
      request = message
    } else {
      if line == "/quit" { exit(0) }
      if line.isEmpty { return nil }
      request = ChatRequest(id: UUID().uuidString, text: line, replyTo: conversation.pending)
    }
    var tag: String
    repeat { tag = String(Int.random(in: 10_000_000...99_999_999)) } while usedTags.contains(tag)
    switch conversation.start(request, tag: tag) {
    case .reject(let error):
      emit(error)
      return nil
    case .send(let next):
      usedTags.insert(tag)
      return next
    }
  }

  func emit(_ event: ChatEvent) {
    if json {
      guard let data = try? JSONEncoder().encode(event) else { exit(1) }
      write(String(decoding: data, as: UTF8.self) + "\n")
    } else if event.type == "error" {
      write("Error: \(event.text)\n", to: .standardError)
    } else {
      if event.contextTrimmed {
        write("Older exchanges omitted to fit this turn.\n", to: .standardError)
      }
      write((event.type == "question" ? "Skydive asks > " : "Skydive > ") + event.text + "\n")
    }
  }

  func run(timeout: Int) {
    var titles = TitleReplies()
    var next = initial
    while true {
      if next == nil { prompt() }
      guard let line = next ?? readLine() else { return }
      next = nil
      guard let turn = prepare(line) else { continue }
      if interactive { write("Waiting for Skydive…\n", to: .standardError) }
      let event = titles.run(turn, timeout: TimeInterval(timeout))
      emit(event)
      if event.type == "error" { exit(1) }
      conversation.record(event, for: turn)
    }
  }
}

@main
private enum Chat {
  static func main() {
    var args = CommandLine.arguments.dropFirst()
    let mode = args.popFirst()
    if mode == "--check" && args.isEmpty {
      do {
        _ = try TaskTitles()
        write("Task titles available (read-only).\n")
        return
      } catch {
        write(TitleReplies.unavailable + "\n", to: .standardError)
        exit(1)
      }
    }
    guard mode == "--chat" || (mode == "--jsonl" && args.isEmpty)
    else {
      write("Start a session from Terminal with ./bridge/ask --chat.\n", to: .standardError)
      exit(1)
    }
    let seconds = ProcessInfo.processInfo.environment["SKYDIVE_REPLY_TIMEOUT"] ?? "120"
    guard let timeout = Int(seconds), (1...900).contains(timeout) else {
      write("SKYDIVE_REPLY_TIMEOUT must be 1–900 seconds.\n", to: .standardError)
      exit(1)
    }
    ChatChannel(json: mode == "--jsonl", arguments: args).run(timeout: timeout)
  }
}
