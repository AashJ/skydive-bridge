import Foundation
import SQLite3

// Stand-in writer for Skydive. Keep the WAL open across the reader's polls.
// Every test uses a disposable store and a fake delivery function.
private final class Fixture {
  let root: URL
  let profile: URL
  let db: OpaquePointer

  init() throws {
    // /var is a symlink on macOS. SQLITE_OPEN_NOFOLLOW checks the whole path.
    let path = realpath(NSTemporaryDirectory(), nil)!
    defer { free(path) }
    root = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
    profile = root.appendingPathComponent(String(repeating: "a", count: 64))
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    var handle: OpaquePointer?
    let file = profile.appendingPathComponent("primary.sqlite3")
    precondition(sqlite3_open(file.path, &handle) == SQLITE_OK)
    db = handle!
    execute("PRAGMA journal_mode=WAL; PRAGMA user_version=4")
    execute("CREATE TABLE tasks(id INTEGER PRIMARY KEY, record BLOB)")
  }

  deinit {
    sqlite3_close(db)
    try? FileManager.default.removeItem(at: root)
  }

  func execute(_ sql: String) {
    precondition(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
  }

  func put(
    _ prompt: String, _ title: String, id: Int? = nil, source: String = "typed",
    submission: String = "s1", state: String = "done"
  ) {
    let json = try! JSONEncoder().encode([
      "request": prompt, "source": source, "title": title, "submission_id": submission,
      "state": state,
    ])
    var stmt: OpaquePointer?
    let sql = "INSERT OR REPLACE INTO tasks(id, record) VALUES (?, ?)"
    precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
    defer { sqlite3_finalize(stmt) }
    if let id { precondition(sqlite3_bind_int64(stmt, 1, Int64(id)) == SQLITE_OK) }
    json.withUnsafeBytes { bytes in
      precondition(
        sqlite3_bind_blob(stmt, 2, bytes.baseAddress, Int32(bytes.count), nil) == SQLITE_OK)
      precondition(sqlite3_step(stmt) == SQLITE_DONE)
    }
  }
}

@main
private enum TitleTests {
  static func main() throws {
    var chat = Conversation()
    let request = ChatRequest(id: "first", text: "Find my \"Café\" draft.\r\n  \n", replyTo: nil)
    guard case .send(let turn) = chat.start(request, tag: "12345678") else {
      fatalError()
    }
    precondition(turn.prompt.contains("task's title") && !turn.prompt.contains("Bridge Reply"))
    let encoded = turn.prompt.components(separatedBy: "\nCurrent user message: ").last!
    let decoded = try JSONDecoder().decode(String.self, from: Data(encoded.utf8))
    precondition(request.text.utf8.elementsEqual(decoded.utf8))
    precondition(turn.parseTitle("Q Long or short? 12345678")?.type == "question")
    precondition(turn.parseTitle("A Your Mac has an API. 12345678")?.text == "Your Mac has an API.")
    precondition(turn.parseTitle("B Access required 12345678")?.code == "blocked")
    for bad in [
      "Draft title", "A Example", "A Stale 87654321", "A  12345678", "Q cut… 12345678",
      "A <answer> 12345678", "B <reason> 12345678", "A answer 12345678 12345678",
      "X unknown 12345678", "Q a\nb 12345678", "A a\u{1b}b 12345678",
      "A huge " + String(repeating: "🌍", count: 1024) + " 12345678",
    ] {
      precondition(turn.parseTitle(bad) == nil)
    }
    let fixture = try Fixture()
    var channel = TitleReplies(root: fixture.root)
    fixture.put(turn.prompt, "A Old 12345678")
    var sent = 0
    let q = channel.run(turn, timeout: 1) { prompt in
      sent += 1
      fixture.put(prompt, "A Voice 12345678", source: "voice")
      fixture.put(prompt.decomposedStringWithCanonicalMapping, "A Different 12345678")
      // The real task store strips outer whitespace, including stdin's final newline.
      let stored = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
      fixture.put(stored, "Q Long or short? 12345678")
      return .submitted
    }
    precondition(q.type == "question" && q.text == "Long or short?" && q.delivery == "submitted")
    chat.record(q, for: turn)
    let next = ChatRequest(id: "second", text: "Short.", replyTo: q.id)
    guard case .send(let followup) = chat.start(next, tag: "87654321") else {
      fatalError()
    }
    let a = channel.run(followup, timeout: 2) { prompt in
      sent += 1
      precondition(prompt.contains("Long or short?") && prompt.contains("Short."))
      // Simulate Skydive marking the task done before committing its final title.
      fixture.put(prompt, "Draft", id: 50)
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
        fixture.put(prompt, "A Your Mac has an API. 87654321", id: 50)
      }
      return .submitted
    }
    precondition(a.type == "answer" && a.id == next.id && a.text == "Your Mac has an API.")
    precondition(sent == 2)
    print("PASS  Title format, exact task, late title, questions and follow-ups")

