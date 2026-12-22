import Foundation

nonisolated enum RecoveryURL {
    /// A link can only request the recovery screen; never accepts paths or commands.
    static func matches(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "swissknife" &&
        url.host?.lowercased() == "recovery" &&
        (url.path.isEmpty || url.path == "/") &&
        url.user == nil && url.password == nil && url.port == nil &&
        url.query == nil && url.fragment == nil
    }
}
