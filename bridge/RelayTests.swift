import Foundation

@main
struct RelayTests {
  static func main() {
    let tree = ["window": ["panel"], "panel": ["scroll", "button"], "scroll": ["editor"]]
    let controls = walkTree(from: "window") { tree[$0] ?? [] }
    precondition(controls == ["window", "panel", "scroll", "button", "editor"])
    precondition(walkTree(from: 1, limit: 5) { [$0] }.count == 5)
    precondition(walkTree(from: 1, limit: 2) { _ in [2, 3, 4] } == [1, 2])
    let prompt = Prompt(Data("Café 🪂\n".utf8))!
    let original = prompt.text
    let decomposed = "Cafe\u{301} 🪂\n"
    precondition(original == decomposed && !prompt.matches(decomposed))
    precondition(prompt.canUse("") && prompt.canUse(original))
    precondition(!prompt.canUse(nil) && !prompt.canUse("someone else's draft"))
    precondition(prompt.afterKey("a", original: "", key: "a"))
    precondition(prompt.afterKey(original + "a", original: original, key: "a"))
    precondition(!prompt.afterKey(original + "b", original: original, key: "a"))
    precondition(!prompt.afterKey("aa", original: "", key: "a"))
    precondition(!prompt.afterKey("a", original: "other", key: "a"))
    precondition(!prompt.afterKey(nil, original: "", key: "a"))
    var turn = Submission()
    turn.observe("")
    precondition(turn.state == .preparing)
    for (candidate, front, focus) in [
      (nil as String?, true, true), (original, false, true), (original, true, false),
      ("changed", true, true), (decomposed, true, true),
    ] {
      precondition(!turn.begin(prompt: prompt, draft: candidate, foreground: front, focused: focus))
    }
    precondition(turn.begin(prompt: prompt, draft: original, foreground: true, focused: true))
    precondition(!turn.begin(prompt: prompt, draft: original, foreground: true, focused: true))
    turn.observe(nil)
    turn.observe("different")
    precondition(turn.state == .attempted)
    turn.observe("")
    precondition(turn.state == .cleared)
    precondition(!turn.begin(prompt: prompt, draft: original, foreground: true, focused: true))
    print("PASS  Exact drafts, focus recovery, one-shot Return and acknowledgement")
    testConversation()
  }

  static func testConversation() {
    var chat = Conversation()
    func begin(_ id: String, _ text: String, replyTo: String? = nil, tag: String = "12345678")
      -> Conversation.Start
    {
      chat.start(ChatRequest(id: id, text: text, replyTo: replyTo), tag: tag)
    }
    func reject(_ start: Conversation.Start, _ code: String) {
      guard case .reject(let error) = start else { fatalError("Expected rejection") }
      precondition(error.type == "error" && error.delivery == "not_sent" && error.code == code)
    }
    reject(begin("", "hello"), "invalid_id")
    reject(begin("t\n", "hello"), "invalid_id")
    reject(begin("t", "\u{0}"), "invalid_text")
    reject(begin("t", "  "), "invalid_text")
    reject(begin("t", "yes", replyTo: "absent"), "wrong_turn")
    reject(begin("t", String(repeating: "🪂", count: 1024)), "too_long")

    guard case .send(let initial) = begin("t", "Pick a color.") else { fatalError() }
    for bad in [
      "", "Q Hello?", "A old 99999999", "A  12345678", "X test 12345678",
      "A \u{1b}[31mred 12345678", "A " + String(repeating: "x", count: 4097) + " 12345678",
    ] {
      precondition(initial.parseTitle(bad) == nil)
    }
    let question = initial.parseTitle("Q Red or blue? 12345678")!
    precondition(
      question.type == "question" && question.id == "t" && question.text == "Red or blue?")
    chat.record(question, for: initial)
    precondition(chat.pending == "t")
    reject(begin("t", "red", replyTo: "t"), "duplicate_id")
    reject(begin("u", "red"), "wrong_turn")
    reject(begin("u", "red", replyTo: "other"), "wrong_turn")
    reject(begin("u", String(repeating: "界", count: 1300), replyTo: "t"), "too_long")
    guard case .send(let followup) = begin("u", "red", replyTo: "t", tag: "87954321")
    else { fatalError() }
    precondition(
      followup.prompt.contains("Pick a color.") && followup.prompt.contains("Red or blue?"))
    precondition(
      followup.prompt.hasSuffix("\"red\"") && followup.parseTitle("A stale 12345678") == nil)
    let answer = followup.parseTitle("A Rouge 👩‍💻 87954321")!
    precondition(answer.type == "answer" && answer.text == "Rouge 👩‍💻")
    chat.record(answer, for: followup)
    precondition(chat.pending == nil)
    reject(begin("v", "ok", replyTo: "t"), "wrong_turn")
    guard case .send(let next) = begin("v", "large") else { fatalError() }
    precondition(next.prompt.contains(answer.text))
    chat.record(
      next.parseTitle("A " + String(repeating: "z", count: 3500) + " 12345678")!, for: next)
    guard case .send(let trimmed) = begin("w", String(repeating: "x", count: 300)) else {
      fatalError()
    }
    precondition(
      trimmed.trimmed && !trimmed.prompt.contains("Red or blue?")
        && trimmed.prompt.utf8.count <= 4096)
    print("PASS  Question routing, replay rejection, stale replies, Unicode and bounded history")
  }

}
