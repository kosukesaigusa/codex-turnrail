import Darwin
import Foundation
import Testing

@testable import CodexTurnrailCore

@Suite(.serialized)
struct RouterMemoryTests {
  @Test(.timeLimit(.minutes(3)))
  func largeImageHistoryContinuesWithoutExpandingTheReusedConnection() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try LargeHistoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts, connect: { _, _ in upstream },
      reportFailure: { Issue.record(RouterFailure($0)) })
    try runtime.ledger.bind("large-history/turn", account: accounts.first.account.id)
    try autoreleasepool {
      let image = String(repeating: "a", count: 9 * 1024 * 1024)
      let input = (0..<8).map {
        ["type": "custom_tool_call_output", "output": "data:image/png;base64,\($0)" + image]
      }
      try runtime.ledger.saveHistory(
        id: "large-history-previous",
        value: [
          "thread": "large-history", "input": input, "output": [[String: Any]](),
          "account": accounts.first.account.id.uuidString.lowercased(),
          "generation": upstream.generation,
        ])
    }
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    let body: [String: Any] = [
      "type": "response.create", "model": "gpt-5.6-luna",
      "previous_response_id": "large-history-previous",
      "input": [["type": "message", "content": "Continue compaction"]],
      "client_metadata": [
        "x-codex-turn-metadata": try RouterJSON.string([
          "thread_id": "large-history", "turn_id": "turn", "request_kind": "compaction",
        ])
      ],
    ]
    try client.send(RouterJSON.data(body))
    #expect(try client.receive()["type"] as? String == "response.created")
    #expect(try client.receive()["type"] as? String == "response.completed")
    #expect(upstream.sentPrevious == "large-history-previous")
    #expect(upstream.sentInputCount == 1)

    // A different account or connection must still receive the complete history.
    try autoreleasepool {
      let (input, previous) = try RouterRequest.expanded(
        body, thread: "large-history", ledger: runtime.ledger)
      #expect(input.count == 9)
      let switched = RouterRequest.payload(
        body, input: input, previous: previous, account: UUID(), generation: "new-connection")
      #expect(switched["previous_response_id"] == nil)
      #expect((switched["input"] as? [[String: Any]])?.count == 9)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func largeImageHistoryIsRestoredAfterTheConnectionChanges() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try LargeHistoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts, connect: { _, _ in upstream },
      reportFailure: { Issue.record(RouterFailure($0)) })
    try runtime.ledger.bind("large-reconnect/turn", account: accounts.first.account.id)
    try autoreleasepool {
      let image = String(repeating: "a", count: 9 * 1024 * 1024)
      let input = (0..<8).map {
        ["type": "custom_tool_call_output", "output": "data:image/png;base64,\($0)" + image]
      }
      try runtime.ledger.saveHistory(
        id: "large-reconnect-previous",
        value: [
          "thread": "large-reconnect", "input": input, "output": [[String: Any]](),
          "account": accounts.first.account.id.uuidString.lowercased(), "generation": "expired",
        ])
    }
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    let body: [String: Any] = [
      "type": "response.create", "model": "gpt-5.6-luna",
      "previous_response_id": "large-reconnect-previous",
      "input": [["type": "message", "content": "Continue compaction"]],
      "client_metadata": [
        "x-codex-turn-metadata": try RouterJSON.string([
          "thread_id": "large-reconnect", "turn_id": "turn", "request_kind": "compaction",
        ])
      ],
    ]
    try client.send(RouterJSON.data(body))
    #expect(try client.receive()["type"] as? String == "response.created")
    #expect(try client.receive()["type"] as? String == "response.completed")
    #expect(upstream.sentPrevious == nil)
    #expect(upstream.sentInputCount == 9)
  }

  @Test(.timeLimit(.minutes(3)), arguments: [true, false])
  func historyBeyondReconstructionLimitRequiresTheOriginalConnection(reused: Bool) throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try LargeHistoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts, connect: { _, _ in upstream })
    try runtime.ledger.bind("bounded-history/turn", account: accounts.first.account.id)
    try autoreleasepool {
      let image = String(repeating: "a", count: 8 * 1024 * 1024)
      let item = ["type": "custom_tool_call_output", "output": "data:image/png;base64," + image]
      try runtime.ledger.saveHistory(
        id: "bounded-history-previous",
        value: [
          "thread": "bounded-history", "input": Array(repeating: item, count: 17),
          "output": [[String: Any]](), "account": accounts.first.account.id.uuidString.lowercased(),
          "generation": reused ? upstream.generation : "expired",
        ])
    }
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    try client.send(
      RouterJSON.data([
        "type": "response.create", "model": "gpt-5.6-luna",
        "previous_response_id": "bounded-history-previous",
        "input": [["type": "message", "content": "Continue"]],
        "client_metadata": [
          "x-codex-turn-metadata": try RouterJSON.string([
            "thread_id": "bounded-history", "turn_id": "turn", "request_kind": "compaction",
          ])
        ],
      ]))
    let event = try client.receive()
    if reused {
      #expect(event["type"] as? String == "response.created")
      #expect(try client.receive()["type"] as? String == "response.completed")
      #expect(upstream.sentPrevious == "bounded-history-previous")
    } else {
      #expect(event["type"] as? String == "error")
      let error = try RouterJSON.map(event, "error")
      #expect(try RouterJSON.text(error, "message").contains("128 MiB reconstruction limit"))
      #expect(upstream.sentInputCount == 0)
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func repeatedLargeHistoryFingerprintsReleaseTemporaryItems() throws {
    let root = try RouterTestDirectory()
    let ledger = try RouterLedger(root: root.url)
    try autoreleasepool {
      let image = String(repeating: "a", count: 8 * 1024 * 1024)
      let item = ["type": "custom_tool_call_output", "output": "data:image/png;base64," + image]
      try ledger.saveHistory(
        id: "large-fingerprint-previous",
        value: [
          "thread": "large-fingerprint", "input": Array(repeating: item, count: 9),
          "output": [[String: Any]](),
        ])
    }
    let body: [String: Any] = [
      "type": "response.create", "previous_response_id": "large-fingerprint-previous",
      "input": [["type": "message", "content": "Continue"]],
    ]
    try autoreleasepool {
      let before = try footprint()
      var first: String?
      for iteration in 1...8 {
        let identity = try RouterRequest.fingerprint(
          body, thread: "large-fingerprint", ledger: ledger, turn: "large-fingerprint/turn")
        if let first {
          #expect(identity.fingerprint == first)
        } else {
          first = identity.fingerprint
        }
        #expect(identity.expandedInputBytes > 64 * 1024 * 1024)
        if iteration % 4 == 0 {
          try requireBoundedGrowth(
            before, label: "large history fingerprints", iteration: iteration)
        }
      }
    }
  }

  @Test(.timeLimit(.minutes(3)))
  func largeHTTPCompactionRequestReachesTheBoundAccount() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try LargeHistoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts,
      connect: { _, _ in fatalError("This test uses HTTP.") },
      connectHTTP: { _, _ in upstream },
      reportFailure: { Issue.record(RouterFailure($0)) })
    try runtime.ledger.bind("large-http/turn", account: accounts.first.account.id)
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryHTTPClient(runtime)
    defer { client.close() }
    try autoreleasepool {
      let image = String(repeating: "a", count: 10 * 1024 * 1024)
      let body: [String: Any] = [
        "model": "gpt-5.6-luna", "stream": true,
        "input": (0..<7).map {
          ["type": "custom_tool_call_output", "output": "data:image/png;base64,\($0)" + image]
        },
        "client_metadata": [
          "x-codex-turn-metadata": try RouterJSON.string([
            "thread_id": "large-http", "turn_id": "turn", "request_kind": "compaction",
          ])
        ],
      ]
      let data = try RouterJSON.data(body)
      #expect(data.count > 64 * 1024 * 1024)
      try client.send(data)
    }
    #expect(try client.headers().hasPrefix("HTTP/1.1 200 "))
    #expect(try client.event()["type"] as? String == "response.created")
    #expect(try client.event()["type"] as? String == "response.completed")
    #expect(upstream.sentInputCount == 7)
  }

  @Test(.timeLimit(.minutes(3)))
  func largeWebSocketCompactionRequestReachesTheBoundAccount() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try LargeHistoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts, connect: { _, _ in upstream },
      reportFailure: { Issue.record(RouterFailure($0)) })
    try runtime.ledger.bind("large-websocket/turn", account: accounts.first.account.id)
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    try autoreleasepool {
      let image = String(repeating: "a", count: 10 * 1024 * 1024)
      let body: [String: Any] = [
        "type": "response.create", "model": "gpt-5.6-luna",
        "input": (0..<7).map {
          ["type": "custom_tool_call_output", "output": "data:image/png;base64,\($0)" + image]
        },
        "client_metadata": [
          "x-codex-turn-metadata": try RouterJSON.string([
            "thread_id": "large-websocket", "turn_id": "turn", "request_kind": "compaction",
          ])
        ],
      ]
      let data = try RouterJSON.data(body)
      #expect(data.count > 64 * 1024 * 1024)
      try client.send(data)
    }
    #expect(try client.receive()["type"] as? String == "response.created")
    #expect(try client.receive()["type"] as? String == "response.completed")
    #expect(upstream.sentInputCount == 7)
  }

  @Test
  func oversizedHTTPRequestExplainsTheLocalLimit() throws {
    let root = try RouterTestDirectory()
    let runtime = try RouterRuntime(
      root: root.url, accounts: FixtureAccounts(root: root.url),
      connect: { _, _ in fatalError("An oversized request must not reach the model.") })
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryHTTPClient(runtime)
    defer { client.close() }
    try client.sendHeader(length: RouterLimits.requestBytes + 1)
    let headers = try client.headers()
    #expect(headers.hasPrefix("HTTP/1.1 400 "))
    let body = try RouterJSON.object(client.body(headers: headers))
    let error = try RouterJSON.map(body, "error")
    #expect(try RouterJSON.text(error, "message").contains("128 MiB"))
  }

  @Test
  func repeatedRequestsReleaseTemporaryDataWithoutClosingTheConnection() throws {
    let root = try RouterTestDirectory()
    let runtime = try RouterRuntime(
      root: root.url, accounts: FixtureAccounts(root: root.url),
      connect: { _, _ in fatalError("Prewarm must not contact a model.") },
      reportFailure: { Issue.record(RouterFailure($0)) })
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    let request = try autoreleasepool {
      try RouterJSON.data([
        "type": "response.create", "generate": false,
        "input": (0..<64).map {
          ["type": "message", "content": "synthetic-\($0)-" + String(repeating: "x", count: 2048)]
        },
        "client_metadata": [
          "x-codex-turn-metadata": try RouterJSON.string([
            "thread_id": "memory-prewarm", "request_kind": "prewarm",
          ])
        ],
      ])
    }
    try client.send(request)
    let initial = try client.receive()
    #expect(initial["type"] as? String == "response.created")
    #expect(try client.receive()["type"] as? String == "response.completed")
    let firstID = try RouterJSON.text(RouterJSON.map(initial, "response"), "id")
    let before = try footprint()
    for iteration in 1...256 {
      try client.send(request)
      #expect(try client.receive()["type"] as? String == "response.created")
      #expect(try client.receive()["type"] as? String == "response.completed")
      if iteration % 64 == 0 {
        try requireBoundedGrowth(before, label: "persistent requests", iteration: iteration)
      }
    }
    // The live metadata and content-addressed history must survive temporary-pool drainage.
    let history = try runtime.ledger.history(firstID, thread: "memory-prewarm")
    let input = try RouterJSON.array(history, "input")
    #expect(input.count == 64)
    #expect(try RouterJSON.text(input[63], "content").hasPrefix("synthetic-63-"))
  }

  @Test
  func streamingEventsReleaseTemporaryDataBeforeTheResponseCompletes() throws {
    let root = try RouterTestDirectory()
    let accounts = try FixtureAccounts(root: root.url)
    let upstream = try MemoryUpstream(account: accounts.first.account.id)
    let runtime = try RouterRuntime(
      root: root.url, accounts: accounts, connect: { _, _ in upstream },
      reportFailure: { Issue.record(RouterFailure($0)) })
    try runtime.ledger.bind("memory-stream/turn", account: accounts.first.account.id)
    runtime.start()
    defer { runtime.stop() }
    let client = try MemoryClient(runtime)
    defer { client.close() }
    let request = try autoreleasepool {
      try RouterJSON.data([
        "type": "response.create", "model": "gpt-5.6-luna",
        "input": [["type": "message", "content": "Synthetic memory fixture"]],
        "client_metadata": [
          "x-codex-turn-metadata": try RouterJSON.string([
            "thread_id": "memory-stream", "turn_id": "turn", "request_kind": "turn",
          ])
        ],
      ])
    }
    try client.send(request)
    #expect(try client.receive()["type"] as? String == "response.created")
    let before = try footprint()
    for iteration in 1...1024 {
      let event = try client.receive()
      #expect(event["type"] as? String == "response.output_text.delta")
      #expect((event["delta"] as? String)?.count == 256 * 1024)
      if iteration % 256 == 0 {
        try requireBoundedGrowth(before, label: "in-flight events", iteration: iteration)
      }
    }
    #expect(try client.receive()["type"] as? String == "response.completed")
    #expect(try runtime.ledger.bound("memory-stream/turn") == accounts.first.account.id)
  }

  @Test
  func repeatedHistoryReadsReleaseTemporaryDataWithinOneWorker() throws {
    let root = try RouterTestDirectory()
    let ledger = try RouterLedger(root: root.url)
    try autoreleasepool {
      try ledger.saveHistory(
        id: "memory-history",
        value: [
          "thread": "memory-history",
          "input": (0..<4).map {
            [
              "type": "message",
              "content": "synthetic-\($0)-" + String(repeating: "x", count: 65536),
            ]
          },
          "output": [[String: Any]](),
        ])
    }
    // Reproduce a worker that remains alive after each reconstructed history is consumed.
    try autoreleasepool {
      let before = try footprint()
      for iteration in 1...512 {
        let input = try RouterJSON.array(
          ledger.history("memory-history", thread: "memory-history"), "input")
        #expect(input.count == 4)
        #expect(try RouterJSON.text(input[3], "content").hasPrefix("synthetic-3-"))
        if iteration % 128 == 0 {
          try requireBoundedGrowth(before, label: "history reloads", iteration: iteration)
        }
      }
    }
  }

  private func requireBoundedGrowth(_ before: UInt64, label: String, iteration: Int) throws {
    let after = try footprint()
    let growth = after > before ? after - before : 0
    print("Router memory [\(label), \(iteration)]: growth \(growth / 1024 / 1024) MiB")
    // Leave room for concurrent small fixtures and allocator reuse; unbounded
    // autorelease retention exceeds this reserve well before the workload ends.
    try #require(growth < 96 * 1024 * 1024, "Temporary-data growth: \(growth) bytes")
  }

  private func footprint() throws -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    try #require(result == KERN_SUCCESS, "Could not measure the test process footprint.")
    return info.phys_footprint
  }
}

