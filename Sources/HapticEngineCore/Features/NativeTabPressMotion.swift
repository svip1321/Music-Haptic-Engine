import Foundation
import CoreGraphics

enum NativeTabCueTapPolicy {
    static func acceptsTranslation(_ delta: CGPoint) -> Bool {
        // Reject the same horizontal movement the native bar pan witness
        // treats as a drag, including if a placement change reset that witness.
        !(abs(delta.x) >= 9 && abs(delta.x) > abs(delta.y) * 1.22)
    }
}

/// Limit identification to the compact control's side of the accessory,
/// even when UIKit keeps invisible expanded leaves during its transition.
enum NativeCompactTabGlyphPolicy {
    static func region(in window: CGRect, accessory: CGRect, safeLeading: CGFloat,
                       rightToLeft: Bool) -> CGRect? {
        let gap = rightToLeft ? window.maxX - accessory.maxX : accessory.minX - window.minX
        let outer = max(safeLeading, 0)
        let inner = min(gap - 2, outer + 86)
        guard window.width > 0, accessory.width > 72, accessory.height >= 24,
              inner - outer >= 30 else { return nil }
        return CGRect(x: rightToLeft ? window.maxX - inner : window.minX + outer,
                      y: accessory.minY - 8, width: inner - outer, height: accessory.height + 16)
    }

    static func accepts(_ frame: CGRect, in region: CGRect) -> Bool {
        (12...48).contains(frame.width) && (12...48).contains(frame.height)
            && region.contains(frame) && abs(frame.midY - region.midY) <= 12
    }

    static func layers(_ frames: [CGRect], in region: CGRect) -> [Int] {
        let candidates = frames.indices.filter { accepts(frames[$0], in: region) }
        guard let best = candidates.min(by: {
            score(frames[$0], in: region) < score(frames[$1], in: region)
        }) else { return [] }
        let center = CGPoint(x: frames[best].midX, y: frames[best].midY)
        // Only animate copies sitting on the same center. Competing centers
        // mean the native layout is still changing or not the compact glyph.
        guard candidates.allSatisfy({
            hypot(frames[$0].midX - center.x, frames[$0].midY - center.y) < 5
        }) else { return [] }
        return candidates
    }

    private static func score(_ frame: CGRect, in region: CGRect) -> CGFloat {
        hypot(frame.midX - region.midX, frame.midY - region.midY)
    }
}

#if os(iOS) && compiler(>=6.2)
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Synchronous, per-window and visual only; no navigation or playback delegate.
@MainActor
final class NativeCompactPlaybackCue {
    var play: ((Date) -> Void)?
    func send(_ date:Date) { play?(date) }
}

/// One gesture recognized against the actual tab hit area at touch-down.
@available(iOS 26.0, *)
@MainActor
struct NativeTabCueAdmission {
    let touch: UITouch
    let start: CGPoint
    let index: Int?

    func remainsTap(in window: UIWindow) -> Bool {
        let point = touch.location(in: window)
        return NativeTabCueTapPolicy.acceptsTranslation(.init(x: point.x - start.x, y: point.y - start.y))
    }
}

/// The native bar owns hit testing, selection, the glass and compaction. Its
/// expanded icon slots get one vector skin which remains mounted at rest and
/// in motion. The compact platter (and every native title) stays native.
@available(iOS 26.0, *)
@MainActor
final class NativeTabPressMotion: NSObject, UIGestureRecognizerDelegate {
    private weak var controller: UITabBarController?
    private weak var window: UIWindow?
    private var entries: [Entry] = []
    private var link: CADisplayLink?
    private var compactLink: CADisplayLink?
    private var compactIcons: [Icon] = []
    private var compactIndex: Int?
    private var compactStart: CFTimeInterval = 0
    private var compactStartPose = Pose.rest
    private var compactPose = Pose.rest
    private var start: CFTimeInterval = 0
    private var startPose = Pose.rest
    private var pose = Pose.rest
    private var motionUnit: CGFloat = 0.58
    private var selectedTint = UIColor(Theme.accent)
    private var sequence: UInt = 0
    private var axis = DragAxis.waiting
    private var dragOriginIndex: Int?
    private var gestureGeneration: UInt = 0
    private var release: Task<Void, Never>?
    private var loadArtwork: Task<Void, Never>?
    private enum Motion { case spring, settle }
    private var motion = Motion.spring
    private enum DragAxis { case waiting, horizontal, rejected }
    var onTabTap: ((Int, UITouch, Date) -> Date)?
    private var admittedTap: NativeTabCueAdmission?
    var isInline = false {
        didSet {
            guard isInline != oldValue else { return }
            if isInline {
                invalidateGesture()
                settle()
            } else {
                stopCompactMotion()
                DispatchQueue.main.async { [weak self] in self?.refresh() }
            }
        }
    }

    private struct Icon {
        let native: UIImageView
        let vector: TabMotionGlyph
        let originalMask: CALayer?
        let suppression: CALayer
        let neutral: CGAffineTransform
        let constraints: [NSLayoutConstraint]
    }

    private struct Title {
        let view: UILabel
        let neutral: CGAffineTransform
    }

    private struct Entry {
        let icons: [Icon]
        let titles: [Title]
    }

    private struct ItemViews {
        let icons: [UIImageView]
        let titles: [UILabel]
        let titleRect: CGRect
    }

    private lazy var tap: UITapGestureRecognizer = {
        let recognizer = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        return recognizer
    }()

    private lazy var drag: NativeTabDragWitness = {
        let recognizer = NativeTabDragWitness(target: nil, action: nil)
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        recognizer.began = { [weak self] in self?.dragStarted() }
        recognizer.moved = { [weak self] translation in self?.dragMoved(translation) }
        recognizer.ended = { [weak self] translation, cancelled in
            self?.dragEnded(translation, cancelled: cancelled)
        }
        return recognizer
    }()

