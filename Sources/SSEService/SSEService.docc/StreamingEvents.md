# Streaming events

Open a stream, keep it connected, change its requests, decode its events, log it and test it.

## Overview

An event source sends an HTTP request and delivers each event of the `text/event-stream`
response as soon as the bytes that complete it arrive. Resolve one from `Container.eventSource`:

```swift
import DependencyInjection
import HTTPTypes
import SSEService

let eventSource = Container.eventSource()
```

Requests and header fields are swift-http-types' `HTTPRequest` and `HTTPFields`, so a file that
builds them imports `HTTPTypes`.

### Connect

`get`, `post`, `put`, `patch` and `delete` build the request from a URL, optional header fields
and an optional body. ``/ServerSentEvents/EventSource/events(for:body:)`` takes a request you
build yourself, with any method.
The event source sets `Accept: text/event-stream` and `Cache-Control: no-cache` and sends every
other field as it is.

```swift
let updates = eventSource.get(url, headerFields: [.authorization: "Bearer \(token)"])

let reply = eventSource.post(
    url,
    headerFields: [.contentType: "application/json"],
    body: Array(#"{"prompt":"Hello"}"#.utf8)
)

let custom = eventSource.events(
    for: HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events?channel=news"),
    body: nil
)
```

An ``/ServerSentEvents/EventSourceSequence`` is lazy: nothing is sent until it's iterated, and
each iteration sends the request again. Cancelling the iterating task ends the sequence without
an error.

```swift
for try await event in updates {
    print(event.type, event.data, event.id ?? "-")
}
```

### Reconnect

When the response's body ends or the connection drops, the sequence reconnects. It sends the
last event ID it saw in `Last-Event-ID`; a `Last-Event-ID` the request already has is sent until
the server sets another. A ``/ServerSentEvents/ReconnectionStrategy`` sets the wait before each
attempt, and ``/ServerSentEvents/EventSourceSequence/reconnecting(with:)`` picks one:

- term `.reconnectionTime`: The default. Waits the server's `retry:` time, else 3 seconds, and
  never stops. `.reconnectionTime(default:)` changes the 3 seconds.
- term `.exponentialBackoff()`: Starts from the server's `retry:` time, or `initialDelay`, and
  doubles the wait for each failed attempt in a row up to `maxDelay`, with optional jitter. It
  starts over once a stream delivers data.
- term `.never`: Ends the sequence with its first stream, for a response that's complete when its
  body ends.

```swift
let resilient = eventSource.get(url).reconnecting(with: .exponentialBackoff(maxDelay: .seconds(60), jitter: .full))
let once = eventSource.post(url, body: prompt).reconnecting(with: .never)
```

The sequence throws an ``/ServerSentEvents/EventSourceError``. These end it at once, without
reconnecting: `clientError` (a 4xx), `serverError` (a 5xx), `unexpectedStatus` (any other status
but 200 OK), `unexpectedContentType`, `invalidRequest`, `tooManyRedirects` and
`requestModificationFailed`. These reconnect, and are thrown only once the strategy stops:
`connectionFailed`, `timedOut` and `invalidResponse`.

`clientError` and `serverError` carry HTTPErrors' `HTTPClientError` and `HTTPServerError`. Their
constants match by status, so you can decide what to do next, and `details(receivedAt:)` reads
the header fields the status defines, such as a 503's `Retry-After`. This loop refreshes its token
after a 401, waits as a 503's `Retry-After` asks, and stops on anything else:

```swift
var token = try await tokens.current()
while true {
    do throws(EventSourceError) {
        for try await event in eventSource.get(url, headerFields: [.authorization: "Bearer \(token)"]) {
            print(event.data)
        }
        break
    } catch .clientError(.unauthorized) {
        token = try await tokens.refreshed()
    } catch .serverError(let error) where error == .serviceUnavailable {
        let receivedAt = Date()
        guard case .serviceUnavailable(let retryAfter?) = error.details(receivedAt: receivedAt) else {
            print("The stream ended: \(error)")
            break
        }
        try await clock.sleep(for: retryAfter.delay(after: receivedAt))
    } catch {
        print("The stream ended: \(error)")
        break
    }
}
```

### Modify requests

``/ServerSentEvents/EventSourceSequence/modifyingRequest(_:)`` changes the request before every
send: the first and each reconnect. A modifier that fetches a token sends a fresh one each time.
Modifiers run in the order they were added. One that throws ends the sequence with
`requestModificationFailed` before anything is sent.

