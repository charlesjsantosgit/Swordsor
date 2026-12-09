import Foundation

/// The game talks to ONE link. This one rides on whichever path actually works:
///   • the nearby link (same network, or peer-to-peer Wi-Fi when the network isolates devices)
///   • the internet link (codes / join links) when one is active
/// Only messages from the active path are delivered, so a friend reachable both ways never lands hits twice.
final class ComboLink: Link {
    var onMessage: ((Msg) -> Void)?
    var log: (String) -> Void = { _ in }
    let lan: Link?
    var online: Link? {
        didSet {
            online?.onMessage = { [weak self] m in self?.deliver(m, from: .online) }
            lastActive = nil
        }
    }
    enum Path: String { case lan = "nearby", online = "internet" }
    private var lastActive: Path?

    init(lan: Link?) {
        self.lan = lan
        lan?.onMessage = { [weak self] m in self?.deliver(m, from: .lan) }
    }

    /// A link you set up on purpose (online) wins over whoever happens to be nearby.
    var active: Path? {
        if online?.connected == true { return .online }
        if lan?.connected == true { return .lan }
        return nil
    }
    var connected: Bool { active != nil }

    func send(_ m: Msg) {
        switch active {
        case .online: online?.send(m)
        case .lan: lan?.send(m)
        case nil: lan?.send(m); online?.send(m)     // still looking: knock on every door
        }
    }

    private func deliver(_ m: Msg, from p: Path) {
        let a = active
        if a != lastActive, let a { log("talking over the \(a.rawValue) link"); lastActive = a }
        if a == nil || a == p { onMessage?(m) }
    }
}
