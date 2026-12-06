enum RouterLimits {
  static let requestBytes = 128 * 1024 * 1024
  static let reconstructedHistoryBytes = 128 * 1024 * 1024
  static let reconstructionMessage =
    "Response history exceeds Turnrail's \(reconstructedHistoryBytes / (1024 * 1024)) MiB reconstruction limit."
}

struct RouterRequestTooLarge: Error {}
