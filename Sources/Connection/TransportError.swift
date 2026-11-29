/// Why an ``HTTPTransport`` couldn't deliver a response, or stopped delivering its body.
public enum TransportError: Error {
    /// The connection to the server couldn't be opened, or closed before the response was complete.
    case connectionFailed
}
