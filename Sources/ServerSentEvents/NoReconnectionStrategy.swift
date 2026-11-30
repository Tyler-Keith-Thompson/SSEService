// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

/// Never reconnects: the sequence ends with its first stream, for a response that is complete when
/// its body ends, such as a reply streamed to one `POST`.
///
/// Spell it ``ReconnectionStrategy/never``.
public struct NoReconnectionStrategy: ReconnectionStrategy, Hashable {
    /// A strategy that never reconnects.
    public init() {}

    /// Always `nil`: the sequence stops.
    ///
    /// - Parameters:
    ///   - attempt: Not used.
    ///   - reconnectionTime: Not used.
    /// - Returns: `nil`.
    public func delay(forAttempt attempt: Int, reconnectionTime: Duration?) -> Duration? {
        nil
    }
}

extension ReconnectionStrategy where Self == NoReconnectionStrategy {
    /// Never reconnects: the sequence ends when its first body ends, and throws the error of a
    /// connection that fails.
    public static var never: NoReconnectionStrategy {
        NoReconnectionStrategy()
    }
}

#endif