    func attach(window: UIWindow, tabs: UITabBarController, selectedTint: UIColor) {
        self.selectedTint = selectedTint
        guard self.window !== window || controller !== tabs else {
            refresh()
            return
        }
        detach()
        self.window = window
        controller = tabs
        window.addGestureRecognizer(tap)
        window.addGestureRecognizer(drag)
        refresh()
        loadArtwork = Task { @MainActor [weak self] in
            // The first layout can be deferred until after SwiftUI creates the
            // native tab controller and builds the glass copies.
            for interval in [20, 60, 140] {
                do { try await Task.sleep(for: .milliseconds(interval)) } catch { return }
                guard let self, self.entries.isEmpty else { return }
                self.refresh()
            }
        }
    }

    func detach() {
        window?.removeGestureRecognizer(tap)
        window?.removeGestureRecognizer(drag)
        admittedTap = nil
        invalidateGesture()
        loadArtwork?.cancel()
        loadArtwork = nil
        stopCompactMotion()
        stopMotion()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeArtwork()
        CATransaction.commit()
        pose = .rest
        controller = nil
        window = nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tap { admittedTap = nil }
        guard let controller, let window, canAnimate(controller), let hit = touch.view else { return false }
        let bar = controller.tabBar
        let point = touch.location(in: bar)
        guard hit !== bar, hit.isDescendant(of: bar), bar.window === window,
              bar.bounds.contains(point) else { return false }
        if gestureRecognizer === tap {
            let index = itemViews(in: bar).flatMap { slots in
                slots.indices.min {
                    abs(slots[$0].titleRect.midX - point.x) < abs(slots[$1].titleRect.midX - point.x)
                }
            }
            admittedTap = NativeTabCueAdmission(touch: touch, start: touch.location(in: window), index: index)
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let admitted = admittedTap else { return }
        admittedTap = nil
        guard recognizer.state == .ended, let controller, let window,
              axis != .horizontal, admitted.remainsTap(in: window) else { return }
        sequence &+= 1
        let token = sequence
        let recognizedAt = Date()
        // UIKit commits its selection first. The touch already passed its
        // original expanded hit test. A placement change or the next touch
        // can suppress the native skin spring, but not the mini-player cue.
        DispatchQueue.main.async { [weak self, weak controller, weak window] in
            guard let self, let controller, let window,
                  self.controller === controller, self.window === window else { return }
            let date: Date
            if let target = admitted.index ?? self.selectedIndex(in: controller) {
                date = self.onTabTap?(target, admitted.touch, recognizedAt) ?? recognizedAt
            } else { date = recognizedAt }
            guard self.sequence == token else { return }
            self.beginPress(at: date)
        }
    }

    private func dragStarted() {
        invalidateGesture()
        guard let controller, canAnimate(controller) else { return }
        dragOriginIndex = selectedIndex(in: controller)
    }

    private func dragMoved(_ delta: CGPoint) {
        guard dragOriginIndex != nil, let controller, canAnimate(controller) else { return }
        if axis == .waiting, max(abs(delta.x), abs(delta.y)) >= 9 {
            if abs(delta.x) > abs(delta.y) * 1.22 {
                axis = .horizontal
                sequence &+= 1
                // Interrupt from the current visual pose, never from frame zero.
                settle()
            } else if abs(delta.y) > abs(delta.x) {
                axis = .rejected
            }
        }
        if axis == .horizontal {
            DispatchQueue.main.async { [weak self] in self?.refreshTint() }
        }
    }

    private func dragEnded(_ delta: CGPoint, cancelled: Bool) {
        if !cancelled { dragMoved(delta) }
        guard !cancelled, axis == .horizontal,
              abs(delta.x) >= 9, abs(delta.x) > abs(delta.y) * 1.22,
              let origin = dragOriginIndex, let controller, canAnimate(controller) else { return }
        let token = gestureGeneration
        release?.cancel()
        // Don't initiate or redirect navigation. Wait for UIKit's post-release
        // decision to settle over consecutive display time samples. A cancelled
        // or reversed swipe returns to the original index and never springs.
        release = Task { @MainActor [weak self] in
            var prior: Int?
            for _ in 0..<8 {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                guard let self, token == self.gestureGeneration, let controller = self.controller,
                      self.canAnimate(controller) else { return }
                let current = self.selectedIndex(in: controller)
                self.refreshTint()
                if current != origin, current == prior, current != nil {
                    self.beginPress()
                    return
                }
                prior = current
            }
        }
    }

    private func invalidateGesture() {
        sequence &+= 1
        gestureGeneration &+= 1
        release?.cancel()
        release = nil
        dragOriginIndex = nil
        axis = .waiting
    }

    private func expanded(_ controller: UITabBarController) -> Bool {
        guard !isInline, !controller.isTabBarHidden, !controller.tabBar.isHidden,
              controller.tabBar.window === window else { return false }
        if let accessory = controller.bottomAccessory?.contentView,
           accessory.window != nil, accessory.traitCollection.tabAccessoryEnvironment == .inline {
            return false
        }
        return true
    }

    private func canAnimate(_ controller: UITabBarController) -> Bool {
        expanded(controller) && !UIAccessibility.isReduceMotionEnabled
    }

    private func selectedIndex(in controller: UITabBarController) -> Int? {
        controller.tabBar.selectedItem.flatMap { controller.tabBar.items?.firstIndex(of: $0) }
    }

    /// Identify only the three real expanded item slots. The compact platter
    /// cannot match three separated native titles, and never gets replaced.
    private func itemViews(in bar: UITabBar) -> [ItemViews]? {
        guard let items = bar.items, items.count == 3 else { return nil }
        var icons: [UIImageView] = []
        var titles: [UILabel] = []
        func collect(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if let label = view as? UILabel, label.text?.isEmpty == false { titles.append(label) }
            if let image = view as? UIImageView, image.image != nil { icons.append(image) }
            for child in view.subviews { collect(child) }
        }
        for child in bar.subviews { collect(child) }
        func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: bar) }
        func visibleFrame(_ view: UIView) -> Bool {
            let r = frame(view)
            return r.width > 6 && r.height > 5 && bar.bounds.insetBy(dx: -1, dy: -1).contains(r)
        }
        var result: [ItemViews] = []
        for item in items {
            guard let title = item.title,
                  let label = titles.last(where: { $0.text == title && visibleFrame($0) }) else { return nil }
            let labelRect = frame(label)
            let ownTitles = titles.filter { $0.text == title && abs(frame($0).midX - labelRect.midX) < 3 && visibleFrame($0) }
            let ownIcons = icons.filter {
                let r = frame($0)
                return visibleFrame($0) && (12...45).contains(r.width) && (12...45).contains(r.height)
                    && abs(r.midX - labelRect.midX) < 5 && r.midY < labelRect.minY
                    && labelRect.minY - r.maxY < 20
            }
            guard !ownIcons.isEmpty, ownIcons.allSatisfy({ $0.superview != nil }) else { return nil }
            result.append(.init(icons: ownIcons, titles: ownTitles, titleRect: labelRect))
        }
        let centers = result.map(\.titleRect.midX).sorted()
        guard zip(centers, centers.dropFirst()).allSatisfy({ $0.1 - $0.0 > 25 }),
              Set(result.flatMap { $0.icons.map(ObjectIdentifier.init) }).count == result.reduce(0, { $0 + $1.icons.count })
        else { return nil }
        return result
    }

    private func refresh() {
        guard let controller, expanded(controller) else { return }
        let bar = controller.tabBar
        guard let items = itemViews(in: bar) else { return }
        let currentIcons = entries.flatMap { $0.icons }.map { ObjectIdentifier($0.native) }
        let currentTitles = entries.flatMap { $0.titles }.map { ObjectIdentifier($0.view) }
        let incomingIcons = items.flatMap { $0.icons }.map(ObjectIdentifier.init)
        let incomingTitles = items.flatMap { $0.titles }.map(ObjectIdentifier.init)
        if currentIcons == incomingIcons, currentTitles == incomingTitles,
           entries.allSatisfy({ entry in entry.icons.allSatisfy { $0.native.layer.mask === $0.suppression } }) {
            refreshTint()
            return
        }
        // Atomically remove stale pairs and skin the current actual native
        // leaves in their own selected/normal clipping containers, not in an
        // overlay floating over the tab bar.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        removeArtwork()
        let centers = items.map(\.titleRect.midX).sorted()
        motionUnit = (centers[2] - centers[0]) / 416
        for (index, item) in items.enumerated() {
            let icons: [Icon] = item.icons.compactMap { native in
                mountSkin(on: native, index: index)
            }
            entries.append(Entry(icons: icons, titles: item.titles.map {
                Title(view: $0, neutral: $0.transform)
            }))
        }
        render(pose, in: controller)
        CATransaction.commit()
    }

    private func mountSkin(on native: UIImageView, index: Int) -> Icon? {
        guard let parent = native.superview else { return nil }
        let size = native.bounds.size
        let frame = CGRect(x: native.center.x - size.width / 2, y: native.center.y - size.height / 2,
                           width: size.width, height: size.height)
        let glyph = TabMotionGlyph(kind: index, frame: frame)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        parent.insertSubview(glyph, aboveSubview: native)
        let layout = [
            glyph.widthAnchor.constraint(equalTo: native.widthAnchor),
            glyph.heightAnchor.constraint(equalTo: native.heightAnchor),
            glyph.centerXAnchor.constraint(equalTo: native.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: native.centerYAnchor)
        ]
        NSLayoutConstraint.activate(layout)
        let mask = CALayer() // the native image still owns hit testing and layout
        let original = native.layer.mask
        native.layer.mask = mask
        return Icon(native: native, vector: glyph, originalMask: original, suppression: mask,
                    neutral: native.transform, constraints: layout)
    }

    private func unmountSkin(_ icon: Icon) {
        NSLayoutConstraint.deactivate(icon.constraints)
        icon.vector.removeFromSuperview()
        if icon.native.layer.mask === icon.suppression { icon.native.layer.mask = icon.originalMask }
    }

    private func compactRegion(in controller: UITabBarController) -> CGRect? {
        guard let window, !UIAccessibility.isReduceMotionEnabled, !controller.isTabBarHidden,
              !controller.tabBar.isHidden, controller.tabBar.window === window,
              let accessory = controller.bottomAccessory?.contentView, accessory.window === window,
              isInline || accessory.traitCollection.tabAccessoryEnvironment == .inline else { return nil }
        let rtl = controller.tabBar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return NativeCompactTabGlyphPolicy.region(
            in: window.bounds, accessory: accessory.convert(accessory.bounds, to: window),
            safeLeading: rtl ? window.safeAreaInsets.right : window.safeAreaInsets.left, rightToLeft: rtl
        )
    }

    private func compactImages(in controller: UITabBarController, region: CGRect) -> [UIImageView] {
        guard let window, let item = controller.tabBar.selectedItem else { return [] }
        var candidates: [(UIImageView, CGRect)] = []
        func collect(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if let image = view as? UIImageView, image.image != nil, image.window === window {
                let f = image.convert(image.bounds, to: window)
                if NativeCompactTabGlyphPolicy.accepts(f, in: region) { candidates.append((image, f)) }
            }
            for child in view.subviews { collect(child) }
        }
        for child in controller.tabBar.subviews { collect(child) }
        let known = [item.image, item.selectedImage].compactMap { $0 }
        let exact = candidates.filter { view, _ in
            known.contains { $0.isEqual(view.image) }
        }
        if !exact.isEmpty {
            let centers = exact.map { CGPoint(x: $0.1.midX, y: $0.1.midY) }
            candidates = candidates.filter { _, f in
                centers.contains { hypot(f.midX - $0.x, f.midY - $0.y) < 5 }
            }
        }
        return NativeCompactTabGlyphPolicy.layers(candidates.map { $0.1 }, in: region).map { candidates[$0].0 }
    }

    func playTransportGlyphs(at date:Date) {
        let age=max(0,Date().timeIntervalSince(date))
        guard age < Pose.duration, let controller, !UIAccessibility.isReduceMotionEnabled else { return }
        if expanded(controller) {
            stopCompactMotion()
            beginPress(at:date)
        } else {
            playCompactGlyph(at:date)
        }
    }

    private func playCompactGlyph(at date:Date) {
        guard let controller, let region = compactRegion(in: controller),
              let index = selectedIndex(in: controller), (0..<3).contains(index) else {
            stopCompactMotion()
            return
        }
        if compactIndex != index || !compactArtworkIsCurrent(in: region) {
            stopCompactMotion()
            let leaves = compactImages(in: controller, region: region)
            guard !leaves.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // UIKit can reuse an expanded image slot when it minimizes.
            // Remove that skin before fitting the compact one to the slot.
            if entries.contains(where: { entry in
                entry.icons.contains { icon in leaves.contains(where: { $0 === icon.native }) }
            }) {
                stopMotion()
                removeArtwork()
                pose = .rest
            }
            compactIcons = leaves.compactMap { mountSkin(on: $0, index: index) }
            compactIndex = index
            renderCompactPose()
            CATransaction.commit()
        }
        guard !compactIcons.isEmpty else { return }
        compactStart = CACurrentMediaTime()-max(0,Date().timeIntervalSince(date))
        compactStartPose = compactPose
        guard compactLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tickCompact(_:)))
        link.preferredFrameRateRange = AppDisplayMotion.range(maximumFPS: window?.windowScene?.screen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        compactLink = link
    }

    private func compactArtworkIsCurrent(in region: CGRect) -> Bool {
        guard let window, !compactIcons.isEmpty else { return false }
        return compactIcons.allSatisfy {
            $0.native.window === window && $0.native.superview === $0.vector.superview
                && $0.native.layer.mask === $0.suppression
                && NativeCompactTabGlyphPolicy.accepts($0.native.convert($0.native.bounds, to: window), in: region)
        }
    }

    @objc private func tickCompact(_ link: CADisplayLink) {
        guard let controller, let region = compactRegion(in: controller),
              compactIndex == selectedIndex(in: controller), compactArtworkIsCurrent(in: region) else {
            stopCompactMotion()
            return
        }
        let elapsed = max(0, link.targetTimestamp - compactStart)
        guard elapsed < Pose.duration else { stopCompactMotion(); return }
        compactPose = Pose.at(elapsed, from: compactStartPose, unit: motionUnit)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderCompactPose()
        CATransaction.commit()
    }

    private func renderCompactPose() {
        for skin in compactIcons { renderIcon(skin, pose: compactPose, tint: selectedTint) }
    }

    private func stopCompactMotion() {
        compactLink?.invalidate()
        compactLink = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        compactIcons.forEach { unmountSkin($0) }
        CATransaction.commit()
        compactIcons.removeAll()
        compactIndex = nil
        compactPose = .rest
    }

    private func removeArtwork() {
        for entry in entries {
            for title in entry.titles { title.view.transform = title.neutral }
            for icon in entry.icons { unmountSkin(icon) }
        }
        entries.removeAll()
    }

    private func beginPress(at date:Date? = nil) {
        guard let controller, canAnimate(controller) else { return }
        // The native bar is already mounted during ordinary transport taps.
        // Re-discover only on a layout/attachment change, not every press.
        let attached = entries.count == 3 && entries.allSatisfy { entry in
            !entry.icons.isEmpty && entry.icons.allSatisfy { skin in
                skin.native.window === window && skin.native.superview === skin.vector.superview &&
                skin.native.layer.mask === skin.suppression
            } && entry.titles.allSatisfy { $0.view.window === window }
        }
        if !attached { refresh() }
        guard !entries.isEmpty else { return }
        // Include the native slot lookup time in the existing visual cue.
        // Never restart the tab spring on a second, later clock.
        let age=date.map { max(0,Date().timeIntervalSince($0)) } ?? 0
        guard age<Pose.duration else { return }
        retarget(.spring,age:age)
    }

    private func settle() {
        guard link != nil else { return }
        retarget(.settle)
    }

    private func retarget(_ next: Motion,age:Double = 0) {
        if next == .settle, motion == .settle { return }
        start = CACurrentMediaTime()-age
        startPose = pose
        motion = next
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = AppDisplayMotion.range(maximumFPS: window?.windowScene?.screen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopMotion() {
        link?.invalidate()
        link = nil
        motion = .spring
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let controller, controller.tabBar.window === window else { stopMotion(); return }
        if !canAnimate(controller) { settle() }
        if entries.contains(where: { entry in entry.icons.contains {
            $0.native.superview !== $0.vector.superview || $0.native.layer.mask !== $0.suppression
        }}) {
            refresh()
        }
        let elapsed = max(0, link.targetTimestamp - start)
        let duration: CFTimeInterval = motion == .spring ? Pose.duration : 0.15
        let done = elapsed >= duration
        if done {
            pose = .rest
        } else if motion == .spring {
            pose = Pose.at(elapsed, from: startPose, unit: motionUnit)
        } else {
            let t = min(1, CGFloat(elapsed / duration))
            pose = startPose.towardsRest(fraction: t * t * (3 - 2 * t))
        }
        refreshTint()
        if done { stopMotion() } // rest uses the same views and paths; no representation swap
    }

    private func refreshTint() {
        guard let controller else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        render(pose, in: controller)
        CATransaction.commit()
    }

    private func render(_ pose: Pose, in controller: UITabBarController) {
        let index = selectedIndex(in: controller)
        for (i, entry) in entries.enumerated() {
            let tint = index == i ? selectedTint : (controller.tabBar.unselectedItemTintColor ?? .label)
            for skin in entry.icons { renderIcon(skin, pose: pose, tint: tint) }
            let label = CGAffineTransform(a: pose.textScale, b: 0, c: 0, d: pose.textScale, tx: 0, ty: pose.textY)
            for title in entry.titles { title.view.transform = title.neutral.concatenating(label) }
        }
    }

    private func renderIcon(_ skin: Icon, pose: Pose, tint: UIColor) {
        let transform = CGAffineTransform(a: pose.iconScale, b: 0, c: 0, d: pose.iconScale, tx: 0, ty: pose.iconY)
        // Preserve UIKit slot sizing; detail motion stays in bar points.
        let magnification = max(0.01, hypot(skin.neutral.a, skin.neutral.b))
        skin.vector.update(pose.compensatingDetailMagnification(magnification), tint: tint)
        skin.vector.transform = skin.neutral.concatenating(transform)
    }

    fileprivate struct Pose {
        var iconScale: CGFloat = 1, iconY: CGFloat = 0, textScale: CGFloat = 1, textY: CGFloat = 0
        var roofY: CGFloat = 0, doorX: CGFloat = 0, doorY: CGFloat = 0, needleAngle: CGFloat = 0
        var topY: CGFloat = 0, middleY: CGFloat = 0, cardY: CGFloat = 0
        var gearOuterAngle: CGFloat = 0, gearOuterScale: CGFloat = 1
        var gearInnerAngle: CGFloat = 0, gearInnerStretch: CGFloat = 1
        var gearInnerX: CGFloat = 0, gearInnerY: CGFloat = 0
        var gearTeeth: [CGFloat] = Array(repeating: 0, count: 8)
        static var rest: Self { Self() }
        static let duration: CFTimeInterval = AppTabMotionTiming.duration

        func compensatingDetailMagnification(_ scale: CGFloat) -> Self {
            var result = self
            result.roofY /= scale
            result.doorX /= scale
            result.doorY /= scale
            result.topY /= scale
            result.middleY /= scale
            result.cardY /= scale
            result.gearInnerX /= scale
            result.gearInnerY /= scale
            return result
        }

        func towardsRest(fraction: CGFloat) -> Self {
            let f = 1 - fraction
            return Self(iconScale: 1 + (iconScale - 1) * f, iconY: iconY * f,
                        textScale: 1 + (textScale - 1) * f, textY: textY * f,
                        roofY: roofY * f, doorX: doorX * f, doorY: doorY * f,
                        needleAngle: needleAngle * f, topY: topY * f, middleY: middleY * f, cardY: cardY * f,
                        gearOuterAngle: gearOuterAngle*f, gearOuterScale: 1+(gearOuterScale-1)*f,
                        gearInnerAngle: gearInnerAngle*f, gearInnerStretch: 1+(gearInnerStretch-1)*f,
                        gearInnerX: gearInnerX*f, gearInnerY: gearInnerY*f, gearTeeth: gearTeeth.map { $0*f })
        }

        /// Cubic smoothstep and key times from the approved equal-motion GIF.
        /// Relative offsets are in preview units, mapped to the actual native
        /// tab spacing rather than to a fixed screen resolution.
        private static let cardYStops: [(Double,CGFloat)] = [(0.08 + 0.0,0),(0.21 + 0.0,1),(0.38 + 0.0,0.0),(0.53 + 0.0,0.35),(0.70 + 0.0,0)]
        private static let middleYStops: [(Double,CGFloat)] = [(0.08 + 0.028,0),(0.21 + 0.028,1),(0.38 + 0.028,-3.2),(0.53 + 0.028,0.35),(0.70 + 0.028,0)]
        private static let topYStops: [(Double,CGFloat)] = [(0.08 + 0.056,0),(0.21 + 0.056,1),(0.38 + 0.056,-5.2),(0.53 + 0.056,0.35),(0.70 + 0.056,0)]
        private static let iconScaleStops: [(Double, CGFloat)] = [(0.16, 0.90), (0.34, 1.05), (0.49, 0.99), (0.66, 1)]
        private static let iconYStops: [(Double, CGFloat)] = [(0.16, 1.4), (0.35, -2.9), (0.49, 0.6), (0.66, 0)]
        private static let textScaleStops: [(Double, CGFloat)] = [(0.07, 1), (0.22, 0.87), (0.415, 1.17), (0.55, 0.97), (0.70, 1)]
        private static let textYStops: [(Double, CGFloat)] = [(0.07, 0), (0.22, 6), (0.415, -4.6), (0.55, 2.1), (0.69, -0.65), (0.77, 0)]
        private static let roofYStops: [(Double, CGFloat)] = [(0.18, 0), (0.321, -3.5), (0.485, 0.25), (0.64, 0)]
        private static let doorXStops: [(Double, CGFloat)] = [(0.17, 0), (0.39, 1.15), (0.54, -0.30), (0.695, 0)]
        private static let doorYStops: [(Double, CGFloat)] = [(0.07, 0), (0.22, 1.95), (0.407, -3.5), (0.55, 1.05), (0.695, 0)]
        private static let needleAngleStops: [(Double, CGFloat)] = [(0.16, -9), (0.35, 30), (0.49, -6), (0.69, 0)]
        private static let gearOuterAngleStops: [(Double, CGFloat)] = [(0.10,-7),(0.33,25),(0.49,-5),(0.65,2.4),(0.77,0)]
        private static let gearOuterScaleStops: [(Double, CGFloat)] = [(0.16,0.93),(0.34,1.035),(0.49,0.99),(0.66,1)]
        private static let gearInnerAngleStops: [(Double, CGFloat)] = [(0.182,12),(0.362,-43),(0.542,10),(0.692,-3),(0.77,0)]
        private static let gearInnerStretchStops: [(Double, CGFloat)] = [(0.192,0.93),(0.362,1.15),(0.542,0.98),(0.712,1)]
        private static let gearInnerXStops: [(Double, CGFloat)] = [(0.222,1.8),(0.382,-2.2),(0.552,0.45),(0.752,0)]
        private static let gearInnerYStops: [(Double, CGFloat)] = [(0.212,1),(0.392,-1.5),(0.552,0.35),(0.752,0)]
        private static let gearToothStops: [[(Double, CGFloat)]] = (0..<8).map { i in
            let d=Double(i)*0.009
            return [(0.14+d,-1),(0.31+d,1.8),(0.51+d,-0.35),(min(0.77,0.72+d),0)]
        }
        static func at(_ t: CFTimeInterval, from previous: Self, unit: CGFloat) -> Self {
            func value(_ initial: CGFloat, _ stops: [(Double, CGFloat)], length: Bool = true) -> CGFloat {
                var a: (Double, CGFloat) = (0, initial)
                for (end, raw) in stops {
                    let b = (end, length ? raw * unit : raw)
                    if t <= b.0 {
                        let u = CGFloat(max(0, (t - a.0) / (b.0 - a.0)))
                        let s = u * u * (3 - 2 * u)
                        return a.1 + (b.1 - a.1) * s
                    }
                    a = b
                }
                return a.1
            }
            return Self(
                iconScale: value(previous.iconScale, Self.iconScaleStops, length: false),
                iconY: value(previous.iconY, Self.iconYStops),
                textScale: value(previous.textScale, Self.textScaleStops, length: false),
                textY: value(previous.textY, Self.textYStops),
                roofY: value(previous.roofY, Self.roofYStops),
                doorX: value(previous.doorX, Self.doorXStops),
                doorY: value(previous.doorY, Self.doorYStops),
                needleAngle: value(previous.needleAngle, Self.needleAngleStops, length: false),
                topY: value(previous.topY, Self.topYStops),
                middleY: value(previous.middleY, Self.middleYStops),
                cardY: value(previous.cardY, Self.cardYStops),
                gearOuterAngle: value(previous.gearOuterAngle, Self.gearOuterAngleStops,length:false),
                gearOuterScale: value(previous.gearOuterScale, Self.gearOuterScaleStops,length:false),
                gearInnerAngle: value(previous.gearInnerAngle, Self.gearInnerAngleStops,length:false),
                gearInnerStretch: value(previous.gearInnerStretch, Self.gearInnerStretchStops,length:false),
                gearInnerX: value(previous.gearInnerX, Self.gearInnerXStops),
                gearInnerY: value(previous.gearInnerY, Self.gearInnerYStops),
                gearTeeth: Self.gearToothStops.enumerated().map { value(previous.gearTeeth[$0.offset], $0.element, length:false) }
            )
        }
    }
}

/// A passive witness, not a second navigation/pan recognizer. It never
/// reaches .began, .changed or .recognized, never cancels view touches and
/// explicitly cannot prevent or be prevented by the system's recognizers.
@available(iOS 26.0, *)
@MainActor
private final class NativeTabDragWitness: UIGestureRecognizer {
    var began: (() -> Void)?
    var moved: ((CGPoint) -> Void)?
    var ended: ((CGPoint, Bool) -> Void)?
    private weak var tracked: UITouch?
    private var anchor = CGPoint.zero

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, touches.count == 1, let touch = touches.first else {
            ended?(.zero, true)
            state = .failed
            return
        }
        tracked = touch
        anchor = touch.location(in: view)
        began?()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        moved?(delta(tracked))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        ended?(delta(tracked), false)
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        ended?(delta(tracked), true)
        state = .failed
    }

    override func reset() {
        super.reset()
        tracked = nil
        anchor = .zero
    }

    private func delta(_ touch: UITouch) -> CGPoint {
        let point = touch.location(in: view)
        return CGPoint(x: point.x - anchor.x, y: point.y - anchor.y)
    }
}

