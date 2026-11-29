import Clocks
import Connection
import DependencyInjection
import HTTPTypes

/// The production ``EventSource``, reading event streams through the container's
/// `Container.httpTransport` and waiting to reconnect on its `Container.eventSourceClock`.
struct _EventSource: EventSource {
    // Resolved when the event source is built, in the container building it, so a sequence
    // iterated later (in another task, after the container has changed) still uses that transport
    // and that clock.
    @ConstructorInjected(Container.httpTransport) private var transport: HTTPTransport
    @ConstructorInjected(Container.eventSourceClock) private var clock: AnyClock<Duration>

    func events(for request: HTTPRequest, body: [UInt8]?) -> EventSourceSequence {
        EventSourceSequence(connection: EventSourceConnection(transport: transport, clock: clock, request: request, body: body))
    }
}
