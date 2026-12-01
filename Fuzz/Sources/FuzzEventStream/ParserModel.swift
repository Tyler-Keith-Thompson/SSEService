// EventStreamParser against a model written straight from the spec's prose over decoded text
// rather than bytes: the stream is decoded first, split into lines on Unicode scalars, and each
// line interpreted with String operations. Streams are built from fragments that hit every rule
// (each field, comments, colons, leading spaces, every line ending, NUL, BOMs, invalid UTF-8),
// and several streams go through the same parser, so the state it keeps between them is checked
// after each one. Each stream reaches the parser in chunks of fuzz-chosen sizes, then finish(); after
// each chunk the parser must have dispatched exactly the events the model finds in the bytes so
// far, so no event waits for bytes after its blank line.

import EventStream
import FuzzSupport

/// The spec's parsing algorithm, read literally.
struct ParserModel {
    var lastEventID = ""
    var reconnectionTime: Duration?

    mutating func parse(_ bytes: [UInt8]) -> [Event] {
        var text = String(decoding: bytes, as: UTF8.self).unicodeScalars[...]
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var index = text.startIndex
        while index < text.endIndex {
            let scalar = text[index]
            index = text.index(after: index)
            if scalar == "\r" || scalar == "\n" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                if scalar == "\r", index < text.endIndex, text[index] == "\n" {
                    index = text.index(after: index)
                }
            } else {
                current.append(scalar)
            }
        }

        var events: [Event] = []
        var type = ""
        var data = ""
        // A stream's last event ID buffer starts at the source's last event ID, as a browser's
        // reconnect does, so the model is reused across streams like the parser.
        var idBuffer = lastEventID
        var retry: Duration?
        for line in lines {
            if line.isEmpty {
                lastEventID = idBuffer
                if !data.isEmpty {
                    data.unicodeScalars.removeLast()
                    events.append(Event(type: type.isEmpty ? "message" : type, data: data, id: idBuffer.isEmpty ? nil : idBuffer, retry: retry))
                }
                type = ""
                data = ""
                retry = nil
                continue
            }
            // The spec works on code points, so the colon and the space are found among the line's
            // scalars: as Characters, a colon or space followed by a combining mark would merge
            // with it into one grapheme and go unseen.
            let scalars = line.unicodeScalars
            if scalars.first == ":" { continue }
            let name: [Unicode.Scalar]
            var valueScalars: Substring.UnicodeScalarView
            if let colon = scalars.firstIndex(of: ":") {
                name = Array(scalars[..<colon])
                valueScalars = scalars[scalars.index(after: colon)...]
                if valueScalars.first == " " { valueScalars = valueScalars.dropFirst() }
            } else {
                name = Array(scalars)
                valueScalars = Substring.UnicodeScalarView()
            }
            let value = String(valueScalars)
            switch name {
            case Array("event".unicodeScalars): type = value
            case Array("data".unicodeScalars): data += value + "\n"
            case Array("id".unicodeScalars): if !value.unicodeScalars.contains("\0") { idBuffer = value }
            case Array("retry".unicodeScalars):
                // Every all-digits value is a reconnection time (§9.2.6); the only one Int64(_:)
                // rejects is one too large, which saturates.
                if !value.isEmpty, value.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }) {
                    retry = .milliseconds(Int64(value) ?? .max)
                    reconnectionTime = retry
                }
            default: break
            }
        }
        return events
    }
}

extension FuzzEventStream {
    static let fragments: [[UInt8]] = [
        "data", "data:", "data: ", "event", "event:", "id", "id:", "id: ", "retry", "retry:", "retry: ",
        "Data", "foo", ":", " ", "a", "1", "12", "x y", "é", "\u{0}", "\n", "\r", "\r\n", "\n\n",
    ].map { Array($0.utf8) } + [[0xEF, 0xBB, 0xBF], [0xFF], [0xE2, 0x82], [0xC3]]

    static func fuzzParser(_ input: inout FuzzInput) {
        var parser = EventStreamParser()
        var model = ParserModel()
        while !input.isEmpty {
            let stream = (0 ..< input.int(in: 0 ... 24)).flatMap { _ in fragments[input.int(below: fragments.count)] }
            // The stream goes to the parser in chunks of fuzz-chosen sizes, empty ones included;
            // once the input runs out, the rest is one chunk.
            var actual: [Event] = []
            var offset = 0
            while offset < stream.count {
                let size = input.isEmpty ? stream.count - offset : min(input.int(in: 0 ... 8), stream.count - offset)
                actual += parser.parse(stream[offset ..< offset + size])
                offset += size
                var prefixModel = model
                let dispatched = prefixModel.parse(Array(stream[..<offset]))
                check(actual == dispatched, "events \(actual) after \(offset) bytes, model \(dispatched) for \(stream)")
            }
            parser.finish()
            let expected = model.parse(stream)
            check(actual == expected, "events \(actual), model \(expected) for \(stream)")
            check(parser.lastEventID == model.lastEventID, "last event ID \(parser.lastEventID.debugDescription), model \(model.lastEventID.debugDescription)")
            check(parser.reconnectionTime == model.reconnectionTime, "reconnection time \(String(describing: parser.reconnectionTime)), model \(String(describing: model.reconnectionTime))")
        }
    }
}

extension FuzzEventStream {
    /// The rest of the input, after one byte choosing a chunk size, is the stream itself: whatever
    /// bytes the network could send, the spec's examples in the seed corpus among them. Parsed in
    /// chunks of that size, it must give what parsing it whole gives, and what the model gives.
    static func fuzzRawStream(_ input: inout FuzzInput) {
        let size = input.int(in: 1 ... 16)
        var stream: [UInt8] = []
        while !input.isEmpty {
            stream.append(UInt8(input.byte()))
        }

        var chunked = EventStreamParser()
        var actual: [Event] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + size, stream.count)
            actual += chunked.parse(stream[offset ..< end])
            offset = end
        }
        chunked.finish()
        var whole = EventStreamParser()
        let expectedWhole = whole.parse(stream)
        whole.finish()
        var model = ParserModel()
        let expected = model.parse(stream)

        check(actual == expectedWhole, "chunks of \(size) gave \(actual), whole gave \(expectedWhole) for \(stream)")
        check(actual == expected, "events \(actual), model \(expected) for \(stream)")
        check(chunked == whole, "parser state after chunks of \(size) differs from parsing whole")
        check(chunked.lastEventID == model.lastEventID && chunked.reconnectionTime == model.reconnectionTime, "parser state differs from the model")
    }
}
