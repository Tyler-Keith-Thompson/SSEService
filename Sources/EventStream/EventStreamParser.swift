/// Parses `text/event-stream` bytes into events, following the interpretation rules of the WHATWG
/// HTML standard's "Server-sent events" section.
///
/// A parser holds the state an event source keeps between streams: the last event ID and the
/// reconnection time. Each call to ``parse(_:)`` reads one complete stream.
///
/// ```swift
/// var parser = EventStreamParser()
/// let events = parser.parse(Array("data: hello\n\n".utf8))
/// events  // [Event(data: "hello")]
/// ```
public struct EventStreamParser: Hashable, Sendable {
    /// The last event ID: the value of the most recent `id:` field before a blank line, or empty
    /// when the stream has set none. A reconnect sends it in `Last-Event-ID`.
    public private(set) var lastEventID: String = ""
    /// The reconnection time from the most recent valid `retry:` field, or `nil` when no stream has
    /// set one.
    public private(set) var reconnectionTime: Duration?

    /// A parser with no last event ID and no reconnection time.
    public init() {}

    /// The events of one complete stream, in the order they appear.
    ///
    /// The bytes are decoded as UTF-8, with invalid sequences replaced by U+FFFD and one leading
    /// byte order mark removed. A line ends at CR, LF or CRLF. A blank line dispatches the event
    /// built since the previous one, unless it has no `data:` field. Input after the last blank
    /// line is discarded, as at the end of a stream.
    ///
    /// - Parameter bytes: The whole stream, as UTF-8.
    /// - Returns: The events dispatched, in order.
    /// - Complexity: O(*n*), where *n* is the number of bytes.
    public mutating func parse(_ bytes: some Collection<UInt8>) -> [Event] {
        var block = Block(lastEventID: "")
        var events: [Event] = []
        for line in Lines(bytes.droppingByteOrderMark) {
            if line.isEmpty {
                lastEventID = block.lastEventID
                if let event = block.event {
                    events.append(event)
                }
                block = Block(lastEventID: block.lastEventID)
            } else if let retry = block.process(line) {
                reconnectionTime = retry
            }
        }
        return events
    }
}

/// The buffers of the event being built: the spec's data, event type and last event ID buffers,
/// and the `retry:` field seen since the last blank line.
private struct Block {
    var lastEventID: String
    var type = ""
    var data = ""
    var hasData = false
    var retry: Duration?

    /// The dispatched event, or `nil` when no `data:` field came.
    var event: Event? {
        guard hasData else { return nil }
        return Event(type: type.isEmpty ? "message" : type, data: data, id: lastEventID.isEmpty ? nil : lastEventID, retry: retry)
    }

    /// Applies one line that isn't blank, returning the reconnection time it sets, if any.
    mutating func process(_ line: Slice<some Collection<UInt8>>) -> Duration? {
        guard line.first != .colon else { return nil }
        let colon = line.firstIndex(of: .colon)
        let name = line[..<(colon ?? line.endIndex)]
        var value = colon.map { line[line.index(after: $0)...] } ?? line[line.endIndex...]
        if value.first == .space {
            value = value.dropFirst()
        }
        switch String(decoding: name, as: UTF8.self) {
        case "event":
            type = String(decoding: value, as: UTF8.self)
        case "data":
            if hasData { data.append("\n") }
            data.append(String(decoding: value, as: UTF8.self))
            hasData = true
        case "id" where !value.contains(.null):
            lastEventID = String(decoding: value, as: UTF8.self)
        case "retry":
            guard let milliseconds = value.milliseconds else { return nil }
            retry = .milliseconds(milliseconds)
            return retry
        default:
            break
        }
        return nil
    }
}

/// The lines of a buffer, each without its terminator. A line ends at CR, LF or CRLF; text after
/// the last terminator is not a line.
private struct Lines<Base: Collection<UInt8>>: Sequence, IteratorProtocol {
    let base: Base
    var position: Base.Index

    init(_ base: Base) {
        self.base = base
        self.position = base.startIndex
    }

    mutating func next() -> Slice<Base>? {
        guard let end = base[position...].firstIndex(where: \.isLineTerminator) else { return nil }
        let line = Slice(base: base, bounds: position ..< end)
        position = base.index(after: end)
        if base[end] == .carriageReturn, position != base.endIndex, base[position] == .lineFeed {
            position = base.index(after: position)
        }
        return line
    }
}

extension UInt8 {
    fileprivate static let null: UInt8 = 0x00
    fileprivate static let lineFeed: UInt8 = 0x0A
    fileprivate static let carriageReturn: UInt8 = 0x0D
    fileprivate static let space: UInt8 = 0x20
    fileprivate static let colon: UInt8 = 0x3A

    fileprivate var isLineTerminator: Bool { self == .lineFeed || self == .carriageReturn }
    fileprivate var isASCIIDigit: Bool { (0x30 ... 0x39).contains(self) }
}

extension Collection<UInt8> {
    /// The bytes without one leading UTF-8 byte order mark.
    fileprivate var droppingByteOrderMark: SubSequence {
        starts(with: [0xEF, 0xBB, 0xBF]) ? dropFirst(3) : self[...]
    }

    /// The value of a `retry:` field: ASCII digits read in base ten, or `nil` when it is empty,
    /// holds anything else, or exceeds `Int64`.
    fileprivate var milliseconds: Int64? {
        guard !isEmpty, allSatisfy(\.isASCIIDigit) else { return nil }
        return Int64(String(decoding: self, as: UTF8.self))
    }
}
