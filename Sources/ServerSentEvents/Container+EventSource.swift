import DependencyInjection

extension Container {
    // Unique: the event source holds nothing but the transport, which `Container.httpTransport`
    // already caches, so a new one per resolution costs a struct and shares the connection pool.
    /// The client that reads Server-Sent Events.
    ///
    /// Resolves to the production event source, which sends its requests through
    /// `Container.httpTransport`. Register a different event source to change how streams are read,
    /// or a `MockEventSource` in tests; to change only how requests are sent, register a transport.
    public static let eventSource = Factory { _EventSource() as EventSource }
}