/// The landscape button hosts the same paths and timing as its portrait
/// counterpart. Only this leaf moves; the SwiftUI glass and hit area do not.
@available(iOS 26.0, *)
struct LandscapeTabMotionArtwork: UIViewRepresentable {
    let index: Int
    let pulse: Date?
    let tint: UIColor
    let reduceMotion: Bool

    func makeUIView(context: Context) -> LandscapeTabMotionHost { .init(index: index) }

    func updateUIView(_ view: LandscapeTabMotionHost, context: Context) {
        view.update(pulse: pulse, tint: tint, reduceMotion: reduceMotion)
    }

    static func dismantleUIView(_ view: LandscapeTabMotionHost, coordinator: ()) { view.stop() }
}

@available(iOS 26.0, *)
@MainActor
final class LandscapeTabMotionHost: UIView {
    private let glyph: TabMotionGlyph
    private var link: CADisplayLink?
    private var lastPulse: Date?
    private var requestedPulse: Date?
    private var requestedReduceMotion = false
    private var start: CFTimeInterval = 0
    private var pose = NativeTabPressMotion.Pose.rest
    private var startPose = NativeTabPressMotion.Pose.rest
    private var tint = UIColor.label
    private var hasPaintedTint = false

    init(index: Int) {
        glyph = TabMotionGlyph(kind: index, frame: .zero)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        glyph.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyph)
        NSLayoutConstraint.activate([
            glyph.widthAnchor.constraint(equalTo: widthAnchor),
            glyph.heightAnchor.constraint(equalTo: heightAnchor),
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() }
        else { startIfNeeded() }
    }

