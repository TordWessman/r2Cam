import Foundation

/// A logger that can be injected into `R2CamLogger` to receive the SDK's log output.
public protocol R2Logger {
    func log(text: String)
}

/// A simple logger that writes to standard output using `print`.
public final class R2DebugLogger: R2Logger {
    public init() {}
    public func log(text: String) { print(text) }
}

/// Central logger used by the r2Cam SDK. Silent until a logger is injected with `add(_:)`.
public final class R2CamLogger: R2Logger {
    public static let shared = R2CamLogger()
    private let lock = NSLock()
    private var loggers: [R2Logger] = []

    public init() {}

    public func add(_ logger: R2Logger) {
        lock.lock(); loggers.append(logger); lock.unlock()
    }

    public func removeAll() {
        lock.lock(); loggers.removeAll(); lock.unlock()
    }

    public func log(text: String) {
        lock.lock(); let current = loggers; lock.unlock()
        current.forEach { $0.log(text: text) }
    }
}
