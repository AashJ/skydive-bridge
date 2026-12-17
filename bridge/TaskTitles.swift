import Foundation
import SQLite3

// Skydive's task metadata is an undocumented interface. Never select
// a profile by recency or read existing requests.
final class TaskTitles {
  static var root: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/com.openai.sky.dive/Tasks")
  }

  private enum Problem: Error { case unavailable, ambiguous }

  private struct Store: Equatable {
    let url: URL
    let device: dev_t
    let inode: ino_t

    init(_ root: URL) throws {
      func owned(_ url: URL, _ kind: mode_t) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == getuid(),
          info.st_mode & S_IFMT == kind
        else { throw Problem.unavailable }
        return info
      }
      _ = try owned(root, S_IFDIR)
      let profiles = try FileManager.default.contentsOfDirectory(atPath: root.path).filter {
        $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit)
      }
      guard profiles.count == 1 else { throw Problem.unavailable }
      let profile = root.appendingPathComponent(profiles[0])
      _ = try owned(profile, S_IFDIR)
      url = profile.appendingPathComponent("primary.sqlite3")
      let info = try owned(url, S_IFREG)
      device = info.st_dev
      inode = info.st_ino
      // Use only Skydive's live WAL. Don't create sidecar files or ignore
      // uncheckpointed updates by opening an immutable snapshot.
      for suffix in ["-wal", "-shm"] {
        _ = try owned(profile.appendingPathComponent("primary.sqlite3" + suffix), S_IFREG)
      }
    }
  }

  private let rootDirectory: URL
  private let store: Store
  private let db: OpaquePointer
  private var matched: (id: Int64, submission: String)?
  private var lastID: Int64 = 0

  init(root: URL = TaskTitles.root) throws {
    rootDirectory = root
    store = try Store(root)
    var handle: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_PRIVATECACHE
    guard sqlite3_open_v2(store.url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw Problem.unavailable
    }
    db = handle
    sqlite3_busy_timeout(db, 150)
    guard sqlite3_db_readonly(db, "main") == 1,
      sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON", nil, nil, nil)
        == SQLITE_OK,
      try integer("SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='tasks'") == 1
    else { throw Problem.unavailable }
    try verify()
    // Check the columns and JSON functions before any desktop action.
    try statement(Self.lookup) { _ in () }
  }

  deinit { sqlite3_close(db) }

  private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
    var query: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query,
      sqlite3_stmt_readonly(query) == 1
    else {
      sqlite3_finalize(query)
      throw Problem.unavailable
    }
    defer { sqlite3_finalize(query) }
    return try body(query)
  }

  private func integer(_ sql: String) throws -> Int64 {
    try statement(sql) { query in
      guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_type(query, 0) == SQLITE_INTEGER
      else {
        throw Problem.unavailable
      }
      return sqlite3_column_int64(query, 0)
    }
  }

  private func verify() throws {
    guard try Store(rootDirectory) == store, try integer("PRAGMA user_version") == 4 else {
      throw Problem.unavailable
    }
  }

  // Capture a fresh boundary for every follow-up, retaining the same
  // connection and profile for the lifetime of the conversation.
  func beginTurn() throws {
    try verify()
    lastID = try integer("SELECT coalesce(max(id), 0) FROM tasks")
    matched = nil
  }

  private static let lookup = """
    SELECT id, json_extract(CAST(record AS TEXT), '$.submission_id'),
           json_extract(CAST(record AS TEXT), '$.state'),
           json_extract(CAST(record AS TEXT), '$.title')
      FROM tasks
     WHERE id > ?1
       AND json_extract(CAST(record AS TEXT), '$.source') = 'typed'
       AND json_extract(CAST(record AS TEXT), '$.request') = ?2 COLLATE BINARY
     LIMIT 2
    """

  // nil means a pending task. An empty string means done, but the final
  // title may still be arriving in a later transaction.
  func completedTitle(for prompt: String) throws -> String? {
    try verify()
    return try statement(Self.lookup) { query in
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard sqlite3_bind_int64(query, 1, lastID) == SQLITE_OK,
        sqlite3_bind_text(query, 2, prompt, -1, copy) == SQLITE_OK
      else { throw Problem.unavailable }
      let status = sqlite3_step(query)
      if status == SQLITE_DONE && matched == nil { return nil }
      guard status == SQLITE_ROW, sqlite3_column_type(query, 0) == SQLITE_INTEGER else {
        throw Problem.ambiguous
      }
      func field(_ offset: Int32) throws -> String {
        guard sqlite3_column_type(query, offset) == SQLITE_TEXT,
          let bytes = sqlite3_column_text(query, offset)
        else { throw Problem.ambiguous }
        let count = Int(sqlite3_column_bytes(query, offset))
        guard count <= 8192,
          let value = String(
            bytes: UnsafeBufferPointer(start: bytes, count: count), encoding: .utf8)
        else { throw Problem.ambiguous }
        return value
      }
      let id = sqlite3_column_int64(query, 0)
      let submission = try field(1)
      let done = try field(2) == "done"
      let title = done && sqlite3_column_type(query, 3) != SQLITE_NULL ? try field(3) : ""
      guard !submission.isEmpty, sqlite3_step(query) == SQLITE_DONE else { throw Problem.ambiguous }
      if let matched, matched.id != id || !matched.submission.utf8.elementsEqual(submission.utf8) {
        throw Problem.ambiguous
      }
      matched = (id, submission)
      return done ? title : nil
    }
  }
}
