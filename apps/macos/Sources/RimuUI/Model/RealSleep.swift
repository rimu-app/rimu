/// How the app waits when nothing else is asked for.
public enum RealSleep {
    /// `Task.sleep(for:)`, as the default of the `sleep` parameters that tests replace.
    ///
    /// It is stored here instead of written as a closure in each parameter
    /// list. Swift 6.3 and older (Xcode 26) compile such a default into the
    /// module and again into its tests, in debug builds with different memory
    /// needs, and mixing the two crashes
    /// (https://github.com/swiftlang/swift/issues/92017).
    public static let wait: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
}
