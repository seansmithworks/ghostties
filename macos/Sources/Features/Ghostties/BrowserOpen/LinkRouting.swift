import Foundation

/// Where a Cmd-clicked link goes. A web link clicked in a Ghostties thread
/// opens in that thread's paired browser; everything else keeps the generic
/// opener.
enum LinkRouting {
    enum Route: Equatable {
        case paired
        case defaultBrowser
    }

    /// `sessionId` is the clicked surface's thread stamp (nil for split panes
    /// and non-Ghostties surfaces). `browserAvailable` says a window owns that
    /// thread and can host a browser. Only http(s) links that
    /// `UntrustedURL` allows are routed; files, mailto, other schemes and
    /// config-file opens never are.
    static func route(url: String, kind: Ghostty.Action.OpenURL.Kind, sessionId: UUID?, browserAvailable: Bool) -> Route {
        guard sessionId != nil, browserAvailable else { return .defaultBrowser }
        switch kind {
        case .unknown, .osc8: break
        case .text, .html: return .defaultBrowser
        }
        guard case .allow(let parsed) = UntrustedURL(url).decision,
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return .defaultBrowser }
        return .paired
    }
}
