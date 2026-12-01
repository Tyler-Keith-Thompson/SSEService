// DecodedEventSourceSequence against a model: each event's data decoded on its own by a separate
// JSONDecoder configured the same way. The input picks the decoder (default keys or snake case),
// a list of events whose data comes from fragments of valid, invalid and mistyped JSON, and
// optionally an upstream failure after some of them. After every next() the value or error must be
// the model's: the decoded value, `undecodableData` at the first event the model can't decode, the
// upstream error unchanged, and nil after any error or the end. The whole sequence is iterated
// twice, as each iteration must decode from the start.

import EventStream
import Foundation
import FuzzSupport
import ServerSentEvents

@main
enum FuzzServerSentEvents {
    static func main() { runFuzzer(fuzz) }

    struct Reading: Decodable, Equatable, Sendable {
        let n: Int
        let retryCount: Int?
    }

    // Values that decode, keys that only one key strategy reads, wrong types, truncated and
    // non-JSON text, and bytes JSON escapes.
    static let fragments = [
        #"{"n":1}"#, #"{"n":-2,"retryCount":3}"#, #"{"n":4,"retry_count":5}"#, #"{"N":1}"#,
        #"{"n":"1"}"#, #"{"n":1.5}"#, #"{"n":1"#, "[]", "null", "", " ", "\n", #"{"n":1,"retryCount":null}"#,
        #"{"n":9223372036854775807}"#, #"{"n":9223372036854775808}"#, #"{"n":0,"x":"éé👋🏽"}"#,
    ]

    static let failures: [EventSourceError] = [
        .connectionFailed, .timedOut, .requestModificationFailed, .unexpectedStatus(.noContent),
        .clientError(.unauthorized), .serverError(.serviceUnavailable),
    ]

    static func fuzz(_ input: inout FuzzInput) {
        let snakeCase = input.int(below: 2) == 1
        let events = (0 ..< input.int(in: 0 ... 8)).map { _ in
            Event(data: (0 ..< input.int(in: 1 ... 2)).map { _ in fragments[input.int(below: fragments.count)] }.joined())
        }
        let failure = input.int(below: 2) == 1 ? failures[input.int(below: failures.count)] : nil

        let decoder = JSONDecoder()
        if snakeCase { decoder.keyDecodingStrategy = .convertFromSnakeCase }
        let model = JSONDecoder()
        if snakeCase { model.keyDecodingStrategy = .convertFromSnakeCase }
        var expected: [Result<Reading, EventSourceError>] = []
        var decodedEvery = true
        for event in events {
            guard let value = try? model.decode(Reading.self, from: Data(event.data.utf8)) else {
                expected.append(.failure(.undecodableData))
                decodedEvery = false
                break
            }
            expected.append(.success(value))
        }
        if let failure, decodedEvery {
            expected.append(.failure(failure))
        }

        let calls = expected.count + 2
        let sut = EventSourceSequence(ScriptedEvents(events: events, failure: failure))
            .decoded(as: Reading.self, decoder: decoder)
        for _ in 0 ..< 2 {
            let actual = blocking { () async -> [Result<Reading, EventSourceError>] in
                var iterator = sut.makeAsyncIterator()
                var results: [Result<Reading, EventSourceError>] = []
                // One call past the model's last result (plus one more) must be nil.
                for _ in 0 ..< calls {
                    do throws(EventSourceError) {
                        guard let value = try await iterator.next() else { return results }
                        results.append(.success(value))
                    } catch {
                        results.append(.failure(error))
                    }
                }
                return results
            }
            check(actual == expected, "decoded \(actual), model \(expected), events \(events.map(\.data)), failure \(String(describing: failure))")
        }
    }

    /// Runs `body` to completion on the global executor and returns its result. libFuzzer calls
    /// the test synchronously, and the sequence under test is asynchronous.
    static func blocking<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
        let semaphore = DispatchSemaphore(value: 0)
        let result = Box<T>()
        Task {
            result.value = await body()
            semaphore.signal()
        }
        semaphore.wait()
        // Set before the signal that ended the wait, so it can't be nil here.
        return result.value!
    }

    // The semaphore orders the write before the read, so the box needs no lock.
    final class Box<T>: @unchecked Sendable {
        var value: T?
    }
}

/// Events that end, or fail with `failure` once they run out.
struct ScriptedEvents: AsyncSequence, Sendable {
    let events: [Event]
    let failure: EventSourceError?

    func makeAsyncIterator() -> Iterator { Iterator(events: events[...], failure: failure) }

    struct Iterator: AsyncIteratorProtocol {
        var events: ArraySlice<Event>
        var failure: EventSourceError?

        mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(EventSourceError) -> Event? {
            if let event = events.popFirst() { return event }
            if let failure {
                self.failure = nil
                throw failure
            }
            return nil
        }

        mutating func next() async throws(EventSourceError) -> Event? {
            try await next(isolation: nil)
        }
    }
}
