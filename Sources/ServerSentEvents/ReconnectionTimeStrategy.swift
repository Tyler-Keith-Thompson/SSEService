// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

/// Waits the server's reconnection time before every reconnect, or a default when the server
/// hasn't set one, and never stops: the behavior the WHATWG HTML standard gives an event source.
///
/// Spell it ``ReconnectionStrategy/reconnectionTime`` (a default of 3 seconds) or
/// ``ReconnectionStrategy/reconnectionTime(default:)``.
public struct ReconnectionTimeStrategy: ReconnectionStrategy, Hashable {
    /// The wait when no stream has sent a `retry:` field.
    public let defaultReconnectionTime: Duration

    /// A strategy that waits the server's reconnection time, else a default.
    ///
    /// - Parameter defaultReconnectionTime: The wait when no stream has sent a `retry:` field.
    ///   One of zero or less reconnects at once.
    public init(default defaultReconnectionTime: Duration) {
        self.defaultReconnectionTime = defaultReconnectionTime
    }

    /// The server's reconnection time, or the default when it has set none, whatever the attempt.
    ///
    /// - Parameters:
    ///   - attempt: Not used: the wait doesn't grow.
    ///   - reconnectionTime: The server's reconnection time, if it has set one.
    /// - Returns: `reconnectionTime`, else ``defaultReconnectionTime``; never `nil`.
    public func delay(forAttempt attempt: Int, reconnectionTime: Duration?) -> Duration? {
        reconnectionTime ?? defaultReconnectionTime
    }
}

extension ReconnectionStrategy where Self == ReconnectionTimeStrategy {
    /// Waits the server's reconnection time before every reconnect, or 3 seconds when it hasn't
    /// set one, and never stops. An event source's default.
    public static var reconnectionTime: ReconnectionTimeStrategy {
        ReconnectionTimeStrategy(default: .seconds(3))
    }

    /// Waits the server's reconnection time before every reconnect, or a default when it hasn't
    /// set one, and never stops.
    ///
    /// - Parameter defaultReconnectionTime: The wait when no stream has sent a `retry:` field.
    ///   One of zero or less reconnects at once.
    /// - Returns: The strategy.
    public static func reconnectionTime(default defaultReconnectionTime: Duration) -> ReconnectionTimeStrategy {
        ReconnectionTimeStrategy(default: defaultReconnectionTime)
    }
}

#endif