```swift
let events = eventSource.get(url).modifyingRequest { request in
    var request = request
    request.headerFields[.authorization] = "Bearer \(try await tokens.current())"
    return request
}
```

### Decode

``/ServerSentEvents/EventSourceSequence/decoded(as:)`` decodes each event's `data` as JSON into a
`Decodable` type. Each value arrives as soon as its event does. The returned
``/ServerSentEvents/DecodedEventSourceSequence`` reconnects just as the events do. Call
`reconnecting(with:)` and `modifyingRequest(_:)` before `decoded(as:)`, since the decoded sequence
doesn't have them:

```swift
struct Score: Decodable, Sendable {
    let team: String
    let points: Int
}

var scores: [Score] = []
for try await score in eventSource.get(url).decoded(as: Score.self) {
    scores.append(score)
}
```

An event whose data the decoder can't decode ends the sequence with `undecodableData`. Any
other error comes through unchanged from the event source.

``/ServerSentEvents/EventSourceSequence/decoded(as:decoder:)`` takes the decoder. Pass a
`JSONDecoder` you've configured, or decode another format with any type that conforms to
Afluent's `TopLevelDecoder` with `Data` as its input. The decoder gets each event's data as
UTF-8 bytes. Writing one takes `import Afluent` and the Afluent product in your
target's dependencies. In a file that also imports Combine, which declares a `TopLevelDecoder`
of its own, spell it `Afluent.TopLevelDecoder`. A decoder that conforms only to Combine's, such
as `PropertyListDecoder`, needs one line first:
`extension PropertyListDecoder: @retroactive Afluent.TopLevelDecoder {}`.

This decoder reads form-encoded data, `name=Ada&role=admin`, into any type whose properties are
strings:

```swift
import Afluent
import Foundation

struct FormDecoder: TopLevelDecoder, Sendable {
    struct MissingSeparator: Error {}

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        var fields: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            guard let separator = pair.firstIndex(of: "=") else {
                throw MissingSeparator()
            }
            fields[String(pair[..<separator])] = String(pair[pair.index(after: separator)...])
        }
        return try JSONDecoder().decode(type, from: JSONEncoder().encode(fields))
    }
}

struct Member: Decodable, Sendable {
    let name: String
    let role: String
}

var members: [Member] = []
for try await member in eventSource.get(url).decoded(as: Member.self, decoder: FormDecoder()) {
    members.append(member)
}
```

### Log

The transport and every event source log each connection's lifecycle to
`Container.eventSourceLogger`, a swift-log `Logger`. Register your own at startup, before the
first event source resolves: the transport is cached and keeps the logger it was built with.

```swift
import Logging

Container.eventSourceLogger.register {
    Logger(label: "com.example.app.events")
}
```

Connecting and waiting to reconnect log at `debug`, a stream opening at `info`, and a failure that
ends the stream at `error`. A request is logged by its method, scheme, host, port and path alone;
header values, query strings and event data never are.

### Test

`@Mockable` generates `MockHTTPTransport` and `MockEventSource` in debug builds. To test code
that reads events through the real event source, register a mocked transport, a `TestClock` and
a logger inside `withTestContainer`, and resolve the production event source with
`useProduction()`:

```swift
import Clocks
import DependencyInjection
import HTTPTypes
import Logging
import Mockable
import SSEService
import Testing

@Test func readsEvents() async throws {
    let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
    let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
    continuation.yield(Array("data: hello\n\n".utf8))
    continuation.finish()
    let expected = [Event(data: "hello")]
    let transport = MockHTTPTransport()
    given(transport).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

    try await withTestContainer {
        Container.eventSourceTransport.register { transport }
        Container.eventSourceClock.register { AnyClock(TestClock()) }
        Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
        Container.eventSource.useProduction()
        let eventSource = Container.eventSource()

        var events: [Event] = []
        for try await event in eventSource.get(url).reconnecting(with: .never) {
            events.append(event)
        }

        #expect(events == expected)
    }
}
```

To test code that only consumes events, stub `MockEventSource` with events of your own. An
``/ServerSentEvents/EventSourceSequence`` wraps any asynchronous sequence of events, such as an
`AsyncStream`:

```swift
let (stream, continuation) = AsyncStream<Event>.makeStream()
continuation.yield(Event(type: "update", data: "42"))
continuation.finish()
let eventSource = MockEventSource()
given(eventSource).events(for: .any, body: .any).willReturn(EventSourceSequence(stream))

withTestContainer {
    Container.eventSource.register { eventSource }
    // Build and exercise the code that resolves Container.eventSource.
}
```

Advance the `TestClock` to pass a reconnection's wait without real time going by.