    func update(pulse: Date?, tint: UIColor, reduceMotion: Bool) {
        let tintChanged = !hasPaintedTint || self.tint != tint
        self.tint = tint
        requestedPulse = pulse
        requestedReduceMotion = reduceMotion
        if reduceMotion { lastPulse = pulse; stop(); return }
        if tintChanged { hasPaintedTint = true; paint() }
        startIfNeeded()
    }

    private func startIfNeeded() {
        guard !requestedReduceMotion, let window,
              let pulse = requestedPulse, pulse != lastPulse else { return }
        lastPulse = pulse
        let age = max(0, Date().timeIntervalSince(pulse))
        guard age < 0.32 else { return }
        // The same strip cue drives leading, trailing and transport glyphs.
        // A layout/remount delay must not extend the leading glyph deadline.
        start = CACurrentMediaTime() - age
        startPose = pose
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = AppDisplayMotion.range(maximumFPS: window.windowScene?.screen.maximumFramesPerSecond)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = max(0, link.targetTimestamp - start)
        guard window != nil, !UIAccessibility.isReduceMotionEnabled,
              elapsed < NativeTabPressMotion.Pose.duration else { stop(); return }
        pose = .at(elapsed, from: startPose, unit: 0.44)
        paint()
    }

    func stop() {
        link?.invalidate()
        link = nil
        pose = .rest
        paint()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyph.update(pose, tint: tint)
        glyph.transform = CGAffineTransform(a: pose.iconScale, b: 0, c: 0, d: pose.iconScale, tx: 0, ty: pose.iconY)
        CATransaction.commit()
    }
}

