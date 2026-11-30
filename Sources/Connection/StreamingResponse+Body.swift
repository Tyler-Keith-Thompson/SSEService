// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

extension StreamingResponse {
    /// The body of a ``StreamingResponse``: its bytes, one chunk per element, each delivered as it
    /// arrives.
    ///
    /// Any asynchronous sequence of byte chunks becomes a body, so a transport passes on its
    /// client's stream and a test feeds chunks from an `AsyncStream`. Iterating it throws the
    /// ``TransportError`` that ended the stream early.
    public struct Body: AsyncSequence, Sendable {
        public typealias Element = [UInt8]
        public typealias Failure = TransportError

        // An existential rather than a generic parameter, so StreamingResponse is one concrete type
        // that every transport returns and Mockable can stub. Its cost is a dynamic call per chunk,
        // not per byte.
        private let base: any AsyncSequence<[UInt8], TransportError> & Sendable

        /// Creates a body from chunks that may fail.
        ///
        /// - Parameter base: The chunks, in the order they arrived.
        /// - Complexity: O(1).
        public init(_ base: some AsyncSequence<[UInt8], TransportError> & Sendable) {
            self.base = base
        }

        /// Creates a body from chunks that can't fail, such as an `AsyncStream`.
        ///
        /// - Parameter base: The chunks, in the order they arrived.
        /// - Complexity: O(1).
        public init(_ base: some AsyncSequence<[UInt8], Never> & Sendable) {
            self.base = Infallible(base: base)
        }

        public func makeAsyncIterator() -> AsyncIterator {
            AsyncIterator(base: base.makeAsyncIterator())
        }

        /// The iterator of a ``StreamingResponse/Body``.
        public struct AsyncIterator: AsyncIteratorProtocol {
            public typealias Element = [UInt8]
            public typealias Failure = TransportError

            private var base: any AsyncIteratorProtocol<[UInt8], TransportError>

            fileprivate init(base: any AsyncIteratorProtocol<[UInt8], TransportError>) {
                self.base = base
            }

            /// The next chunk, as soon as it arrives.
            ///
            /// - Parameter actor: The actor to run the base's `next(isolation:)` on.
            /// - Returns: The next chunk, or `nil` when the body has ended.
            /// - Throws: The ``TransportError`` that ended the body early.
            public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(TransportError) -> [UInt8]? {
                try await base.next(isolation: actor)
            }

            /// The next chunk, as soon as it arrives.
            ///
            /// - Returns: The next chunk, or `nil` when the body has ended.
            /// - Throws: The ``TransportError`` that ended the body early.
            public mutating func next() async throws(TransportError) -> [UInt8]? {
                try await next(isolation: nil)
            }
        }
    }
}

/// Chunks that can't fail, seen as chunks that fail with ``TransportError``, so both kinds fit one
/// ``StreamingResponse/Body``.
private struct Infallible<Base: AsyncSequence<[UInt8], Never> & Sendable>: AsyncSequence, Sendable {
    typealias Element = [UInt8]
    typealias Failure = TransportError

    let base: Base

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator())
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        typealias Element = [UInt8]
        typealias Failure = TransportError

        var base: Base.AsyncIterator

        mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
            await base.next(isolation: actor)
        }

        mutating func next() async throws(TransportError) -> [UInt8]? {
            await base.next(isolation: nil)
        }
    }
}

#endif
