// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Clocks
import Connection
import DependencyInjection
import HTTPTypes
import Logging

/// The production ``EventSource``, reading event streams through the container's
/// `Container.eventSourceTransport`, waiting to reconnect on its `Container.eventSourceClock` and
/// logging to its `Container.eventSourceLogger`.
struct _EventSource: EventSource {
    // Resolved when the event source is built, in the container building it, so a sequence
    // iterated later (in another task, after the container has changed) still uses that transport,
    // that clock and that logger.
    @ConstructorInjected(Container.eventSourceTransport) private var transport: HTTPTransport
    @ConstructorInjected(Container.eventSourceClock) private var clock: AnyClock<Duration>
    @ConstructorInjected(Container.eventSourceLogger) private var logger: Logger

    func events(for request: HTTPRequest, body: [UInt8]?) -> EventSourceSequence {
        EventSourceSequence(connection: EventSourceConnection(transport: transport, clock: clock, logger: logger, request: request, body: body))
    }
}

#endif
