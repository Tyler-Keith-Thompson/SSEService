// The reconnection strategies as the functions they are: an attempt and the server's
// reconnection time in, a wait (or nil, to stop) out. Each test is self-contained. Jitter draws from
// a seeded SwiftPRNG generator, so a failure reproduces from its seed.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import Generators
import PropertyBased
import ServerSentEvents
import SSEServiceTestSupport
import Testing

@Suite("ReconnectionStrategy")
struct ReconnectionStrategyTests {
    @Test("reconnectionTime waits 3 seconds when the server hasn't set a reconnection time, whatever the attempt", arguments: [1, 2, 10, Int.max])
    func reconnectionTimeDefault(attempt: Int) {
        let expected: Duration? = .seconds(3)
        var sut: some ReconnectionStrategy = .reconnectionTime

        let actual = sut.delay(forAttempt: attempt, reconnectionTime: nil)

        #expect(actual == expected)
    }

    @Test("reconnectionTime waits the server's reconnection time, whatever the attempt", arguments: [1, 2, 10, Int.max])
    func reconnectionTimeFromServer(attempt: Int) {
        let reconnectionTime: Duration = .milliseconds(5000)
        let expected: Duration? = .milliseconds(5000)
        var sut: some ReconnectionStrategy = .reconnectionTime

        let actual = sut.delay(forAttempt: attempt, reconnectionTime: reconnectionTime)

        #expect(actual == expected)
    }

    @Test("A server's reconnection time of zero reconnects at once")
    func reconnectionTimeZero() {
        let reconnectionTime: Duration = .zero
        let expected: Duration? = .zero
        var sut: some ReconnectionStrategy = .reconnectionTime

        let actual = sut.delay(forAttempt: 1, reconnectionTime: reconnectionTime)

        #expect(actual == expected)
    }

    @Test("reconnectionTime(default:) waits its default when the server hasn't set a reconnection time, and the server's when it has")
    func reconnectionTimeCustomDefault() {
        let defaultReconnectionTime: Duration = .milliseconds(250)
        let reconnectionTime: Duration = .seconds(9)
        let expectedWithout: Duration? = .milliseconds(250)
        let expectedWith: Duration? = .seconds(9)
        var sut: some ReconnectionStrategy = .reconnectionTime(default: defaultReconnectionTime)

        let actualWithout = sut.delay(forAttempt: 1, reconnectionTime: nil)
        let actualWith = sut.delay(forAttempt: 1, reconnectionTime: reconnectionTime)

        #expect(actualWithout == expectedWithout)
        #expect(actualWith == expectedWith)
    }

    @Test("never always stops", arguments: [1, 2, Int.max])
    func neverStops(attempt: Int) {
        let reconnectionTime: Duration = .seconds(1)
        var sut: some ReconnectionStrategy = .never

        let actualWithout = sut.delay(forAttempt: attempt, reconnectionTime: nil)
        let actualWith = sut.delay(forAttempt: attempt, reconnectionTime: reconnectionTime)

        #expect(actualWithout == nil)
        #expect(actualWith == nil)
    }

