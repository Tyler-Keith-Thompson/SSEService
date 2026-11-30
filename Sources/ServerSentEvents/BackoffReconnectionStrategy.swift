// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Sampling

// Written here rather than built on Afluent's ExponentialBackoffStrategy and BackoffJitter (1.1.50):
// that strategy is an actor that sleeps on the clock itself and spends one count across every
// caller, so two iterations of a sequence would share it, and its first wait is fixed when it is
// made, where this one starts from the server's `retry:`. BackoffJitter's `jittered(_:upTo:)` is
// internal, so its jitter can't be applied to a wait computed here either. Switch to Afluent once
// it offers a backoff as a pure function from the attempt to its wait (AFLU-81).
/// Waits longer before each attempt in a row, doubling the wait up to a ceiling, and starts over
/// once a stream delivers data.
///
/// The wait before the first attempt is the server's reconnection time, or the initial delay when
/// the server hasn't set one with `retry:`. Each attempt that fails doubles the next wait, up to the
/// maximum delay. When that first wait is zero (after `retry: 0`, or with a zero initial delay),
/// the second attempt waits the initial delay instead, or 1 second when that is zero too, and the
/// doubling goes on from there, so a connection that keeps failing fast doesn't spin. Jitter
/// spreads the waits of many clients that lost the same server at once, so they don't all
/// reconnect together. It never stops.
///
/// Spell it ``ReconnectionStrategy/exponentialBackoff(initialDelay:maxDelay:jitter:using:)``:
///
/// ```swift
/// let events = eventSource.get(url).reconnecting(with: .exponentialBackoff(maxDelay: .seconds(60), jitter: .full))
/// ```
public struct BackoffReconnectionStrategy: ReconnectionStrategy {
    /// How each wait is randomized, after "Exponential Backoff and Jitter" (AWS Architecture Blog).
    public enum Jitter: Hashable, Sendable {
        /// The wait exactly.
        case none
        /// Anywhere from zero up to the wait.
        case full
        /// Half the wait, plus anywhere up to the other half.
        case equal
    }

    /// The first wait when the server hasn't set a reconnection time.
    public let initialDelay: Duration
    /// The longest wait, before jitter.
    public let maxDelay: Duration
    /// How each wait is randomized.
    public let jitter: Jitter
    /// The source of the jitter's randomness. Each copy of the strategy starts from the
    /// generator's state when it was copied: a seeded generator gives every copy, and every client
    /// seeded alike, the same waits, so seed one only in tests. `SystemRandomNumberGenerator` holds
    /// no state, so each copy draws different waits.
    private var generator: any RandomNumberGenerator & Sendable

    /// A backoff that doubles its wait before each attempt in a row.
    ///
    /// - Parameters:
    ///   - initialDelay: The first wait when the server hasn't set a reconnection time. One below
    ///     zero counts as zero.
    ///   - maxDelay: The longest wait, before jitter. One below zero counts as zero.
    ///   - jitter: How each wait is randomized.
    ///   - generator: The source of the jitter's randomness. A seeded generator gives every copy of
    ///     the strategy, and every client seeded alike, the same waits, so seed one only in tests.
    ///     The default, `SystemRandomNumberGenerator`, gives each copy different waits.
    public init(
        initialDelay: Duration = .seconds(3),
        maxDelay: Duration = .seconds(30),
        jitter: Jitter = .none,
        using generator: some RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()
    ) {
        self.initialDelay = initialDelay
        self.maxDelay = maxDelay
        self.jitter = jitter
        self.generator = generator
    }

    /// The server's reconnection time, or the initial delay, doubled once per attempt after the
    /// first and capped at the maximum delay, then jittered.
    ///
    /// When that first wait is zero, attempts after the first double from the initial delay
    /// instead, or from 1 second when that is zero too: the second attempt waits it, the third
    /// twice it, and so on. So only the first attempt waits zero, unless the maximum delay is zero.
    ///
    /// - Parameters:
    ///   - attempt: Which attempt in a row the wait comes before, from 1; one below 1 counts as 1.
    ///   - reconnectionTime: The server's reconnection time, if it has set one.
    /// - Returns: The wait; never `nil`.
    /// - Complexity: O(log(*m* / *d*)), where *m* is the maximum delay and *d* the first wait.
    public mutating func delay(forAttempt attempt: Int, reconnectionTime: Duration?) -> Duration? {
        let ceiling = max(maxDelay, .zero)
        let attempt = max(attempt, 1)
        let first = max(reconnectionTime ?? initialDelay, .zero)
        // A zero wait never grows by doubling, so a connection that fails at once would be retried
        // at once for ever. After a zero first wait, the second attempt waits a nonzero base and
        // later ones double from it.
        let fallback = initialDelay > .zero ? initialDelay : .seconds(1)
        var wait = min(first > .zero || attempt == 1 ? first : fallback, ceiling)
        var doublings = first > .zero ? attempt - 1 : max(attempt - 2, 0)
        // Each doubling stays at or below the ceiling, so it can't overflow, and the loop ends once
        // the wait reaches it (or is zero), whatever the attempt.
        while doublings > 0, wait > .zero, wait < ceiling {
            wait = wait > ceiling / 2 ? ceiling : wait * 2
            doublings -= 1
        }
        switch jitter {
        case .none:
            return wait
        case .full:
            return wait * generator.uniform()
        case .equal:
            return wait / 2 + wait / 2 * generator.uniform()
        }
    }
}

extension ReconnectionStrategy where Self == BackoffReconnectionStrategy {
    /// Waits longer before each attempt in a row, doubling the wait up to a ceiling, and starts
    /// over once a stream delivers data.
    ///
    /// - Parameters:
    ///   - initialDelay: The first wait when the server hasn't set a reconnection time. One below
    ///     zero counts as zero.
    ///   - maxDelay: The longest wait, before jitter. One below zero counts as zero.
    ///   - jitter: How each wait is randomized.
    ///   - generator: The source of the jitter's randomness. A seeded generator gives every copy of
    ///     the strategy, and every client seeded alike, the same waits, so seed one only in tests.
    ///     The default, `SystemRandomNumberGenerator`, gives each copy different waits.
    /// - Returns: The strategy.
    public static func exponentialBackoff(
        initialDelay: Duration = .seconds(3),
        maxDelay: Duration = .seconds(30),
        jitter: BackoffReconnectionStrategy.Jitter = .none,
        using generator: some RandomNumberGenerator & Sendable = SystemRandomNumberGenerator()
    ) -> BackoffReconnectionStrategy {
        BackoffReconnectionStrategy(initialDelay: initialDelay, maxDelay: maxDelay, jitter: jitter, using: generator)
    }
}

#endif
