# ``SSEService``

A Server-Sent Events client that delivers each event of a `text/event-stream` response as soon as its bytes arrive.

## Overview

``/EventStream`` holds `Event`, a value with one event's type, data, ID and reconnection interval, `EventStreamParser`, which reads `text/event-stream` bytes into events by the WHATWG rules as they arrive, and `AsyncEventSequence`, the `events` of any asynchronous sequence of byte chunks. When the server isn't trusted, `events(maximumLineLength:)` and the parser's `maximumLineLength` cap how long a line can grow.

``/Connection`` holds `HTTPTransport`, the seam that sends an HTTP request and streams back its response, and `StreamingResponse`, the response's head and its body's chunks as they arrive. The transport and the event source log each connection's lifecycle to `Container.eventSourceLogger`, a swift-log `Logger` you can replace with your own.

``/ServerSentEvents`` holds `EventSource`, the client. It sends a request and delivers each event of the `text/event-stream` response as soon as it arrives. When a stream drops, it reconnects with `Last-Event-ID` after the wait its `ReconnectionStrategy` sets, timed on `Container.eventSourceClock`. `limitingLineLength(to:)` ends a stream whose server sends a line longer than you allow. `decoded(as:)` turns a stream's events into `Decodable` values, as JSON or through a decoder you supply. `EventSourceError` says why a stream ended. Resolve the client from `Container.eventSource`.

`import SSEService` imports every module. Each module also has its own documentation and can be
imported on its own.

```swift
import DependencyInjection
import SSEService

let eventSource = Container.eventSource()

for try await event in eventSource.get(url) {
    print(event.type, event.data)
}
```

<doc:StreamingEvents> covers requests, reconnection, request modifiers, decoding, logging and testing.

## Topics

### Essentials

- <doc:StreamingEvents>

### Modules

- ``/EventStream``
- ``/Connection``
- ``/ServerSentEvents``
