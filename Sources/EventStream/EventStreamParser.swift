/// Parses `text/event-stream` bytes into events as they arrive, following the interpretation rules
/// of the WHATWG HTML standard's "Server-sent events" section.
///
/// Feed a stream to ``parse(_:)`` in chunks of any size, split anywhere: each call returns the
/// events its bytes complete, as soon as their dispatching blank line arrives. A line cut off by
/// the end of a chunk, a multi-byte character split between chunks and a byte order mark spread
/// over the first chunks are held until the rest comes. ``finish()`` ends the stream, so the next
/// chunk starts a new one.
///
/// A parser also holds the state an event source keeps between streams: the last event ID and the
/// reconnection time.
///
/// ```swift
/// var parser = EventStreamParser()
/// try parser.parse(Array("data: hel".utf8))  // []
/// try parser.parse(Array("lo\n\n".utf8))     // [Event(data: "hello")]
/// parser.finish()
/// ```
public struct EventStreamParser: Hashable, Sendable {
    /// The last event ID: the value of the most recent `id:` field before a blank line, or empty
    /// when the stream has set none. A reconnect sends it in `Last-Event-ID`.
    public private(set) var lastEventID: String = ""
    /// The reconnection time from the most recent valid `retry:` field, or `nil` when no stream has
    /// set one.
    public private(set) var reconnectionTime: Duration?
    /// The most bytes a line may hold, not counting its terminator, or `nil` for no limit.
    public let maximumLineLength: Int?

    /// The bytes of the line not yet ended, or, at the start of a stream, the part of a byte order
    /// mark seen so far.
    private var line: [UInt8] = []
    /// The event being built since the last blank line.
    private var block: Block
    /// Whether the last line ended at a CR, so a LF that starts the next chunk belongs to it.
    private var skipsLineFeed = false
    /// Whether the stream's first bytes may still be a byte order mark.
    private var isAtStreamStart = true

    /// A parser with a last event ID to start from, no reconnection time and, optionally, a limit
    /// on the length of a line.
    ///
    /// - Parameters:
    ///   - lastEventID: The last event ID before the first stream, such as one an earlier
    ///     connection saved, which events without an `id:` field carry until a stream sets another.
    ///     Empty by default, for none.
    ///   - maximumLineLength: The most bytes a line may hold, not counting its terminator, or `nil`
    ///     (the default) for no limit. Set one when the server isn't trusted: without it, a stream
    ///     that never ends a line is held in memory without bound.
    public init(lastEventID: String = "", maximumLineLength: Int? = nil) {
        self.lastEventID = lastEventID
        self.maximumLineLength = maximumLineLength
        block = Block(lastEventID: lastEventID)
    }

    /// Reads the next chunk of the stream, returning the events it completes, in order.
    ///
    /// The bytes are decoded as UTF-8, with invalid sequences replaced by U+FFFD and one leading
    /// byte order mark removed. A line ends at CR, LF or CRLF; a CR ends its line at once, and a
    /// LF right after it, even at the start of the next chunk, ends nothing more. A blank line
    /// dispatches the event built since the previous one, unless it has no `data:` field. Bytes
    /// after the chunk's last line terminator are kept for the next chunk.
    ///
    /// - Parameter chunk: The next bytes of the stream, as UTF-8. It may be empty.
    /// - Returns: The events dispatched by this chunk's blank lines, in order.
    /// - Throws: ``LineTooLong`` as soon as a line, ended or not, holds more bytes than
    ///   ``maximumLineLength``. A stream's first bytes count only once a byte shows they aren't a
    ///   byte order mark. The stream is then finished, as ``finish()`` does, and the events this
    ///   chunk dispatched before that line are discarded with it; ``parse(_:into:)`` keeps
    ///   them.
    /// - Complexity: O(*n*), where *n* is the number of bytes in the chunk and the line it
    ///   continues.
    public mutating func parse(_ chunk: some Collection<UInt8>) throws(LineTooLong) -> [Event] {
        var events: [Event] = []
        try parse(chunk, into: &events)
        return events
    }

    /// Reads the next chunk of the stream, appending the events it completes to `events`, in order.
    ///
    /// The events dispatched before a line that is too long stay in `events` when it throws, so
    /// they can still be delivered before the stream ends.
    ///
    /// - Parameters:
    ///   - chunk: The next bytes of the stream, as UTF-8. It may be empty.
    ///   - events: Where the events dispatched by this chunk's blank lines are appended.
    /// - Throws: ``LineTooLong``, as ``parse(_:)`` does.
    /// - Complexity: O(*n*), as ``parse(_:)``.
    public mutating func parse(_ chunk: some Collection<UInt8>, into events: inout [Event]) throws(LineTooLong) {
        var rest = chunk[...]
        if isAtStreamStart {
            consumeByteOrderMark(from: &rest)
        }
        while true {
            if skipsLineFeed, let first = rest.first {
                skipsLineFeed = false
                if first == .lineFeed { rest = rest.dropFirst() }
            }
            guard let end = rest.firstIndex(where: \.isLineTerminator) else { break }
            // A line that lies wholly in this chunk is read in place; only one that began in an
            // earlier chunk is copied into `line` first.
            let event: Event?
            if line.isEmpty {
                try checkLength(rest.distance(from: rest.startIndex, to: end))
                event = interpret(rest[..<end])
            } else {
                line.append(contentsOf: rest[..<end])
                try checkLength(line.count)
                event = interpret(line)
                line.removeAll(keepingCapacity: true)
            }
            if let event { events.append(event) }
            skipsLineFeed = rest[end] == .carriageReturn
            rest = rest[rest.index(after: end)...]
        }
        line.append(contentsOf: rest)
        // At the stream's start, `line` may hold only the part of a byte order mark seen so far,
        // which isn't part of any line.
        if !isAtStreamStart {
            try checkLength(line.count)
        }
    }

