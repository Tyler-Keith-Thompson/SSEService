# SSEService: triage charter

## What it is
SSEService is the owner's production Server-Sent Events client library for Swift. It productionizes
the concept in `ZillowMap/Modules/SSEService`, taking its ideas but none of its code. It sends an
HTTP request (any method, optional body), parses the `text/event-stream` response into typed events
and hands over each event as soon as its bytes arrive, then reconnects with `Last-Event-ID` and the
server's `retry:` interval when the stream drops. The thing it optimizes for is **real-time
delivery of small events**: no transport-level buffering may hold an event back. Streams are Afluent
sequences, never Combine. It runs on every Apple platform; other platforms Swift runs on are a
goal, not a requirement.

## In scope
- The event-stream parser: bytes to lines to events (`event`, `data`, `id`, `retry`, comments),
  following the WHATWG HTML "Server-sent events" interpretation rules, fed incrementally.
- The event model: `Event` value type (type, data, id, retry) and the stream's last event ID.
- The connection: building the request (`Accept: text/event-stream`, `Cache-Control: no-cache`,
  `Last-Event-ID`), validating the response (status, content type), streaming the body.
- Reconnection: on a dropped connection, wait the server's `retry:` (or a default) through a
  `Container` clock and resume from the last event ID; the policy is a composable Afluent strategy.
- A transport seam (`@Mockable` protocol) with one production conformer chosen for unbuffered
  streaming (D1), and request modifiers (auth headers, async token fetches) applied per connect.
- A `Container` factory for the client, tests with a mocked transport, fuzz targets for the
  parser, property tests, DocC and README examples (the examples are tests).
- Building and testing on macOS, iOS, tvOS, watchOS and visionOS (the template's simulator
  targets) and on Linux, networking tests included, plus any other platform Swift runs on that
  the transport can reach (D7).

## Not in scope
- N1. A server, or SSE serving helpers. This is a client; serving belongs in a `server`-type
  project (Hummingbird).
- N2. Combine publishers, or any Combine bridge in the library. The owner chose Afluent. A caller
  who wants Combine bridges in their own code.
- N3. WebSockets, HTTP/2 push, long polling or other realtime protocols. One protocol, done well.
- N4. Rebuilding HTTP on raw sockets or CFNetwork (redirects, TLS, proxies, chunked decoding). The
  owner ruled it out; HTTP comes from a full client library (D1).
- N5. A general REST client (JSON request/response calls, typed status codes for non-stream
  calls). That is RESTService (github.com/Tyler-Keith-Thompson/RESTService).
- N6. Domain clients built on SSE (an LLM streaming client, a chat feed). They live in the
  projects that use them.
- N7. UI, view models or app code. This is a library with no views.
- N8. Global mutable configuration or singletons beyond the DI factory.

## Rules a request must fit
- An event reaches the caller as soon as the blank line ending it is parsed. A change that adds
  buffering, batching or a minimum read size on the delivery path is rejected, and the real-time
  behavior has a test (one tiny event delivered while the connection stays open).
- Streams are Afluent `AsyncSequence`s; waits, retry and timeouts use Afluent operators and a
  `Container`-registered clock, never `Task.sleep` or Combine.
- Anything a test must replace (the transport, the clock) is a `@Mockable` protocol with an
  underscored internal conformer and a `Container` factory.
- Public types are value types. Failures are typed throws; nothing traps on network input.
- Parser changes cite the spec rule they implement and come with a property test and a fuzz
  corpus entry when they touch input handling.
- Tests never make a real network request outside a test that starts its own local server.
- Owner's libraries first, then Apple's packages, then well-maintained community ones; a
  hand-written replacement names the rejected package in its commit.
- Apple-only code sits behind `#if canImport`; the package keeps building on CI (Linux, macOS).

