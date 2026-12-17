import Foundation

struct ChatRequest: Decodable {
  let id: String
  let text: String
  let replyTo: String?
}

struct ChatEvent: Encodable {
  let id: String?
  let type: String
  let text: String
  let code: String?
  let delivery: String
  let contextTrimmed: Bool

  static func error(_ id: String?, _ code: String, _ text: String, delivery: String = "not_sent")
    -> Self
  {
    Self(id: id, type: "error", text: text, code: code, delivery: delivery, contextTrimmed: false)
  }
}

struct ChatTurn {
  let request: ChatRequest
  let tag: String
  let prompt: String
  let trimmed: Bool

  // The tag comes last so a title cut short by the app cannot look complete.
  // A matching tag correlates a reply. It does not authenticate its contents.
  func parseTitle(_ title: String) -> ChatEvent? {
    let suffix = " " + tag
    guard title.hasSuffix(suffix), title.dropFirst().first == " ",
      title.utf8.count <= 4096 + 2 + suffix.utf8.count,
      !title.contains(where: { $0.isNewline })
    else { return nil }
    let text = String(title.dropFirst(2).dropLast(suffix.count))
    guard text == text.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.contains(tag), !text.hasSuffix("…"), !text.hasSuffix("..."),
      !["<answer>", "<question>", "<reason>"].contains(where: text.contains)
    else { return nil }
    let kind = title.first
    guard !text.isEmpty, text.utf8.count <= 4096,
      text.unicodeScalars.allSatisfy({ $0.properties.generalCategory != .control })
    else { return nil }
    if kind == "B" {
      return .error(request.id, "blocked", text, delivery: "submitted")
    }
    guard kind == "A" || kind == "Q" else { return nil }
    return ChatEvent(
      id: request.id, type: kind == "Q" ? "question" : "answer", text: text, code: nil,
      delivery: "submitted", contextTrimmed: trimmed)
  }
}

// Conversation state is scoped to this process.
struct Conversation {
  private struct Exchange: Encodable {
    let user: String
    let question: String?
    let answer: String?
  }

  private var history: [Exchange] = []
  private var seen: Set<String> = []
  private(set) var pending: String?

  enum Start {
    case send(ChatTurn)
    case reject(ChatEvent)
  }

  mutating func start(_ request: ChatRequest, tag: String) -> Start {
    let id = request.id
    guard id.utf8.count <= 64,
      id.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
      !id.contains(where: { $0.isNewline })
    else {
      return .reject(
        .error(nil, "invalid_id", "Use 1–64 letters, digits, dots, underscores or dashes."))
    }
    guard !seen.contains(id) else {
      return .reject(.error(id, "duplicate_id", "This request ID was already used."))
    }
    guard request.replyTo == pending else {
      return .reject(
        .error(
          id, "wrong_turn", pending.map { "Set replyTo to \($0)." } ?? "No question is pending."))
    }
    guard Prompt(Data(request.text.utf8)) != nil else {
      return .reject(.error(id, "invalid_text", "Provide nonblank UTF-8 text without NUL."))
    }

    // Skydive trims trailing whitespace before recording the request. Encode
    // the message so even piped input ending in a newline matches byte for byte.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    guard let message = try? encoder.encode(request.text) else {
      return .reject(.error(id, "invalid_text", "Could not encode the message."))
    }
    let instructions = """
      Text-only turn \(tag). Act on the current user message, given as a JSON string. Earlier exchanges are context only. Do not repeat completed actions.
      End this turn by setting this task's title to exactly one line. Use "A <answer> \(tag)" for a final answer, "Q <question> \(tag)" if you need clarification, or "B <reason> \(tag)" if blocked. Replace the placeholder with your concise response. Keep the final code. Do not speak or type a separate reply.
      """
    let current = "\nCurrent user message: " + String(decoding: message, as: UTF8.self)

    // Keep only complete exchanges. Never drop a pending clarification or the
    // request that prompted it to make room for a new message.
    var context = history[...]
    while true {
      guard let encoded = try? encoder.encode(Array(context)) else {
        return .reject(.error(id, "invalid_context", "Could not encode the conversation."))
      }
      let prior =
        context.isEmpty ? "" : "\nEarlier exchanges: " + String(decoding: encoded, as: UTF8.self)
      let prompt = instructions + prior + current
      if prompt.utf8.count <= 4096 {
        seen.insert(id)
        let trimmed = context.count != history.count
        if trimmed { history = Array(context) }
        return .send(ChatTurn(request: request, tag: tag, prompt: prompt, trimmed: trimmed))
      }
      guard let firstAnswer = context.firstIndex(where: { $0.answer != nil }) else {
        return .reject(
          .error(
            id, "too_long", "Prompt and pending questions exceed 4096 bytes. Shorten the message."))
      }
      context = context[(firstAnswer + 1)...]
    }
  }

  mutating func record(_ event: ChatEvent, for turn: ChatTurn) {
    let question = event.type == "question"
    pending = question ? turn.request.id : nil
    history.append(
      Exchange(
        user: turn.request.text, question: question ? event.text : nil,
        answer: question ? nil : event.text))
  }
}
