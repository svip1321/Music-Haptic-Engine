/// On-device language assets may be downloaded only when network state is established.
struct LocalNetworkState {
    let isKnown: Bool
    let connected: Bool
    let expensive: Bool
    let constrained: Bool
    static let unknown = Self(isKnown: false, connected: false, expensive: false, constrained: false)
}
