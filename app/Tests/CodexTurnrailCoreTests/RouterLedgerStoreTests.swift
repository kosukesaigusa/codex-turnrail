import Foundation
import Testing

@testable import CodexTurnrailCore

struct RouterLedgerStoreTests {
  @Test
  func migrationPreservesRecordsAndStopsUncertainTurns() throws {
    let root = try RouterTestDirectory()
    let file = root.url.appending(path: "ledger.json")
    let account = UUID()
    let id = account.uuidString.lowercased()
    let snapshot: [String: Any] = [
      "schemaVersion": 1,
      "bindings": ["thread/turn": id, "thread/unknown": id],
      "titles": ["thread": ["cwd": root.url.path, "account": id]],
      "completed": ["thread": id],
      "failed": ["thread/failed": true],
      "requests": [
        "done": ["turn": "thread/turn", "state": "completed"],
        "pending": ["turn": "thread/unknown", "state": "forwarding"],
      ],
      "history": ["first": ["thread": "thread", "input": [], "output": []]],
    ]
    try RouterJSON.writePrivate(RouterJSON.data(snapshot), to: file)
    for _ in 0..<2 {
      let ledger = try RouterLedger(root: root.url)
      #expect(try ledger.bound("thread/turn") == account)
      #expect(try ledger.title("thread") == account)
      #expect(try ledger.completedAccount("thread") == account)
      #expect(throws: RouterFailure.self) { try ledger.bound("thread/failed") }
      #expect(throws: RouterFailure.self) { try ledger.bound("thread/unknown") }
      #expect(throws: RouterFailure.self) { try ledger.begin("done", turn: "thread/turn") }
      #expect(try ledger.history("first", thread: "thread")["thread"] as? String == "thread")
    }
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect(attributes[.posixPermissions] as? Int == 0o600)
  }

  @Test
  func failedMigrationLeavesOriginalSnapshotIntact() throws {
    let root = try RouterTestDirectory()
    let file = root.url.appending(path: "ledger.json")
    let data = try RouterJSON.data(["schemaVersion": 1, "bindings": ["thread/turn": "id"]])
    try RouterJSON.writePrivate(data, to: file)
    #expect(throws: RouterFailure.self) { try RouterLedger(root: root.url) }
    #expect(try Data(contentsOf: file) == data)
  }

  @Test
  func failedCompletionRollsBackHistoryAndSuccessfulCompletionSurvivesRestart() throws {
    let root = try RouterTestDirectory()
    let history: [String: Any] = ["thread": "thread", "input": [], "output": []]
    do {
      let ledger = try RouterLedger(root: root.url)
      try ledger.bind("thread/turn", account: UUID())
      try ledger.begin("request", turn: "thread/turn")
      #expect(throws: RouterFailure.self) {
        try ledger.complete("missing", turn: "thread/turn", response: "response", history: history)
      }
      #expect(throws: RouterFailure.self) { try ledger.history("response", thread: "thread") }
      try ledger.complete("request", turn: "thread/turn", response: "response", history: history)
    }
    let ledger = try RouterLedger(root: root.url)
    #expect(try ledger.bound("thread/turn") != nil)
    #expect(throws: RouterFailure.self) { try ledger.begin("request", turn: "thread/turn") }
    #expect(try ledger.history("response", thread: "thread")["thread"] as? String == "thread")
  }
}
