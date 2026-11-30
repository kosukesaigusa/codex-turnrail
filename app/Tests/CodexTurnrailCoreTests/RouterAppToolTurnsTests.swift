import Foundation
import Testing

@testable import CodexTurnrailCore

struct RouterAppToolTurnsTests {
  private let cases: [(RouterAdmittedTurnTrigger, String)] = [
    (.appToolCreateThread, "create_thread"),
    (.appToolSendMessage, "send_message_to_thread"),
  ]

  @Test
  func appToolTurnsBindTheConfirmedDestinationAndKeepItsAccount() throws {
    for (trigger, tool) in cases {
      let root = try RouterTestDirectory()
      let accounts = try FixtureAccounts(root: root.url)
      let runtime = try makeRuntime(root.url, accounts)
      defer { runtime.stop() }
      try load(
        runtime, method: trigger == .appToolCreateThread ? "thread/start" : "thread/resume",
        cwd: root.url.path)
      try runtime.ledger.bind("parent/parent-turn", account: accounts.first.account.id)
      accounts.choose(accounts.second.account.id)
      try admit(runtime, trigger: trigger, tool: tool, cwd: nil)
      try acknowledge(runtime, turn: "confirmed")
      let metadata = request(trigger: trigger, turn: "confirmed")
      try runtime.bindAdmittedTurn(metadata)
      accounts.choose(accounts.first.account.id)
      #expect(
        try RouterRequest.binding(metadata, ledger: runtime.ledger).1 == accounts.second.account.id)
      try runtime.bindAdmittedTurn(metadata)
      #expect(accounts.selections == 1)
    }
  }

  @Test
  func appToolTurnsRequireTheMatchingToolAndConfirmedTurn() throws {
    for (trigger, tool) in cases {
      let root = try RouterTestDirectory()
      let accounts = try FixtureAccounts(root: root.url)
      let runtime = try makeRuntime(root.url, accounts)
      defer { runtime.stop() }
      try load(runtime, method: "thread/start", cwd: root.url.path)
      let other = trigger == .appToolCreateThread ? "send_message_to_thread" : "create_thread"
      let invalid: [[String: Any]] = [
        ["input": [Any](), "toolOutput": NSNull()],
        ["input": [Any](), "toolOutput": ["name": other, "namespace": "codex_app"]],
        ["input": [Any](), "toolOutput": ["name": tool, "namespace": "other"]],
        [
          "input": [["type": "text", "text": "Unexpected"]],
          "toolOutput": ["name": tool, "namespace": "codex_app"],
        ],
      ]
      for parameters in invalid {
        var params = parameters
        params["threadId"] = "destination"
        params["turnTrigger"] = trigger.rawValue
        try runtime.observeRequest(["id": "invalid", "method": "turn/start", "params": params])
        try runtime.observeResponse(["id": "invalid", "result": ["turn": ["id": "turn"]]])
        #expect(throws: (any Error).self) {
          try runtime.bindAdmittedTurn(request(trigger: trigger, turn: "turn"))
        }
      }
      #expect(accounts.selections == 0)
      try admit(runtime, trigger: trigger, tool: tool, cwd: nil)
      try acknowledge(runtime, turn: "confirmed")
      #expect(throws: (any Error).self) {
        try runtime.bindAdmittedTurn(request(trigger: trigger, turn: "other"))
      }
      var otherThread = request(trigger: trigger, turn: "confirmed")
      otherThread["thread_id"] = "other"
      #expect(throws: (any Error).self) {
        try runtime.bindAdmittedTurn(otherThread)
      }
      let mismatched: RouterAdmittedTurnTrigger =
        trigger == .appToolCreateThread ? .appToolSendMessage : .appToolCreateThread
      #expect(throws: (any Error).self) {
        try runtime.bindAdmittedTurn(request(trigger: mismatched, turn: "confirmed"))
      }
      #expect(try runtime.ledger.bound("destination/confirmed") == nil)
      try runtime.bindAdmittedTurn(request(trigger: trigger, turn: "confirmed"))
      #expect(try runtime.ledger.bound("destination/confirmed") == accounts.first.account.id)
      #expect(accounts.selections == 1)
    }
  }

  @Test
  func appToolTurnsUseTheExplicitDirectoryAndRecoverAdmissionForCompaction() throws {
    for (trigger, tool) in cases {
      let root = try RouterTestDirectory()
      let accounts = try FixtureAccounts(root: root.url)
      let runtime = try makeRuntime(root.url, accounts)
      defer { runtime.stop() }
      let previous = root.url.appending(path: "previous")
      try RouterJSON.privateDirectory(previous)
      try load(runtime, method: "thread/resume", cwd: previous.path)
      try admit(runtime, trigger: trigger, tool: tool, cwd: root.url.path)
      try runtime.observeResponse(["id": "app-tool", "error": ["code": -1]])
      #expect(throws: (any Error).self) {
        try runtime.bindAdmittedTurn(request(trigger: trigger, turn: "rejected"))
      }
      try admit(runtime, trigger: trigger, tool: tool, cwd: root.url.path)
      try acknowledge(runtime, turn: "compact")
      _ = try runtime.hook([
        "hook_event_name": "PreCompact", "session_id": "destination", "turn_id": "compact",
      ])
      try runtime.bindAdmittedTurn(request(trigger: trigger, turn: "compact"))
      #expect(try runtime.ledger.bound("destination/compact") == accounts.first.account.id)
      #expect(accounts.selections == 1)
    }
  }

  @Test
  func messageSteeredIntoAnActiveTurnKeepsItsBindingAndClearsAdmission() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let runtime = try makeRuntime(root.url, accounts)
    defer { runtime.stop() }
    try load(runtime, method: "thread/resume", cwd: root.url.path)
    try runtime.ledger.bind("destination/active", account: accounts.first.account.id)
    accounts.choose(accounts.second.account.id)
    try admit(runtime, trigger: .appToolSendMessage, tool: "send_message_to_thread", cwd: nil)
    try acknowledge(runtime, turn: "active")
    let active: [String: Any] = [
      "thread_id": "destination", "turn_id": "active", "turn_trigger": "composer",
      "request_kind": "turn",
    ]
    try runtime.bindAdmittedTurn(active)
    #expect(
      try RouterRequest.binding(active, ledger: runtime.ledger).1 == accounts.first.account.id)
    try runtime.observeResponse([
      "method": "turn/completed",
      "params": ["threadId": "destination", "turn": ["id": "active"]],
    ])
    try admit(runtime, trigger: .appToolSendMessage, tool: "send_message_to_thread", cwd: nil)
    try acknowledge(runtime, turn: "next")
    try runtime.bindAdmittedTurn(request(trigger: .appToolSendMessage, turn: "next"))
    #expect(try runtime.ledger.bound("destination/next") == accounts.second.account.id)
    #expect(accounts.selections == 1)
  }

  private func makeRuntime(_ root: URL, _ accounts: FixtureAccounts) throws -> RouterRuntime {
    try RouterRuntime(root: root, accounts: accounts) { _, _ in
      fatalError("This fixture does not contact a model.")
    }
  }

  private func load(_ runtime: RouterRuntime, method: String, cwd: String) throws {
    try runtime.observeRequest([
      "id": "load", "method": method, "params": ["threadId": "destination"],
    ])
    try runtime.observeResponse([
      "id": "load", "result": ["thread": ["id": "destination", "cwd": cwd]],
    ])
  }

  private func admit(
    _ runtime: RouterRuntime, trigger: RouterAdmittedTurnTrigger, tool: String, cwd: String?
  ) throws {
    var params: [String: Any] = [
      "threadId": "destination", "turnTrigger": trigger.rawValue, "input": [Any](),
      "toolOutput": ["name": tool, "namespace": "codex_app", "output": "Run"],
    ]
    if let cwd { params["cwd"] = cwd }
    try runtime.observeRequest(["id": "app-tool", "method": "turn/start", "params": params])
  }

  private func acknowledge(_ runtime: RouterRuntime, turn: String) throws {
    try runtime.observeResponse(["id": "app-tool", "result": ["turn": ["id": turn]]])
  }

  private func request(trigger: RouterAdmittedTurnTrigger, turn: String) -> [String: Any] {
    [
      "thread_id": "destination", "turn_id": turn, "turn_trigger": trigger.rawValue,
      "thread_source": "agent_created_thread", "parent_thread_id": "parent",
      "parent_turn_id": "parent-turn", "request_kind": "turn",
    ]
  }
}
