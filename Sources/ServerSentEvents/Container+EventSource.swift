import DependencyInjection

extension Container {
    // Unique: the event source holds only the transport, which `Container.httpTransport` already
    // caches, and the clock, which keeps no state, so a new one per resolution costs a struct and
    // shares the connection pool.
    /// The client that reads Server-Sent Events.
    ///
    /// Resolves to the production event source, which sends its requests through
    /// `Container.httpTransport` and waits between connections on `Container.eventSourceClock`.
    /// Register a different event source to change how streams are read, or a `MockEventSource` in
    /// tests; to change only how requests are sent, register a transport.
    public static let eventSource = Factory { _EventSource() as EventSource }
}
