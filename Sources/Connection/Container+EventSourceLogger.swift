// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import DependencyInjection
import Logging

extension Container {
    // Here rather than in ServerSentEvents, or a module of its own: the transport logs through it
    // too, and ServerSentEvents already depends on Connection.
    // Named for its module rather than `Container.logger`, which an app, or another library it
    // imports, may declare too, making every use of the name ambiguous where both are imported.
    // Unique: a Logger is a value. Each event source gets one when it's built, but the cached
    // transport keeps the one it was built with, hence the doc's "register at startup".
    /// The logger the transport and every event source log a connection's lifecycle to.
    ///
    /// Resolves to `Logger(label: "SSEService")`, with the handler the app bootstrapped the logging
    /// system with. Register your own `Logger` to send the logs somewhere else, with any
    /// `LogHandler`: one backed by OSLog, one of your own, or `SwiftLogNoOpLogHandler()` to silence
    /// them:
    ///
    /// ```swift
    /// Container.eventSourceLogger.register {
    ///     Logger(label: "SSEService", factory: { _ in SwiftLogNoOpLogHandler() })
    /// }
    /// ```
    ///
    /// Each connection logs at `debug` when it connects and when it waits to reconnect (with the
    /// attempt and the wait), at `info` when a stream opens, and at `error` when a failure ends the
    /// stream. Cancellation logs nothing. A request is logged by its method, scheme, host, port and
    /// path alone, and no log call here includes header values, query strings or event data, which
    /// may hold credentials. The transport hands the logger to AsyncHTTPClient at `debug` or above,
    /// as its `trace` messages include whole response parts; a `LogHandler` that ignores the
    /// `logLevel` it's given would let those through.
    ///
    /// Register the logger, and bootstrap the logging system, at startup, before the first event
    /// source or transport resolves: the transport is cached and keeps the logger it was built
    /// with.
    public static let eventSourceLogger = Factory { Logger(label: "SSEService") }
}

#endif
