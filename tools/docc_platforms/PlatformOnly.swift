/// A type every platform has.
public struct Everywhere: Sendable {
    /// Makes one.
    public init() {}
}

#if canImport(UIKit)
/// A type only platforms with UIKit have.
public struct UIKitOnly: Sendable {
    /// Makes one.
    public init() {}
}
#endif
