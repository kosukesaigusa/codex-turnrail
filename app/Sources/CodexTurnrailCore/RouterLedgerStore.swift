import Darwin
import Foundation
import SQLite3

/// Access is serialized by RouterLedger's owner and recursive locks.
final class RouterLedgerStore {
  private let db: OpaquePointer

  static func openLedger(root: URL) throws -> RouterLedgerStore {
    guard let path = realpath(root.path, nil) else {
      throw RouterFailure("Invalid ledger directory.")
    }
    defer { free(path) }
    let root = URL(filePath: String(cString: path))
    // Keep one authoritative path so a crash or downgrade cannot select a stale ledger.
    let file = root.appending(path: "ledger.json")
    var snapshot: [String: Any]?
    if FileManager.default.fileExists(atPath: file.path) {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      if try handle.read(upToCount: 16) == Data("SQLite format 3\0".utf8) {
        let store = try RouterLedgerStore(file)
        try store.query("PRAGMA user_version") { statement in
          guard sqlite3_column_int(statement, 0) == 2 else {
            throw RouterFailure("Unsupported routing ledger schema.")
          }
        }
        try store.recover()
        return store
      }
      snapshot = try RouterJSON.object(Data(contentsOf: file, options: .mappedIfSafe))
      guard snapshot?["schemaVersion"] as? Int == 1 else {
        throw RouterFailure("Unsupported routing ledger schema.")
      }
    }
    let staging = root.appending(path: ".ledger-" + UUID().uuidString)
    defer { unlink(staging.path) }
    try create(staging, snapshot: snapshot)
    guard rename(staging.path, file.path) == 0 else {
      throw RouterFailure("Could not install routing ledger.")
    }
    let directory = Darwin.open(root.path, O_RDONLY | O_NOFOLLOW)
    guard directory >= 0 else { throw RouterFailure("Could not open ledger directory.") }
    defer { close(directory) }
    guard fsync(directory) == 0 else { throw RouterFailure("Could not synchronize ledger.") }
    return try RouterLedgerStore(file)
  }

  private static func create(_ url: URL, snapshot: [String: Any]?) throws {
    let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw RouterFailure("Could not create routing ledger.") }
    close(fd)
    let store = try RouterLedgerStore(url)
    try store.transaction {
      try store.query("PRAGMA user_version = 2")
      try store.query(
        """
        CREATE TABLE entries (
          bucket TEXT NOT NULL, id TEXT NOT NULL, value TEXT NOT NULL,
          PRIMARY KEY (bucket, id)
        )
        """)
      if let snapshot {
        for bucket in ["bindings", "titles", "completed", "history", "requests", "failed"] {
          for (key, value) in try RouterJSON.map(snapshot, bucket) {
            try store.put(bucket, key, value)
          }
        }
      }
      try store.markUncertainTurns()
    }
  }

  private init(_ file: URL) throws {
    var handle: OpaquePointer?
    guard
      sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        == SQLITE_OK, let handle
    else {
      sqlite3_close(handle)
      throw RouterFailure("Could not open routing ledger.")
    }
    db = handle
    try query("PRAGMA synchronous = FULL")
    try query("PRAGMA trusted_schema = OFF")
  }

  deinit { sqlite3_close(db) }

  private func recover() throws {
    try transaction { try markUncertainTurns() }
  }

  private func markUncertainTurns() throws {
    try query(
      """
      INSERT INTO entries (bucket, id, value)
      SELECT 'failed', json_extract(value, '$.turn'), 'true' FROM entries
      WHERE bucket = 'requests' AND json_extract(value, '$.state') IN ('forwarding', 'retrying')
      ON CONFLICT(bucket, id) DO NOTHING
      """)
  }

  func transaction(_ body: () throws -> Void) throws {
    try query("BEGIN IMMEDIATE")
    do {
      try body()
      try query("COMMIT")
    } catch {
      if sqlite3_get_autocommit(db) == 0 { try query("ROLLBACK") }
      throw error
    }
  }

  func get(_ bucket: String, _ key: String) throws -> Any? {
    var result: Any?
    try query("SELECT value FROM entries WHERE bucket = ? AND id = ?", [bucket, key]) { row in
      guard let bytes = sqlite3_column_blob(row, 0) else {
        throw RouterFailure("Missing ledger value.")
      }
      let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
      result = try autoreleasepool { () throws -> Any in
        try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
      }
    }
    return result
  }

  func put(_ bucket: String, _ key: String, _ value: Any) throws {
    try autoreleasepool {
      let data = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
      try query(
        """
        INSERT INTO entries (bucket, id, value) VALUES (?, ?, ?)
        ON CONFLICT(bucket, id) DO UPDATE SET value = excluded.value
        """, [bucket, key, String(decoding: data, as: UTF8.self)])
    }
  }

  private func query(
    _ sql: String, _ values: [String] = [], row: ((OpaquePointer) throws -> Void)? = nil
  ) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw RouterFailure("Could not prepare routing ledger operation.")
    }
    defer { sqlite3_finalize(statement) }
    for (index, value) in values.enumerated() {
      guard
        sqlite3_bind_text(
          statement, Int32(index + 1), value, Int32(value.utf8.count),
          unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
      else { throw RouterFailure("Could not bind routing ledger value.") }
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: try row?(statement)
      case SQLITE_DONE: return
      default:
        throw RouterFailure("Routing ledger operation failed (SQLite \(sqlite3_errcode(db))).")
      }
    }
  }
}
