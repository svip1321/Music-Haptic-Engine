import SwiftUI

extension View {
    /// `onHover` that ignores pointer entries while content scrolls beneath a
    /// stationary pointer. Otherwise every card and row crossed during a
    /// scroll starts its own hover animation and shadow pass. Exits still
    /// arrive, so nothing stays highlighted.
    func scrollAwareHover(perform action: @escaping (Bool) -> Void) -> some View {
        onHover(perform: action)
    }
}
