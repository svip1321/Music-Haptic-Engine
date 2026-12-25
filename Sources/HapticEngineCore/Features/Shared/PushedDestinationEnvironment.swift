import SwiftUI

private struct PushedDestinationKey: EnvironmentKey {
    static let defaultValue: Destination? = nil
}

extension EnvironmentValues {
    /// The navigation entry a pushed page belongs to, even after it shows another platform's page.
    var pushedDestination: Destination? {
        get { self[PushedDestinationKey.self] }
        set { self[PushedDestinationKey.self] = newValue }
    }
}