private final class LargeHistoryUpstream: RouterUpstream, @unchecked Sendable {
  let generation = "large-history-connection"
  let accountID: UUID
  private let lock = NSLock()
  private let events: [Data]
  private var cursor = 0
  private var previous: String?
  private var inputCount = 0

  init(account: UUID) throws {
    accountID = account
    events = try [
      RouterJSON.data(["type": "response.created", "response": ["id": "large-history-next"]]),
      RouterJSON.data(["type": "response.completed", "response": ["id": "large-history-next"]]),
    ]
  }

  var sentPrevious: String? { lock.withLock { previous } }
  var sentInputCount: Int { lock.withLock { inputCount } }
  func checkConnection() throws {}
  func send(_ data: Data) throws {
    let body = try RouterJSON.object(data)
    let count = try RouterJSON.array(body, "input").count
    lock.withLock {
      previous = body["previous_response_id"] as? String
      inputCount = count
    }
  }
  func receive() throws -> Data {
    try lock.withLock {
      guard cursor < events.count else { throw RouterFailure("No fixture event remains.") }
      defer { cursor += 1 }
      return events[cursor]
    }
  }
  func close() {}
}

private final class MemoryHTTPClient {
  private let socket: RouterSocket
  private let path: String

  init(_ runtime: RouterRuntime) throws {
    let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw RouterFailure("Could not create the HTTP fixture socket.") }
    socket = RouterSocket(descriptor)
    path = "/\(runtime.secret)/v1/responses"
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = runtime.listener.port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let status = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard status == 0 else { throw RouterFailure("Could not connect to the HTTP fixture router.") }
  }

  func sendHeader(length: Int) throws {
    try socket.write(
      Data("POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(length)\r\n\r\n".utf8))
  }

  func send(_ data: Data) throws {
    try sendHeader(length: data.count)
    try socket.write(data)
  }

  func headers() throws -> String {
    var data = Data()
    while !data.suffix(4).elementsEqual([13, 10, 13, 10]) {
      data.append(try socket.read(1))
      guard data.count <= 8192 else { throw RouterFailure("Invalid fixture HTTP headers.") }
    }
    return String(decoding: data, as: UTF8.self)
  }

  func event() throws -> [String: Any] {
    var data = Data()
    while !data.suffix(2).elementsEqual([10, 10]) {
      data.append(try socket.read(1))
      guard data.count <= 8192 else { throw RouterFailure("Invalid fixture SSE event.") }
    }
    guard data.starts(with: Data("data: ".utf8)) else {
      throw RouterFailure("Missing fixture SSE data.")
    }
    return try RouterJSON.object(data.dropFirst(6).dropLast(2))
  }

  func body(headers: String) throws -> Data {
    guard
      let line = headers.components(separatedBy: "\r\n").first(where: {
        $0.hasPrefix("Content-Length: ")
      }), let count = Int(line.dropFirst("Content-Length: ".count))
    else {
      throw RouterFailure("Missing fixture HTTP content length.")
    }
    return try socket.read(count)
  }
  func close() { socket.close() }
}