/// Approved redrawn silhouettes. Every moving component is a live path, not
/// pixels taken from an icon or from the preview. Holes are actual cutouts.
@available(iOS 26.0, *)
@MainActor
private final class TabMotionGlyph: UIView {
    private let kind: Int
    private let paths = [CAShapeLayer(), CAShapeLayer(), CAShapeLayer()]
    private var priorTint: UIColor?
    private var lastPose = NativeTabPressMotion.Pose.rest
    private var paintedPose: NativeTabPressMotion.Pose?
    private var geometryBounds: CGRect?
    private lazy var fixedHouse = houseShell()
    private lazy var fixedDocument = protocolShell()
    private struct GearVertex {
        let tooth:Int; let radius:CGFloat; let x:CGFloat; let y:CGFloat
    }
    private static let gearVertices:[GearVertex] = {
        let shoulders:[(CGFloat,CGFloat)]=[(-22.5,31),(-14,31),(-11,33),(-9,40),(-6,42),(6,42),(9,40),(11,33),(14,31)]
        return (0..<8).flatMap { i in
            shoulders.map { angle,radius in
                let a=(CGFloat(i)*45+angle-90)*CGFloat.pi/180
                return GearVertex(tooth:i,radius:radius,x:cos(a),y:sin(a))
            }
        }
    }()
    private lazy var door = round(22.1,28.3,10.9,11.8,0.35)
    private lazy var fixedCompass = compassDisc()
    private lazy var fixedNeedle = compassNeedle()
    private lazy var compassHole = CGPath(ellipseIn:CGRect(x:-1.55,y:-1.55,width:3.1,height:3.1),transform:nil)