## Belongs elsewhere
- Bugs or missing operators in Afluent → Afluent (github.com/Tyler-Keith-Thompson/Afluent).
- Bugs or missing features in DI → DependencyInjection
  (github.com/Tyler-Keith-Thompson/DependencyInjection).
- Shared HTTP vocabulary or plain request/response work → RESTService
  (github.com/Tyler-Keith-Thompson/RESTService).
- Build, CI, justfile or layout changes every project would want → ProjectTemplate
  (github.com/Tyler-Keith-Thompson/ProjectTemplate).
- Bugs in third-party packages (AsyncHTTPClient, swift-nio, Mockable) → record them locally as
  friction. Never file them upstream.

## Kinds, labels and Ready
- feature: new API or behavior. docs: README, DocC or AGENTS.md. bug: wrong behavior against the
  SSE spec or the documented API, or an event delivered late. friction: something awkward to use,
  build or test.
- An item is Ready when it names the types or API it changes, cites the spec rule for any parsing
  or reconnection behavior, and has acceptance criteria a test or `just` command can show.

## Decisions
- D1. The transport is swift-server's AsyncHTTPClient (on swift-nio), behind the transport
  protocol. It streams body parts as they arrive, follows redirects, and builds on Apple platforms
  and Linux. Rejected: `URLSession` (buffers the start of a response, so small events arrive late:
  the owner's own finding), CFNetwork or raw sockets (N4), Apple's swift-http-api-proposal (still
  a proposal; revisit as a second conformer once it ships stable), and third-party SSE clients such
  as mattt/EventSource (the parser is this project's core).
- D2. Parsing follows the WHATWG HTML Living Standard's event-stream rules: UTF-8 decoding, a
  leading BOM stripped, CR, LF and CRLF line endings, `id` containing NUL ignored, non-digit
  `retry` ignored, events with empty data not dispatched.
- D3. Reconnection follows the spec by default: a dropped connection or network error reconnects
  after the retry interval; a non-200 status or a content type other than `text/event-stream`
  ends the stream with a typed error and no reconnect. Other policies are opt-in strategies.
- D4. Events are delivered as an `AsyncSequence` of `Event`; the HTTP methods are spelled as on
  the concept (GET, POST, PUT, PATCH, DELETE with an optional body) but the API is free to change.
- D5. watchOS gets no `URLSession` fallback transport: its buffering defeats real-time delivery.
  watchOS uses the same transport as every other platform, even where watchOS restricts the
  low-level networking it relies on. A request for a buffering fallback on any platform is rejected.
- D6. Reconnection does only what the spec says. A 5xx ends the stream like any other non-200
  status (D3), and there is no default cap on reconnect attempts and no backoff ceiling. Callers
  who want retries on server errors, caps or backoff chain their own Afluent operators onto the
  stream, so the API keeps those composable rather than building them in.
- D7. Platforms: as broad as Swift and the transport allow. Apple platforms and Linux are built
  and tested on CI, Linux's local-server networking tests included. Android, Windows and WASI are
  wanted wherever AsyncHTTPClient and swift-nio build there. Modules without networking (the
  parser) build everywhere, WASI included. A request that narrows platform support is rejected.
- D8. SSEService stays independent of RESTService. Both share swift-http-types as the HTTP
  vocabulary; RESTService is built on `URLSession` (D1) and re-exports its own dependencies. If
  both ever need the same typed vocabulary, it moves to a small package on swift-http-types.
- D9. Decoding event `data` belongs in the core, through an extension point so callers plug in
  their own formats. JSON through `Codable` is the built-in one, not the only one.
- D10. Logging is configured by the caller. The library logs through an injected swift-log
  `Logger` (`Container.eventSourceLogger`), whose `LogHandler` routes to OSLog, a swift-log
  backend or anything else the caller picks. No global `LoggingSystem` bootstrap in the library.
- D11. Minimum OS versions may rise whenever a newer OS release offers something that helps;
  the template's minimums are a floor of convenience, not a commitment.

## Open questions
- None open.