    @Test("exponentialBackoff doubles the initial delay before each attempt after the first, up to the maximum")
    func backoffDoubles() {
        let attempts = 1 ... 8
        let expected: [Duration?] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actual == expected)
    }

    @Test("exponentialBackoff starts from the server's reconnection time when it has set one")
    func backoffStartsFromServer() {
        let reconnectionTime: Duration = .milliseconds(500)
        let attempts = 1 ... 4
        let expected: [Duration?] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: reconnectionTime) }

        #expect(actual == expected)
    }

    @Test("exponentialBackoff's defaults start at 3 seconds and stop growing at 30")
    func backoffDefaults() {
        let attempts = 1 ... 5
        let expected: [Duration?] = [.seconds(3), .seconds(6), .seconds(12), .seconds(24), .seconds(30)]
        var sut: some ReconnectionStrategy = .exponentialBackoff()

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actual == expected)
    }

    @Test("exponentialBackoff counts an attempt below 1 as the first", arguments: [0, -1, Int.min])
    func backoffAttemptBelowOne(attempt: Int) {
        let expected: Duration? = .seconds(1)
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30))

        let actual = sut.delay(forAttempt: attempt, reconnectionTime: nil)

        #expect(actual == expected)
    }

    @Test("exponentialBackoff waits the maximum before the last attempt Int can count")
    func backoffAttemptMax() {
        let expected: Duration? = .seconds(30)
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .nanoseconds(1), maxDelay: .seconds(30))

        let actual = sut.delay(forAttempt: .max, reconnectionTime: nil)

        #expect(actual == expected)
    }

    @Test("After a server's reconnection time of zero, exponentialBackoff waits zero, then the initial delay, then twice it")
    func backoffZeroReconnectionTime() {
        let reconnectionTime: Duration = .zero
        let attempts = 1 ... 3
        let expected: [Duration?] = [.zero, .milliseconds(500), .seconds(1)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .milliseconds(500), maxDelay: .seconds(30))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: reconnectionTime) }

        #expect(actual == expected)
    }

    @Test("exponentialBackoff with a zero initial delay and no reconnection time waits zero, then 1 second, then 2")
    func backoffZeroInitialDelay() {
        let attempts = 1 ... 3
        let expected: [Duration?] = [.zero, .seconds(1), .seconds(2)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .zero, maxDelay: .seconds(30))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actual == expected)
    }

    @Test("After a zero first wait, exponentialBackoff still caps the later waits at the maximum")
    func backoffZeroFirstWaitCapped() {
        let reconnectionTime: Duration = .zero
        let attempts = 1 ... 4
        let expectedFromOneSecond: [Duration?] = [.zero, .seconds(1), .milliseconds(1500), .milliseconds(1500)]
        let expectedFromInitial: [Duration?] = [.zero, .seconds(3), .seconds(3), .seconds(3)]
        var fromOneSecond: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .zero, maxDelay: .milliseconds(1500))
        var fromInitial: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(4), maxDelay: .seconds(3))

        let actualFromOneSecond = attempts.map { fromOneSecond.delay(forAttempt: $0, reconnectionTime: nil) }
        let actualFromInitial = attempts.map { fromInitial.delay(forAttempt: $0, reconnectionTime: reconnectionTime) }

        #expect(actualFromOneSecond == expectedFromOneSecond)
        #expect(actualFromInitial == expectedFromInitial)
    }

    @Test("exponentialBackoff with a zero maximum never waits", arguments: [1, 2, Int.max])
    func backoffZeroMaximum(attempt: Int) {
        let expected: Duration? = .zero
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .zero, maxDelay: .zero)

        let actual = sut.delay(forAttempt: attempt, reconnectionTime: nil)

        #expect(actual == expected)
    }

    @Test("exponentialBackoff counts a negative initial delay or reconnection time as zero")
    func backoffNegativeDelay() {
        let reconnectionTime: Duration = .seconds(-2)
        let expected: Duration? = .zero
        var negativeInitial: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(-1), maxDelay: .seconds(30))
        var negativeServer: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30))

        let actualInitial = negativeInitial.delay(forAttempt: 1, reconnectionTime: nil)
        let actualServer = negativeServer.delay(forAttempt: 1, reconnectionTime: reconnectionTime)

        #expect(actualInitial == expected)
        #expect(actualServer == expected)
    }

    @Test("exponentialBackoff caps a first wait above the maximum at the maximum, and a negative maximum at zero")
    func backoffMaximumBelowFirstWait() {
        let reconnectionTime: Duration = .seconds(60)
        let expectedCapped: Duration? = .seconds(10)
        let expectedNegative: Duration? = .zero
        var capped: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(10))
        var negative: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(-1))

        let actualCapped = capped.delay(forAttempt: 1, reconnectionTime: reconnectionTime)
        let actualNegative = negative.delay(forAttempt: 1, reconnectionTime: nil)

        #expect(actualCapped == expectedCapped)
        #expect(actualNegative == expectedNegative)
    }

    @Test("Full jitter waits from zero up to the backoff's wait", .tags(.randomized), arguments: 0 ..< 50 as Range<UInt64>)
    func fullJitterBounds(seed: UInt64) throws {
        let attempts = 1 ... 8
        let nominal: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .full, using: Xoshiro256StarStar(seed: seed))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        for (wait, ceiling) in zip(actual, nominal) {
            let wait = try #require(wait)
            #expect(wait >= .zero && wait < ceiling)
        }
    }

    @Test("Equal jitter waits from half the backoff's wait up to all of it", .tags(.randomized), arguments: 0 ..< 50 as Range<UInt64>)
    func equalJitterBounds(seed: UInt64) throws {
        let attempts = 1 ... 8
        let nominal: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30), .seconds(30), .seconds(30)]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .equal, using: Xoshiro256StarStar(seed: seed))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        for (wait, ceiling) in zip(actual, nominal) {
            let wait = try #require(wait)
            #expect(wait >= ceiling / 2 && wait < ceiling)
        }
    }

    @Test("Jitter from the same seed gives the same waits, and copies of a strategy draw the same waits apart", .tags(.randomized))
    func jitterReproduces() {
        let seed: UInt64 = 42
        let attempts = 1 ... 6
        let original = BackoffReconnectionStrategy(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .full, using: Xoshiro256StarStar(seed: seed))
        var first = original
        var copy = original
        var reseeded = BackoffReconnectionStrategy(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .full, using: Xoshiro256StarStar(seed: seed))

        let expected = attempts.map { first.delay(forAttempt: $0, reconnectionTime: nil) }
        let actualCopy = attempts.map { copy.delay(forAttempt: $0, reconnectionTime: nil) }
        let actualReseeded = attempts.map { reseeded.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actualCopy == expected)
        #expect(actualReseeded == expected)
    }

    @Test("Jitter varies the waits from one draw to the next", .tags(.randomized))
    func jitterVaries() {
        let seed: UInt64 = 7
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(8), maxDelay: .seconds(8), jitter: .full, using: Xoshiro256StarStar(seed: seed))

        let actual = (1 ... 4).map { _ in sut.delay(forAttempt: 1, reconnectionTime: nil) }

        #expect(Set(actual).count > 1)
    }

    @Test("Full jitter from seed 42 waits the same on every platform and Swift release", .tags(.randomized))
    func fullJitterGolden() {
        let seed: UInt64 = 42
        let attempts = 1 ... 6
        let expected: [Duration?] = [
            Duration(secondsComponent: 0, attosecondsComponent: 83862971059882160),
            Duration(secondsComponent: 0, attosecondsComponent: 757960501325337216),
            Duration(secondsComponent: 2, attosecondsComponent: 720173644112557568),
            Duration(secondsComponent: 7, attosecondsComponent: 397543562603101184),
            Duration(secondsComponent: 15, attosecondsComponent: 868862628513644544),
            Duration(secondsComponent: 23, attosecondsComponent: 92183813027274752),
        ]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .full, using: Xoshiro256StarStar(seed: seed))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actual == expected)
    }

    @Test("Equal jitter from seed 42 waits the same on every platform and Swift release", .tags(.randomized))
    func equalJitterGolden() {
        let seed: UInt64 = 42
        let attempts = 1 ... 6
        let expected: [Duration?] = [
            Duration(secondsComponent: 0, attosecondsComponent: 541931485529941080),
            Duration(secondsComponent: 1, attosecondsComponent: 378980250662668608),
            Duration(secondsComponent: 3, attosecondsComponent: 360086822056278784),
            Duration(secondsComponent: 7, attosecondsComponent: 698771781301550592),
            Duration(secondsComponent: 15, attosecondsComponent: 934431314256822272),
            Duration(secondsComponent: 26, attosecondsComponent: 546091906513637376),
        ]
        var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30), jitter: .equal, using: Xoshiro256StarStar(seed: seed))

        let actual = attempts.map { sut.delay(forAttempt: $0, reconnectionTime: nil) }

        #expect(actual == expected)
    }

    @Test("exponentialBackoff without jitter matches doubling the first wait once per attempt after the first, capped", .tags(.randomized))
    func backoffMatchesReference() async {
        let milliseconds = Gen.int(in: 0 ... 10_000)
        let attempt = Gen.int(in: -2 ... 80)
        let server = Gen.int(in: 0 ... 10_000).optional
        await propertyCheck(count: 500, input: milliseconds, milliseconds, attempt, server) { initial, maximum, attempt, server in
            let initialDelay: Duration = .milliseconds(initial)
            let maxDelay: Duration = .milliseconds(maximum)
            let reconnectionTime = server.map { Duration.milliseconds($0) }
            func reference() -> Duration {
                let first = reconnectionTime ?? initialDelay
                guard attempt > 1 else {
                    return min(first, maxDelay)
                }
                var wait = first
                var doublings = attempt - 1
                if first == .zero {
                    wait = initialDelay == .zero ? .seconds(1) : initialDelay
                    doublings -= 1
                }
                wait = min(wait, maxDelay)
                for _ in 0 ..< doublings {
                    wait = min(wait * 2, maxDelay)
                }
                return wait
            }
            let expected: Duration? = reference()
            var sut: some ReconnectionStrategy = .exponentialBackoff(initialDelay: initialDelay, maxDelay: maxDelay)

            let actual = sut.delay(forAttempt: attempt, reconnectionTime: reconnectionTime)

            #expect(actual == expected)
        }
    }
}

#endif