    try failures(turn)
    try changes(turn)
    print("PASS  Missing or changed stores, ambiguous replies, timeout and no replay")
  }

  static func failures(_ turn: ChatTurn) throws {
    let db = try Fixture()
    func run(_ send: (String) -> Delivery) -> ChatEvent {
      var session = TitleReplies(root: db.root)
      var attempts = 0
      let event = session.run(turn, timeout: 0.25) { prompt in
        attempts += 1
        return send(prompt)
      }
      precondition(attempts == 1)
      return event
    }
    let no = run { _ in .failed("No focus") }
    precondition(no.code == "send_failed" && no.delivery == "not_sent")
    let uncertain = run { _ in .uncertain }
    precondition(uncertain.code == "send_unconfirmed" && uncertain.delivery == "unknown")
    let blocked = run {
      db.put($0, "B Need permission 12345678")
      return .submitted
    }
    precondition(blocked.code == "blocked" && blocked.delivery == "submitted")
    let timeout = run {
      db.put($0, "A Early 12345678", state: "running")
      return .submitted
    }
    precondition(timeout.code == "timeout" && timeout.delivery == "submitted")
    let plain = run {
      db.put($0, "Check the draft")
      return .submitted
    }
    precondition(plain.code == "title_unconfirmed" && plain.delivery == "submitted")
    let duplicate = run { prompt in
      db.put(prompt, "A One 12345678")
      db.put(prompt, "A Two 12345678")
      return .submitted
    }
    precondition(duplicate.code == "title_unconfirmed" && duplicate.delivery == "submitted")
    let migrated = run { _ in
      db.execute("PRAGMA user_version=5")
      return .submitted
    }
    precondition(migrated.code == "title_unconfirmed" && migrated.delivery == "submitted")
    var unsupported = TitleReplies(root: db.root)
    let rejected = unsupported.run(turn, timeout: 1) { _ in fatalError("Unexpected submission") }
    precondition(rejected.code == "title_unavailable" && rejected.delivery == "not_sent")
  }

  static func changes(_ turn: ChatTurn) throws {
    let db = try Fixture()
    let reader = try TaskTitles(root: db.root)
    try reader.beginTurn()
    db.put(turn.prompt, "", id: 1, state: "working")
    let pending = try reader.completedTitle(for: turn.prompt)
    precondition(pending == nil)
    db.put(turn.prompt, "A Wrong 12345678", id: 1, submission: "other")
    do {
      _ = try reader.completedTitle(for: turn.prompt)
      fatalError("Submission changed")
    } catch {}
    try reader.beginTurn()
    db.put(turn.prompt, "", id: 2, state: "working")
    _ = try reader.completedTitle(for: turn.prompt)
    db.execute("DELETE FROM tasks WHERE id=2")
    do {
      _ = try reader.completedTitle(for: turn.prompt)
      fatalError("Task disappeared")
    } catch {}

    let other = db.root.appendingPathComponent(String(repeating: "b", count: 64))
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    precondition((try? TaskTitles(root: db.root)) == nil)
    try FileManager.default.removeItem(at: other)
    try FileManager.default.moveItem(at: db.profile, to: other)
    do {
      try reader.beginTurn()
      fatalError("Switched profiles")
    } catch {}
    let moved = db.root.appendingPathComponent("moved")
    try FileManager.default.moveItem(at: other, to: moved)
    try FileManager.default.createSymbolicLink(at: db.profile, withDestinationURL: moved)
    precondition((try? TaskTitles(root: db.root)) == nil)
  }
}
