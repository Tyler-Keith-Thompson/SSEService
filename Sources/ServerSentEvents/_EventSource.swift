import Connection
import DependencyInjection
import HTTPTypes

/// The production ``EventSource``, reading event streams through the container's
/// `Container.httpTransport`.
struct _EventSource: EventSource {
    // Resolved when the event source is built, in the container building it, so a sequence
    // iterated later (in another task, after the container has changed) still uses that transport.
    @ConstructorInjected(Container.httpTransport) private var transport: HTTPTransport

    func events(for request: HTTPRequest, body: [UInt8]?) -> EventSourceSequence {
        EventSourceSequence(EventSourceConnection(transport: transport, request: request, body: body))
    }
}
