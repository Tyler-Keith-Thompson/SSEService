/// A line of an event stream held more bytes than the parser's
/// ``EventStreamParser/maximumLineLength``.
///
/// The standard sets no limit on a line's length, so a parser has one only when it's given one, to
/// bound the memory a stream from an untrusted server can take.
public struct LineTooLong: Error, Hashable {
    /// The error.
    public init() {}
}
