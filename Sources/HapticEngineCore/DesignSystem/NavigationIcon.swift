import SwiftUI

/// Native symbols on the three current pages and landscape shortcuts.
struct NavigationIcon: View {
    let name: String
    var body: some View { Image(systemName: name).resizable().scaledToFit() }
}
