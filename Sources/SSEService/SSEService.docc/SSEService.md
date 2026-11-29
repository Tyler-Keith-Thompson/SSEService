# ``SSEService``

A Server-Sent Events client that delivers each event of a `text/event-stream` response as soon as its bytes arrive.

## Overview

``/EventStream`` holds `Event`, a value with one event's type, data, ID and reconnection interval, `EventStreamParser`, which reads `text/event-stream` bytes into events by the WHATWG rules as they arrive, and `AsyncEventSequence`, the `events` of any asynchronous sequence of byte chunks.

``/Connection`` holds `HTTPTransport`, the seam that sends an HTTP request and streams back its response, and `StreamingResponse`, the response's head and its body's chunks as they arrive.

``/ServerSentEvents`` holds `EventSource`, the client that sends a request and delivers its `text/event-stream` response as events, each as soon as it arrives, and `EventSourceError`, why a stream ended early. Resolve it from `Container.eventSource`.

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
