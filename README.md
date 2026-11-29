# SSEService

SSEService is a Server-Sent Events client for Swift. Give it an HTTP request, with any method and an optional body, and it returns the `text/event-stream` response as an Afluent sequence of typed events, each delivered as soon as its bytes arrive, however small. When the connection drops it reconnects on its own, sending `Last-Event-ID` and waiting the server's `retry:` interval. Its transport is picked to stream without the buffering `URLSession` applies to the start of a response, which delays small events, and without rebuilding HTTP on raw sockets: redirects and the rest come from a full HTTP client. It runs on macOS, iOS, tvOS, watchOS and visionOS, and aims to run wherever else Swift does.

[Documentation](https://tyler-keith-thompson.github.io/SSEService/documentation/)

## Installation

SSEService requires Swift 6.4 and supports macOS 15, iOS 18, tvOS 18, watchOS 11 and visionOS 2
or later.

```swift
dependencies: [
    .package(url: "https://github.com/Tyler-Keith-Thompson/SSEService", from: "0.0.1"),
],
```

Then add a product to your target, either the umbrella or individual modules:

```swift
.target(name: "MyApp", dependencies: [
    .product(name: "SSEService", package: "SSEService"),
    // or, for example:
    // .product(name: "EventStream", package: "SSEService"),
]),
```

## Usage

Every example here is a test in `Tests/SSEServiceTests`, so it cannot drift from the code.

```swift
import SSEService

let event = Event(data: "hello")
print(event.type)  // message
```

## Modules

| Module | Holds |
|---|---|
| `EventStream` | `Event`, one event of a `text/event-stream` response, `EventStreamParser`, which reads a stream's bytes into events chunk by chunk, and `events`, which turns any asynchronous sequence of byte chunks into its events |
| `Connection` | `HTTPTransport`, the seam that sends an HTTP request and streams back its response, and `StreamingResponse`, the head and the body's chunks as they arrive |
| `ServerSentEvents` | `EventSource`, the client that sends a request and delivers its `text/event-stream` response as events, with `get`, `post`, `put`, `patch` and `delete` shortcuts, and `EventSourceError`, why a stream ended early |

## Development

Bazel is the development build; SwiftPM is the published package. Both are generated from
`scripts/modules.py`.

| Command | Does |
|---|---|
| `just test` | Build and run every test |
| `just verify` | The tests under Bazel and under SwiftPM |
| `just modules` | Regenerate `Package.swift` and every `BUILD.bazel` |
| `just docs` | The DocC site into `.build/docs` |
| `just generate` | An Xcode project from the Bazel graph, in `xcode/` |

`AGENTS.md` describes the layout, the workflow and the house rules; `docs/agents/` holds its
step-by-step how-tos.

## License

Apache 2.0. See `LICENSE`.
