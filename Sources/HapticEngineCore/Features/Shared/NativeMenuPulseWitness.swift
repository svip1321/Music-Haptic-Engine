import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A passive touch-down witness for the system menu. It deliberately never
/// recognizes a gesture, cancels touches, or performs a menu action. The
/// real Menu remains the sole owner of opening and item selection.
struct LibraryMenuPulseWitness: UIViewRepresentable {
    let enabled:Bool
    let onPulse:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeUIView(context:Context)->LibraryMenuPulseAnchor { .init() }
    func updateUIView(_ view:LibraryMenuPulseAnchor,context:Context) {
        view.enabled=enabled && !reduceMotion
        view.onPulse=onPulse
    }
    static func dismantleUIView(_ view:LibraryMenuPulseAnchor,coordinator:()) { view.detach() }
}

@MainActor
final class LibraryMenuPulseAnchor:UIView,UIGestureRecognizerDelegate {
    var enabled=false
    var onPulse:(()->Void)?
    private weak var installedWindow:UIWindow?
    private lazy var witness:LibraryMenuPassivePress = {
        let g=LibraryMenuPassivePress(target:nil,action:nil)
        g.cancelsTouchesInView=false
        g.delaysTouchesBegan=false;g.delaysTouchesEnded=false
        g.delegate=self
        g.onPress={ [weak self] in
            guard let self,self.enabled,UIApplication.shared.applicationState == .active else {return}
            self.onPulse?()
        }
        return g
    }()
    override init(frame:CGRect) {
        super.init(frame:frame)
        isUserInteractionEnabled=false
        accessibilityElementsHidden=true
    }
    required init?(coder:NSCoder) {nil}
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if installedWindow !== window {
            detach()
            if let window {
                installedWindow=window
                window.addGestureRecognizer(witness)
            }
        }
    }
    func detach() {
        installedWindow?.removeGestureRecognizer(witness)
        installedWindow=nil
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,shouldReceive touch:UITouch)->Bool {
        guard enabled,UIApplication.shared.applicationState == .active,let window,window === installedWindow,
              touch.type == .direct || touch.type == .indirectPointer,
              bounds.width>0,bounds.height>0,bounds.contains(touch.location(in:self)) else {return false}
        // Ignore retained hidden tab views or hidden/covered presentation surfaces.
        var ancestor:UIView?=self
        while let view=ancestor {
            if view.isHidden || view.alpha<0.01 {return false}
            if view === window {break}
            ancestor=view.superview
        }
        return true
    }
    func gestureRecognizer(_ gestureRecognizer:UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other:UIGestureRecognizer)->Bool { true }
}

@MainActor
private final class LibraryMenuPassivePress:UIGestureRecognizer {
    var onPress:(()->Void)?
    private var reported=false
    override func touchesBegan(_ touches:Set<UITouch>,with event:UIEvent) {
        guard !reported else {return}
        reported=true
        onPress?()
        // No .began/.recognized state: this observer never claims touch.
    }
    override func touchesEnded(_ touches:Set<UITouch>,with event:UIEvent) { state = .failed }
    override func touchesCancelled(_ touches:Set<UITouch>,with event:UIEvent) { state = .failed }
    override func reset() { reported=false;super.reset() }
}

