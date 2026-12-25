import Foundation

/// Monotonic generation counter for ignoring stale async completions.
///
/// Every new request or explicit cancellation advances the generation. Work
/// captures the value it started with and only publishes results while
/// `isCurrent(_:)` still holds, so a slow earlier response can never overwrite
/// newer state or revive a cancelled request.
struct RequestGeneration: Equatable {
    private(set) var value: UInt64 = 0

    @discardableResult
    mutating func advance() -> UInt64 {
        value &+= 1
        return value
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        generation == value
    }
}
