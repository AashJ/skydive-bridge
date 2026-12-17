import Foundation

/// Read replies from completed task titles without starting AppKit or OCR.
/// Once send() runs there is no retry or switch to another transport.
struct TitleReplies {
  static let unavailable =
    "No request sent. Open Skydive and check that a single supported task database is available."
  private let root: URL
  private var store: TaskTitles?

  init(root: URL = TaskTitles.root) { self.root = root }

  mutating func run(
    _ turn: ChatTurn, timeout: TimeInterval, send: (String) -> Delivery = Delivery.send
  ) -> ChatEvent {
    let id = turn.request.id
    let reader: TaskTitles
    do {
      reader = try store ?? TaskTitles(root: root)
      try reader.beginTurn()
      store = reader
    } catch {
      return .error(id, "title_unavailable", Self.unavailable)
    }

    switch send(turn.prompt) {
    case .failed(let reason): return .error(id, "send_failed", reason)
    case .uncertain:
      return .error(
        id, "send_unconfirmed", "The prompt may have been sent. Check Skydive before retrying.",
        delivery: "unknown")
    case .submitted: break
    }

    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(timeout)
    var completed: ContinuousClock.Instant?
    let unconfirmed = ChatEvent.error(
      id, "title_unconfirmed",
      "Could not verify a complete task title. Check Skydive and the target app before retrying.",
      delivery: "submitted")
    while clock.now < deadline {
      do {
        if let title = try reader.completedTitle(for: turn.prompt) {
          if let event = turn.parseTitle(title) { return event }
          // A completed task can get its final name in a separate commit.
          if let completed, clock.now >= completed + .seconds(1.5) { return unconfirmed }
          if completed == nil { completed = clock.now }
        }
      } catch {
        return unconfirmed
      }
      Thread.sleep(forTimeInterval: 0.1)
    }
    if completed != nil { return unconfirmed }
    return .error(
      id, "timeout", "No completed task title received. Check Skydive before retrying.",
      delivery: "submitted")
  }
}
