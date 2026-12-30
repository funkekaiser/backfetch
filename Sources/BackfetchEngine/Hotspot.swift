import Dispatch
import Network
import Synchronization

/// Knows whether this Mac is online only through a hotspot, for as long as it exists.
public final class Hotspot: Sendable {
    private let monitor = NWPathMonitor()
    /// Nil until macOS has answered.
    private let answer = Mutex<Bool?>(nil)
    private let hasAnswered = DispatchSemaphore(value: 0)

    /// Asks macOS from now on.
    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            // With a cable next to it, macOS uses that, and the path is not expensive.
            self?.answer.withLock { $0 = path.status == .satisfied && path.isExpensive }
            self?.hasAnswered.signal()
        }
        monitor.start(queue: DispatchQueue(label: "Hotspot"))
    }

    deinit { monitor.cancel() }

    /// Whether macOS calls the connection expensive at the moment. False if that is not known, because a backup too many
    /// is better than none.
    @Sendable public func isInUse() -> Bool {
        if let answer = answer.withLock({ $0 }) { return answer }
        // It usually takes a few milliseconds. Waits only once.
        _ = hasAnswered.wait(timeout: .now() + 5)
        hasAnswered.signal()
        return answer.withLock { $0 } ?? false
    }
}
