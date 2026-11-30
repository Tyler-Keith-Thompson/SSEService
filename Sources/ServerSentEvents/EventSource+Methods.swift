// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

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
    /// - Returns: The response's events; see ``events(for:body:)``. When the URL has no scheme
    ///   (a relative URL with no base that has one) or can't be read as URL components, nothing is
    ///   sent, and the first `next()` throws ``EventSourceError/invalidRequest``.
    public func get(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(method: .get, url: url, headerFields: headerFields, body: body)
    }

    /// The events of the response to a `POST` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``. When the URL has no scheme
    ///   (a relative URL with no base that has one) or can't be read as URL components, nothing is
    ///   sent, and the first `next()` throws ``EventSourceError/invalidRequest``.
    public func post(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(method: .post, url: url, headerFields: headerFields, body: body)
    }

    /// The events of the response to a `PUT` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``. When the URL has no scheme
    ///   (a relative URL with no base that has one) or can't be read as URL components, nothing is
    ///   sent, and the first `next()` throws ``EventSourceError/invalidRequest``.
    public func put(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(method: .put, url: url, headerFields: headerFields, body: body)
    }

    /// The events of the response to a `PATCH` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``. When the URL has no scheme
    ///   (a relative URL with no base that has one) or can't be read as URL components, nothing is
    ///   sent, and the first `next()` throws ``EventSourceError/invalidRequest``.
    public func patch(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(method: .patch, url: url, headerFields: headerFields, body: body)
    }

    /// The events of the response to a `DELETE` request for a URL, connecting only once they are
    /// iterated.
    ///
    /// - Parameters:
    ///   - url: The URL to request.
    ///   - headerFields: The request's header fields. `Accept` and `Cache-Control` are replaced.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events; see ``events(for:body:)``. When the URL has no scheme
    ///   (a relative URL with no base that has one) or can't be read as URL components, nothing is
    ///   sent, and the first `next()` throws ``EventSourceError/invalidRequest``.
    public func delete(_ url: URL, headerFields: HTTPFields = [:], body: [UInt8]? = nil) -> EventSourceSequence {
        events(method: .delete, url: url, headerFields: headerFields, body: body)
    }
}

extension EventSource {
    /// The events of a request for a URL, or a sequence that throws
    /// ``EventSourceError/invalidRequest`` without sending anything when the URL can't be sent.
    fileprivate func events(method: HTTPRequest.Method, url: URL, headerFields: HTTPFields, body: [UInt8]?) -> EventSourceSequence {
        do throws(EventSourceError) {
            return events(for: try HTTPRequest(method: method, checking: url, headerFields: headerFields), body: body)
        } catch {
            return EventSourceSequence(failure: error)
        }
    }
}

extension HTTPRequest {
    // HTTPTypes' `init(method:url:headerFields:)` traps on a URL without a scheme, and on Linux on
    // one URLComponents can't read, so the URL is checked here, where the caller gets an error
    // instead. Both checks read the URL resolved against its base, as HTTPTypes does, so a relative
    // URL with a base that has a scheme passes.
    /// A request for a URL that HTTPTypes can read.
    ///
    /// - Throws: ``EventSourceError/invalidRequest`` when the URL has no scheme or URLComponents
    ///   can't read it.
    fileprivate init(method: Method, checking url: URL, headerFields: HTTPFields) throws(EventSourceError) {
        guard url.absoluteURL.scheme != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme != nil,
              components.string != nil
        else {
            throw .invalidRequest
        }
        self.init(method: method, url: url, headerFields: headerFields)
    }
}

#endif
