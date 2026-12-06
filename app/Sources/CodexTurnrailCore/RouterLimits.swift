enum RouterLimits {
  static let requestBytes = 128 * 1024 * 1024
  static let reconstructedHistoryBytes = 128 * 1024 * 1024
}

struct RouterRequestTooLarge: Error {}
