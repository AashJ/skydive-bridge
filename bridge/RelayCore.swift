import Foundation

struct Prompt {
  let text: String
  let bytes: Data

  init?(_ input: Data) {
    guard (1...4096).contains(input.count), !input.contains(0),
      let text = String(data: input, encoding: .utf8),
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    self.text = text
    self.bytes = input
  }

  func matches(_ draft: String?) -> Bool {
    draft?.utf8.elementsEqual(bytes) == true
  }

  func canUse(_ draft: String?) -> Bool {
    draft == "" || matches(draft)
  }

  /// A printable key wakes an inactive Skydive launcher. Only a draft we
  /// recognize is safe to replace. Never treat a user's partial edit as ours.
  func afterKey(_ draft: String?, original: String, key: String) -> Bool {
    guard canUse(original), let draft else { return false }
    return draft.utf8.elementsEqual(original.utf8)
      || draft.utf8.elementsEqual((original + key).utf8)
  }
}

struct Submission {
  enum State { case preparing, attempted, cleared }
  private(set) var state: State = .preparing

  mutating func begin(prompt: Prompt, draft: String?, foreground: Bool, focused: Bool) -> Bool {
    guard state == .preparing, foreground, focused, prompt.matches(draft) else { return false }
    state = .attempted
    return true
  }

  mutating func observe(_ draft: String?) {
    if state == .attempted && draft == "" { state = .cleared }
  }
}

/// Bound the walk even when an accessibility provider reports a cycle.
func walkTree<Node>(from root: Node, limit: Int = 512, children: (Node) -> [Node]) -> [Node] {
  guard limit > 0 else { return [] }
  var queue = [root]
  var index = 0
  while index < queue.count && queue.count < limit {
    let next = children(queue[index])
    queue.append(contentsOf: next.prefix(limit - queue.count))
    index += 1
  }
  return queue
}
