import SwiftUI

/// A single independent agreement; never presents a login or platform page.
struct FirstLaunchOnboarding: ViewModifier {
    @AppStorage(Disclaimer.acceptedVersionKey) private var accepted = 0
    @State private var presented = false
    func body(content: Content) -> some View {
        content
            .task {
                guard !HapticEnginePaths.isOfflineUITest else { return }
                presented = accepted < Disclaimer.version
            }
            .sheet(isPresented: $presented) {
                DisclaimerView(onAgree: {
                    accepted = Disclaimer.version
                    presented = false
                })
                .interactiveDismissDisabled()
            }
    }
}