    /// Throws, finishing the stream, when a line of `length` bytes is longer than the limit.
    private mutating func checkLength(_ length: Int) throws(LineTooLong) {
        guard let maximumLineLength, length > maximumLineLength else { return }
        finish()
        throw LineTooLong()
    }

    /// Ends the stream: discards the line not yet ended and the event not yet dispatched, so the
    /// next chunk starts a new stream.
    ///
    /// ``lastEventID`` and ``reconnectionTime`` keep their values. The new stream's event type and
    /// data buffers start empty, and its last event ID buffer starts at ``lastEventID``, as a
    /// browser's event source does when it reconnects: an event without an `id:` field in the new
    /// stream carries the ID the last stream ended with.
    ///
    /// - Complexity: O(1).
    public mutating func finish() {
        line.removeAll(keepingCapacity: true)
        block = Block(lastEventID: lastEventID)
        skipsLineFeed = false
        isAtStreamStart = true
    }

    /// Moves the bytes of a byte order mark at the stream's start from `rest` into `line`,
    /// dropping the mark once it is whole.
    ///
    /// While the stream's bytes so far are a proper prefix of the mark, they wait in `line`, so a
    /// mark split across chunks is still found. Once a byte departs from the mark, the bytes seen
    /// stay in `line` as the start of the first line.
    private mutating func consumeByteOrderMark<Bytes: Collection<UInt8>>(from rest: inout Bytes) where Bytes.SubSequence == Bytes {
        while isAtStreamStart, let byte = rest.first {
            guard byte == UInt8.byteOrderMark[line.count] else {
                isAtStreamStart = false
                return
            }
            line.append(rest.removeFirst())
            if line.count == UInt8.byteOrderMark.count {
                line.removeAll(keepingCapacity: true)
                isAtStreamStart = false
            }
        }
    }

    /// Applies one line without its terminator, returning the event a blank line dispatches.
    private mutating func interpret(_ line: some Collection<UInt8>) -> Event? {
        guard line.isEmpty else {
            if let retry = block.process(line) {
                reconnectionTime = retry
            }
            return nil
        }
        lastEventID = block.lastEventID
        defer { block = Block(lastEventID: block.lastEventID) }
        return block.event
    }
}

/// The buffers of the event being built: the spec's data, event type and last event ID buffers,
/// and the `retry:` field seen since the last blank line.
private struct Block: Hashable, Sendable {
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
    mutating func process(_ bytes: some Collection<UInt8>) -> Duration? {
        let line = bytes[...]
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

extension UInt8 {
    fileprivate static let null: UInt8 = 0x00
    fileprivate static let lineFeed: UInt8 = 0x0A
    fileprivate static let carriageReturn: UInt8 = 0x0D
    fileprivate static let space: UInt8 = 0x20
    fileprivate static let colon: UInt8 = 0x3A
    /// The ASCII digit zero.
    fileprivate static let zero: UInt8 = 0x30
    /// U+FEFF in UTF-8.
    fileprivate static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    fileprivate var isLineTerminator: Bool { self == .lineFeed || self == .carriageReturn }
    fileprivate var isASCIIDigit: Bool { (0x30 ... 0x39).contains(self) }
}

extension Collection<UInt8> {
    /// The value of a `retry:` field: ASCII digits read in base ten, clamped to `Int64.max`, or
    /// `nil` when it is empty or holds anything else.
    ///
    /// - Complexity: O(*n*) in the value's bytes.
    fileprivate var milliseconds: Int64? {
        guard !isEmpty, allSatisfy(\.isASCIIDigit) else { return nil }
        // WHATWG HTML §9.2.6 makes any all-digits value the reconnection time and sets no upper
        // bound, so a value too large for Int64 saturates rather than being ignored. Once the
        // total saturates, every later digit overflows again and it stays at the maximum.
        return reduce(Int64.zero) { total, digit in
            let (shifted, shiftOverflowed) = total.multipliedReportingOverflow(by: 10)
            let (sum, sumOverflowed) = shifted.addingReportingOverflow(Int64(digit - .zero))
            return shiftOverflowed || sumOverflowed ? .max : sum
        }
    }
}
