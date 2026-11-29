# SSEService

SSEService is a Server-Sent Events client for Swift. Give it an HTTP request, with any method and an optional body, and it returns the `text/event-stream` response as an asynchronous sequence of typed events, each delivered as soon as its bytes arrive. When the connection drops, it reconnects on its own, sending `Last-Event-ID` after the server's `retry:` interval. It runs on macOS, iOS, tvOS, watchOS and visionOS, and aims to run wherever else Swift does.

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

Resolve an event source from `Container.eventSource`, then iterate the events of a `GET` for your
stream's `url`:

```swift
import DependencyInjection
import SSEService

let eventSource = Container.eventSource()

for try await event in eventSource.get(url) {
    print(event.type, event.data)
}
```

The stream reconnects with `Last-Event-ID` when it drops. [Streaming events](https://tyler-keith-thompson.github.io/SSEService/documentation/sseservice/streamingevents)
covers requests with a body and header fields, reconnection, request modifiers, logging and
testing. The example runs as a test in `Tests/SSEServiceTests`.

## Modules

| Module | Holds |
|---|---|
| `SSEService` | The umbrella: `import SSEService` imports every module below |
| `EventStream` | `Event` and the `text/event-stream` parser that produces it |
| `Connection` | `HTTPTransport`, the seam that sends a request and streams back the response's head and body chunks |
| `ServerSentEvents` | `EventSource`, the client that sends a request and delivers its response as events, reconnecting when it drops |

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