private final class MemoryClient {
  private let socket: RouterSocket

  init(_ runtime: RouterRuntime) throws {
    let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw RouterFailure("Could not create the fixture socket.") }
    socket = RouterSocket(descriptor)
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = runtime.listener.port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let status = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard status == 0 else { throw RouterFailure("Could not connect to the fixture router.") }
    try socket.write(
      Data(
        ("GET /\(runtime.secret)/v1/responses HTTP/1.1\r\nHost: 127.0.0.1\r\n"
          + "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n"
          + "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n").utf8))
    var headers = Data()
    while !headers.suffix(4).elementsEqual([13, 10, 13, 10]) {
      headers.append(try socket.read(1))
      guard headers.count <= 8192 else { throw RouterFailure("Invalid fixture handshake.") }
    }
    try #require(String(decoding: headers, as: UTF8.self).hasPrefix("HTTP/1.1 101 "))
  }

  func send(_ data: Data) throws {
    try autoreleasepool {
      var frame = Data([0x81])
      if data.count < 126 {
        frame.append(0x80 | UInt8(data.count))
      } else if data.count <= 65535 {
        frame.append(0x80 | 126)
        frame.append(contentsOf: [UInt8(data.count >> 8), UInt8(data.count & 255)])
      } else {
        frame.append(0x80 | 127)
        for shift in stride(from: 56, through: 0, by: -8) {
          frame.append(UInt8((UInt64(data.count) >> shift) & 255))
        }
      }
      let mask: [UInt8] = [1, 2, 3, 4]
      frame.append(contentsOf: mask)
      try socket.write(frame)
      var offset = 0
      while offset < data.count {
        let end = min(offset + 1024 * 1024, data.count)
        var chunk = data.subdata(in: offset..<end)
        chunk.withUnsafeMutableBytes { buffer in
          guard let bytes = buffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
          for index in 0..<buffer.count { bytes[index] ^= mask[(offset + index) % 4] }
        }
        try socket.write(chunk)
        offset = end
      }
    }
  }

  func receive() throws -> [String: Any] {
    try autoreleasepool {
      let prefix = [UInt8](try socket.read(2))
      try #require(prefix[0] == 0x81 && prefix[1] & 0x80 == 0)
      var length = UInt64(prefix[1] & 127)
      if length == 126 {
        length = try socket.read(2).reduce(0) { ($0 << 8) | UInt64($1) }
      } else if length == 127 {
        length = try socket.read(8).reduce(0) { ($0 << 8) | UInt64($1) }
      }
      try #require(length <= 64 * 1024 * 1024)
      return try RouterJSON.object(socket.read(Int(length)))
    }
  }

  func close() { socket.close() }
}

private final class MemoryUpstream: RouterUpstream, @unchecked Sendable {
  let generation = "memory-fixture"
  let accountID: UUID
  private let lock = NSLock()
  private let created: Data
  private let delta: Data
  private let completed: Data
  private var cursor = 0
  private var closed = false

  init(account: UUID) throws {
    accountID = account
    created = try RouterJSON.data([
      "type": "response.created", "response": ["id": "memory-response"],
    ])
    delta = try RouterJSON.data([
      "type": "response.output_text.delta", "delta": String(repeating: "x", count: 256 * 1024),
    ])
    completed = try RouterJSON.data([
      "type": "response.completed", "response": ["id": "memory-response"],
    ])
  }

  func checkConnection() throws {}
  func send(_ data: Data) throws {}

  func receive() throws -> Data {
    try lock.withLock {
      guard !closed else { throw RouterFailure("The fixture connection closed.") }
      defer { cursor += 1 }
      switch cursor {
      case 0: return created
      case 1...1024: return delta
      case 1025: return completed
      default: throw RouterFailure("The fixture has no more events.")
      }
    }
  }

  func close() { lock.withLock { closed = true } }
}