    init(kind: Int, frame: CGRect) {
        self.kind = kind
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for path in paths {
            path.frame = bounds
            path.fillRule = .evenOdd
            layer.addSublayer(path)
        }
        updateGeometry()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
            (view: TabMotionGlyph, _: UITraitCollection) in view.refreshResolvedTint()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshResolvedTint()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // SwiftUI/native glass may request layout while the glyph moves.
        // Rebuild the paths only when their actual placement changes.
        guard geometryBounds != bounds else { return }
        geometryBounds = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for path in paths {
            path.bounds = bounds
            path.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        updateGeometry()
        paintedPose=nil
        draw(lastPose)
        CATransaction.commit()
    }

    private func updateGeometry() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        switch kind {
        case 0: attach(roof, to: paths[1], center: (27.5, 23))
        case 1: attach(protocolFold(), to: paths[1], center: (0,0))
        case 2: attach(gearInner(), to: paths[1], center: (0,0))
        default: break
        }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ pose: NativeTabPressMotion.Pose, tint: UIColor) {
        if priorTint != tint {
            priorTint = tint
            refreshResolvedTint()
        }
        lastPose = pose
        draw(pose)
    }

    private func refreshResolvedTint() {
        guard let priorTint else { return }
        let color = priorTint.resolvedColor(with: traitCollection).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for path in paths { path.fillColor = color }
        CATransaction.commit()
    }

