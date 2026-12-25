import Combine
import Foundation
import UIKit

/// The media surface is visible through transient Control/Notification Center
/// overlays. Publish only real visibility changes, not focus changes, so
/// retained native lyric and Metal views do not redraw when a shade moves.
final class MainWindowVisibility: ObservableObject {
    static let shared = MainWindowVisibility()
    @Published private(set) var isVisible: Bool
    private var observers: [NSObjectProtocol] = []
    private init() {
        isVisible = UIApplication.shared.applicationState != .background
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName:UIApplication.didEnterBackgroundNotification,object:nil,queue:.main) { [weak self] _ in
                self?.setVisible(false)
            },
            center.addObserver(forName:UIApplication.willEnterForegroundNotification,object:nil,queue:.main) { [weak self] _ in
                self?.setVisible(true)
            },
            center.addObserver(forName:UIApplication.didBecomeActiveNotification,object:nil,queue:.main) { [weak self] _ in
                self?.setVisible(true)
            }
        ]
    }
    private func setVisible(_ visible:Bool) {
        if visible != isVisible {isVisible=visible}
    }
}
