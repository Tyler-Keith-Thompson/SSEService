# ``SSEService``

A Server-Sent Events client that delivers each event of a `text/event-stream` response as soon as its bytes arrive.

## Overview

``/EventStream`` holds `Event`, a value with one event's type, data, ID and reconnection interval, `EventStreamParser`, which reads `text/event-stream` bytes into events by the WHATWG rules as they arrive, and `AsyncEventSequence`, the `events` of any asynchronous sequence of byte chunks.

``/Connection`` holds `HTTPTransport`, the seam that sends an HTTP request and streams back its response, and `StreamingResponse`, the response's head and its body's chunks as they arrive. The transport and the event source log each connection's lifecycle to `Container.eventSourceLogger`, a swift-log `Logger` you can replace with your own; register it at startup, before the first event source resolves, as the cached transport keeps the logger it was built with.

``/ServerSentEvents`` holds `EventSource`, the client. It sends a request and delivers each event of the `text/event-stream` response as soon as it arrives. When a stream drops, it reconnects with `Last-Event-ID` after the wait its `ReconnectionStrategy` sets, timed on `Container.eventSourceClock`. `EventSourceError` says why a stream ended. Resolve the client from `Container.eventSource`.

`import SSEService` imports every module. Each module also has its own documentation and can be
imported on its own.

```swift
import SSEService

let event = Event(data: "hello")
print(event.type)  // message
```

## Topics

### Modules

- ``/EventStream``
- ``/Connection``
- ``/ServerSentEvents``
