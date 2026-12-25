import SwiftUI

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    @Published var current: Toast?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ message: String) {
        current = Toast(message: HapticL10n.raw(message))
        dismissTask?.cancel()
        dismissTask = Task {
            // Longer explanations stay long enough to be read.
            let lines = message.split(separator: "\n").count
            try? await Task.sleep(for: .seconds(min(3 + 1.5 * Double(max(0, lines - 1)), 9)))
            guard !Task.isCancelled else { return }
            current = nil
        }
    }
}

