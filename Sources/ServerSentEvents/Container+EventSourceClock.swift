// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Clocks
import DependencyInjection

extension Container {
    // Named for its module rather than `Container.clock`: an app, or another library it imports,
    // may declare a `Container.clock` of its own, and two such members from different modules make
    // every use of the name ambiguous where both are imported.
    // ContinuousClock rather than SuspendingClock: time the device spends asleep counts toward a
    // reconnection wait, so a stream that dropped before sleep reconnects on waking.
    // Unique: a clock keeps no state, so a new one per resolution costs nothing.
    /// The clock an event source waits on before it reconnects.
    ///
    /// Resolves to a `ContinuousClock`. Tests register a `TestClock` and advance it, so a
    /// reconnection's wait passes without real time going by.
    public static let eventSourceClock = Factory { AnyClock(ContinuousClock()) }
}

#endif