    private func draw(_ pose: NativeTabPressMotion.Pose) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let prior=paintedPose
        switch kind {
        case 0:
            if prior?.doorX != pose.doorX || prior?.doorY != pose.doorY {
                attach(houseBody(doorX: pose.doorX, doorY: pose.doorY), to: paths[0], center:(27.5,23))
            }
            if prior?.roofY != pose.roofY { paths[1].setAffineTransform(.init(translationX:0,y:pose.roofY)) }
        case 1:
            if prior?.topY != pose.topY || prior?.middleY != pose.middleY || prior?.cardY != pose.cardY {
                attach(protocolDocument(pose), to: paths[0], center: (0,0))
            }
            if prior?.roofY != pose.roofY { paths[1].setAffineTransform(.init(translationX: -pose.roofY*0.20, y: pose.roofY)) }
        default:
            if prior?.gearTeeth != pose.gearTeeth { attach(gearOuter(teeth: pose.gearTeeth), to: paths[0], center: (0,0)) }
            if prior?.gearOuterAngle != pose.gearOuterAngle || prior?.gearOuterScale != pose.gearOuterScale {
                paths[0].setAffineTransform(CGAffineTransform(rotationAngle:pose.gearOuterAngle * .pi/180)
                    .scaledBy(x:pose.gearOuterScale,y:pose.gearOuterScale))
            }
            if prior?.gearInnerAngle != pose.gearInnerAngle || prior?.gearInnerStretch != pose.gearInnerStretch ||
                prior?.gearInnerX != pose.gearInnerX || prior?.gearInnerY != pose.gearInnerY {
                let stretch=max(0.8,pose.gearInnerStretch)
                paths[1].setAffineTransform(CGAffineTransform(translationX:pose.gearInnerX,y:pose.gearInnerY)
                    .rotated(by:pose.gearInnerAngle * .pi/180).scaledBy(x:stretch,y:1/stretch))
            }
        }
        paintedPose=pose
    }

    private var ratio: CGFloat {
        switch kind {
        // The native glass container uses smaller SF-glyph slots than its
        // externally projected frame. Match the approved visible footprint
        // inside those slots; the bundled Library template needs no correction.
        case 0: return 1.27 * min(bounds.width * 0.84 / 47.45, bounds.height * 0.88 / 40)
        case 1: return 1.27 * min(bounds.width, bounds.height) * 0.82 / 40
        default: return 1.27 * min(bounds.width, bounds.height) * 0.86 / 84
        }
    }

    private func attach(_ path: CGPath, to layer: CAShapeLayer, center: (CGFloat, CGFloat)) {
        let scale = ratio
        var placement = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: scale, y: scale).translatedBy(x: -center.0, y: -center.1)
        layer.path = path.copy(using: &placement)
    }

    private func round(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private var roof: CGPath {
        let path = CGMutablePath()
        path.move(to: .init(x: 5.5, y: 22.8))
        path.addLine(to: .init(x: 25.95, y: 5.45))
        path.addQuadCurve(to: .init(x: 29, y: 5.45), control: .init(x: 27.5, y: 4.1))
        path.addLine(to: .init(x: 49.3, y: 22.8))
        let filled = CGMutablePath()
        filled.addPath(path.copy(strokingWithWidth: 3.65, lineCap: .round, lineJoin: .round, miterLimit: 4))
        // Union prevents an even-odd seam where the chimney meets the roof.
        return filled.union(round(38.5, 7.1, 5.5, 9.5, 1.1))
    }

    private func houseShell() -> CGPath {
        let p = CGMutablePath()
        p.move(to: .init(x: 11, y: 23.1)); p.addLine(to: .init(x: 27.5, y: 10))
        p.addLine(to: .init(x: 44.2, y: 23.1)); p.addLine(to: .init(x: 44.2, y: 39.6))
        p.addQuadCurve(to: .init(x: 40.5, y: 43.5), control: .init(x: 44.2, y: 43.5))
        p.addLine(to: .init(x: 14.7, y: 43.5))
        p.addQuadCurve(to: .init(x: 11, y: 39.6), control: .init(x: 11, y: 43.5))
        p.closeSubpath()
        return p
    }
    private func houseBody(doorX:CGFloat,doorY:CGFloat)->CGPath {
        let p=CGMutablePath()
        p.addPath(fixedHouse)
        p.addPath(door,transform:.init(translationX:doorX/ratio,y:doorY/ratio))
        return p
    }
    /// Protocol icon: independent folded corner and three moving line cutouts.
    private func protocolShell()->CGPath {
        let p=CGMutablePath()
        p.move(to:.init(x:-11,y:-20));p.addQuadCurve(to:.init(x:-15,y:-16),control:.init(x:-15,y:-20))
        p.addLine(to:.init(x:-15,y:15));p.addQuadCurve(to:.init(x:-11,y:20),control:.init(x:-15,y:20))
        p.addLine(to:.init(x:11,y:20));p.addQuadCurve(to:.init(x:15,y:16),control:.init(x:15,y:20))
        p.addLine(to:.init(x:15,y:-7));p.addLine(to:.init(x:4,y:-7))
        p.addQuadCurve(to:.init(x:1,y:-10),control:.init(x:1,y:-7));p.addLine(to:.init(x:1,y:-20));p.closeSubpath()
        return p
    }
    private func protocolDocument(_ pose: NativeTabPressMotion.Pose)->CGPath {
        let p=CGMutablePath()
        p.addPath(fixedDocument)
        let dy=1/max(0.0001,ratio)
        p.addPath(round(-9,-4+pose.topY*dy,18,3.0,1.5))
        p.addPath(round(-9,3+pose.middleY*dy,18,3.0,1.5))
        p.addPath(round(-9,10+pose.cardY*dy,12,3.0,1.5))
        return p
    }
    private func protocolFold()->CGPath {
        let p=CGMutablePath()
        p.move(to:.init(x:4,y:-19.8));p.addLine(to:.init(x:14.8,y:-10));p.addLine(to:.init(x:6,y:-10))
        p.addQuadCurve(to:.init(x:4,y:-12),control:.init(x:4,y:-10));p.closeSubpath()
        return p
    }
    private func gearOuter(teeth:[CGFloat])->CGPath {
        let p=CGMutablePath()
        // Same exact vertices, but no 72 trigonometric pairs per display
        // callback or per duplicated native glass slot.
        let points=Self.gearVertices.map { vertex in
            let r=vertex.radius+(vertex.radius>=39 ? teeth[vertex.tooth]:0)
            return CGPoint(x:r*vertex.x,y:r*vertex.y)
        }
        for i in points.indices {
            let a=points[i],b=points[(i+1)%points.count]
            let v=CGPoint(x:a.x*0.8+b.x*0.2,y:a.y*0.8+b.y*0.2)
            let q=CGPoint(x:a.x*0.2+b.x*0.8,y:a.y*0.2+b.y*0.8)
            if i==0 { p.move(to:v) } else { p.addLine(to:v) }; p.addLine(to:q)
        }
        p.closeSubpath();p.addEllipse(in:CGRect(x:-18.9,y:-18.9,width:37.8,height:37.8))
        return p
    }
    private func gearInner()->CGPath {
        let p=CGMutablePath()
        p.addEllipse(in:CGRect(x:-14.5,y:-14.5,width:29,height:29))
        p.addEllipse(in:CGRect(x:-7.7,y:-7.7,width:15.4,height:15.4))
        return p
    }
    private func compassDisc()->CGPath {
        CGPath(ellipseIn:CGRect(x:-19.5,y:-19.5,width:39,height:39),transform:nil)
    }
    private func compassNeedle()->CGPath {
        let needle=CGMutablePath()
        needle.addLines(between: [CGPoint(x: 9, y: -10), CGPoint(x: 4, y: 4),
                                  CGPoint(x: -9, y: 10), CGPoint(x: -4, y: -4)])
        needle.closeSubpath()
        return needle
    }
    private func compass(angle:CGFloat)->CGPath {
        let p=CGMutablePath()
        p.addPath(fixedCompass)
        p.addPath(fixedNeedle,transform:.init(rotationAngle:angle * .pi / 180))
        p.addPath(compassHole)
        return p
    }

    private var card: CGPath {
        let p = CGMutablePath()
        p.addPath(round(7, 16.7, 34.8, 35.3, 7.15))
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: y) }
        p.move(to: pt(18.45, 26.15)); p.addLine(to: pt(31.1, 23.15))
        p.addQuadCurve(to: pt(32.5, 24.25), control: pt(32.5, 22.8)); p.addLine(to: pt(32.5, 38.75))
        p.addCurve(to: pt(27.75, 42.95), control1: pt(32.5, 41.1), control2: pt(30.2, 42.95))
        p.addCurve(to: pt(24.5, 40.42), control1: pt(25.55, 42.95), control2: pt(24.5, 41.82))
        p.addCurve(to: pt(29.55, 36.75), control1: pt(24.5, 38.25), control2: pt(26.9, 36.6))
        p.addLine(to: pt(29.55, 28.65)); p.addLine(to: pt(21.45, 30.55)); p.addLine(to: pt(21.45, 41.55))
        p.addCurve(to: pt(16.65, 45.75), control1: pt(21.45, 44.02), control2: pt(19.12, 45.75))
        p.addCurve(to: pt(13.35, 43.21), control1: pt(14.5, 45.75), control2: pt(13.35, 44.65))
        p.addCurve(to: pt(18.45, 39.48), control1: pt(13.35, 40.98), control2: pt(15.79, 39.36))
        p.closeSubpath()
        return p
    }
}
#endif


