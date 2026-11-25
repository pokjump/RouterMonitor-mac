import Foundation

/// Minimal logging abstraction for RouterMonitorCore (thread-safe, Sendable).
public enum LogLevel: Int, Sendable, Comparable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug: "Debug"
        case .info: "Information"
        case .warning: "Warning"
        case .error: "Error"
        }
    }
}

public protocol RouterLogger: Sendable {
    func log(_ level: LogLevel, category: String, message: String, error: Error?)
}

public extension RouterLogger {
    func debug(_ category: String, _ message: String) {
        log(.debug, category: category, message: message, error: nil)
    }
    func info(_ category: String, _ message: String) {
        log(.info, category: category, message: message, error: nil)
    }
    func warning(_ category: String, _ message: String, error: Error? = nil) {
        log(.warning, category: category, message: message, error: error)
    }
    func error(_ category: String, _ message: String, error: Error? = nil) {
        log(.error, category: category, message: message, error: error)
    }
}

public struct NullRouterLogger: RouterLogger {
    public init() {}
    public func log(_ level: LogLevel, category: String, message: String, error: Error?) {}
}
