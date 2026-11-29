/// One event of a `text/event-stream` response: its type, data, ID and reconnection interval.
///
/// ```swift
/// let event = Event(data: "hello")
/// event.type  // "message"
/// ```
public struct Event: Hashable, Sendable {
    /// The event's type, from its `event:` field, or `"message"` when the field is absent.
    public var type: String
    /// The event's data: its `data:` lines joined with line feeds.
    public var data: String
    /// The last event ID when the event was dispatched, or `nil` when it was empty. It comes from
    /// the most recent `id:` field, which may belong to an earlier event of the stream.
    public var id: String?
    /// The reconnection interval from a `retry:` field of this event, or `nil` when it has none.
    public var retry: Duration?

    /// An event of the given type, data, ID and reconnection interval.
    ///
    /// - Parameters:
    ///   - type: The event's type. `"message"` unless given.
    ///   - data: The event's data. Empty unless given.
    ///   - id: The event's ID, or `nil` for none.
    ///   - retry: The reconnection interval the event sets, or `nil` for none.
    public init(type: String = "message", data: String = "", id: String? = nil, retry: Duration? = nil) {
        self.type = type
        self.data = data
        self.id = id
        self.retry = retry
    }
}
