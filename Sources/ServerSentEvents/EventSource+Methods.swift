import Foundation
import HTTPTypes

extension EventSource {
    /// The events of the response to a `GET` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``.
    public func get(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(for: HTTPRequest(method: .get, url: url, headerFields: headerFields), body: body)
    }

    /// The events of the response to a `POST` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``.
    public func post(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(for: HTTPRequest(method: .post, url: url, headerFields: headerFields), body: body)
    }

    /// The events of the response to a `PUT` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``.
    public func put(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(for: HTTPRequest(method: .put, url: url, headerFields: headerFields), body: body)
    }

    /// The events of the response to a `PATCH` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``.
    public func patch(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(for: HTTPRequest(method: .patch, url: url, headerFields: headerFields), body: body)
    }

    /// The events of the response to a `DELETE` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``.
    public func delete(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(for: HTTPRequest(method: .delete, url: url, headerFields: headerFields), body: body)
    }
}
