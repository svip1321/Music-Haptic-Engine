import AVKit
import Combine
import MediaPlayer
import SwiftUI

/// The device label follows the audio session's actual output, including AirPods
/// and AirPlay. The picker covers the full label's tap area.
struct CurrentPlaybackDeviceButton: View {
    var showsName = true
    var tint: Color = .white.opacity(0.85)
    var usesPlaybackPageDeviceIcons = false
    @State private var deviceName = ""
    @State private var deviceSymbol = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    #if targetEnvironment(simulator)
    @State private var showsSimulatorRouteNotice = false
    #endif

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: deviceSymbol)
                .frame(width: 24)
                .font(.system(size: 19, weight: .medium))
                // Balance visible gaps beside the wider transport glyphs.
                .offset(x: showsName ? 0 : 4)
            if showsName {
                Text(deviceName)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, showsName ? 8 : 0)
        .frame(minWidth: 44, maxWidth: showsName ? nil : 44, minHeight: 44)
        .accessibilityHidden(true)
        .overlay {
            #if targetEnvironment(simulator)
            // The simulator exposes MPMediaControls, but its remote route UI
            // can fail to launch and never invoke the dismissal handler.
            Button {
                showsSimulatorRouteNotice = true
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("隔空播放，当前设备：\(deviceName)")
            .accessibilityIdentifier("iPadAirPlayButton")
            .alert("播放设备", isPresented: $showsSimulatorRouteNotice) {
                Button("好", role: .cancel) {}
            } message: {
                Text("当前为 iOS 模拟器，声音通过 Mac 输出。请在 Mac 的声音设置中切换输出设备；AirPlay 和蓝牙设备选择需在 iPhone 或 iPad 真机上使用。")
            }
            #else
            AnchoredAirPlayPicker(accessibilityName: "隔空播放，当前设备：\(deviceName)")
            #endif
        }
        .onAppear(perform: updateDeviceName)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            updateDeviceName()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            updateDeviceName()
        }
    }

    private func updateDeviceName() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        var seen = Set<String>()
        let names = outputs.map { output in
            output.portType == .builtInSpeaker || output.portType == .builtInReceiver
                ? UIDevice.current.model : output.portName
        }.filter { !$0.isEmpty && seen.insert($0).inserted }
        deviceName = names.isEmpty ? UIDevice.current.model : names.joined(separator: "、")
        let fallback = outputs.first.map(Self.symbol(for:))
            ?? (UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone")
        if let output = outputs.first, usesPlaybackPageDeviceIcons {
            deviceSymbol = PlaybackPageDeviceIcon.candidates(port: output.portType, name: output.portName)
                .first { UIImage(systemName: $0) != nil } ?? fallback
        } else {
            deviceSymbol = fallback
        }
    }

    private static func symbol(for output: AVAudioSessionPortDescription) -> String {
        let name = output.portName.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        switch output.portType {
        case .builtInSpeaker, .builtInReceiver:
            return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            if name.contains("airpodsmax") { return "airpodsmax" }
            if name.contains("airpodspro") { return "airpodspro" }
            if name.contains("airpods") { return "airpods" }
            return "headphones"
        case .headphones:
            return "headphones"
        case .airPlay:
            if name.contains("homepodmini") { return "homepodmini" }
            if name.contains("homepod") { return "homepod" }
            if name.contains("appletv") { return "appletv" }
            if name.contains("macbook") { return "laptopcomputer" }
            if name.contains("mac") { return "desktopcomputer" }
            return "hifispeaker"
        case .HDMI, .displayPort:
            return "display"
        default:
            return "hifispeaker"
        }
    }
}

/// Display only: AVAudioSession gives name and port type, not a specific
/// product model for every AirPlay accessory. Use Apple SF Symbols for the
/// identified product, or a category icon without assuming a manufacturer.
enum PlaybackPageDeviceIcon {
    static func candidates(port: AVAudioSession.Port, name: String) -> [String] {
        let label = name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                locale: Locale(identifier: "en_US_POSIX"))
        let compact = label.filter { $0.isLetter || $0.isNumber }
        switch port {
        case .headphones:
            return compact.contains("earpods") ? ["earpods", "headphones"] : ["headphones"]
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            if compact.contains("airpodsmax") { return ["airpodsmax", "headphones"] }
            if compact.contains("airpodspro") { return ["airpodspro", "airpods", "headphones"] }
            if compact.contains("airpods4") || compact.contains("airpods第4") {
                return ["airpods.gen4", "airpods", "headphones"]
            }
            if compact.contains("airpods3") || compact.contains("airpods第3") {
                return ["airpods.gen3", "airpods", "headphones"]
            }
            if compact.contains("airpods") { return ["airpods", "headphones"] }
            if compact.contains("speaker") || compact.contains("音箱") || compact.contains("音響") {
                return ["hifispeaker", "speaker.wave.2"]
            }
            return ["headphones"]
        case .airPlay:
            if compact.contains("appletv") || compact.contains("苹果电视") || compact.contains("蘋果電視") {
                return ["appletv", "tv", "airplay.audio"]
            }
            if compact.contains("homepodmini") { return ["homepodmini", "homepod", "hifispeaker"] }
            if compact.contains("homepod") { return ["homepod", "hifispeaker"] }
            if compact.contains("macbook") { return ["laptopcomputer", "airplay.audio"] }
            if compact.contains("imac") || compact.contains("macmini") || compact.contains("macstudio") || compact == "mac" {
                return ["desktopcomputer", "airplay.audio"]
            }
            if compact.contains("电视") || compact.contains("電視") || label.split(whereSeparator: { !$0.isLetter }).contains("tv") {
                return ["tv", "airplay.audio"]
            }
            if compact.contains("speaker") || compact.contains("音箱") || compact.contains("音響") {
                return ["hifispeaker", "airplay.audio"]
            }
            return ["airplay.audio", "hifispeaker"]
        case .HDMI, .displayPort:
            return ["display", "tv"]
        default:
            return []
        }
    }
}

/// The iPad Music-style presentation uses a private MediaPlayer entry point.
/// Keep it isolated and capability-checked; the public picker remains available
/// when that entry point is absent. This path is not App Store safe.
private struct AnchoredAirPlayPicker: UIViewRepresentable {
    let accessibilityName: String

    final class PickerView: UIView {
        let button = UIButton(type: .custom)
        let anchor = UIView()
        let fallback = AVRoutePickerView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            overrideUserInterfaceStyle = .dark
            anchor.isUserInteractionEnabled = false
            fallback.tintColor = .clear
            fallback.activeTintColor = .clear
            fallback.prioritizesVideoDevices = false
            fallback.isUserInteractionEnabled = false
            fallback.accessibilityElementsHidden = true
            addSubview(fallback)
            addSubview(anchor)
            addSubview(button)
            button.accessibilityIdentifier = "iPadAirPlayButton"
            button.accessibilityValue = "已收起"
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            fallback.frame = bounds
            button.frame = bounds
            // Point at the icon rather than the centre of the device-name label.
            anchor.frame = CGRect(x: 0, y: 0, width: min(44, bounds.width), height: bounds.height)
        }
    }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        private var controls: NSObject?
        weak var picker: PickerView?

        @objc func showPicker(_ sender: UIButton) {
            guard controls == nil, let picker, picker.window != nil else { return }
            guard let controlsType = NSClassFromString("MPMediaControls") as? NSObject.Type else {
                showFallback(in: picker)
                return
            }
            let controls = controlsType.init()
            let selectors = ["setSourceView:", "setPreferredWidth:", "setDismissHandler:", "present", "dismiss"]
            guard selectors.allSatisfy({ controls.responds(to: NSSelectorFromString($0)) }) else {
                showFallback(in: picker)
                return
            }
            picker.layoutIfNeeded()
            controls.setValue(picker.anchor, forKey: "sourceView")
            controls.setValue(294.0, forKey: "preferredWidth")
            let dismiss: @convention(block) () -> Void = { [weak self] in
                DispatchQueue.main.async {
                    self?.controls = nil
                    self?.picker?.button.accessibilityValue = "已收起"
                }
            }
            controls.setValue(dismiss, forKey: "dismissHandler")
            self.controls = controls
            controls.perform(NSSelectorFromString("present"))
            picker.button.accessibilityValue = "已展开"
        }

        private func showFallback(in picker: PickerView) {
            picker.fallback.subviews.compactMap { $0 as? UIButton }.first?
                .sendActions(for: .touchUpInside)
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            picker?.button.accessibilityValue = "已展开"
        }

        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
            picker?.button.accessibilityValue = "已收起"
        }

        func dismiss() {
            controls?.perform(NSSelectorFromString("dismiss"))
            controls = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> PickerView {
        let view = PickerView()
        context.coordinator.picker = view
        view.fallback.delegate = context.coordinator
        view.button.addTarget(context.coordinator, action: #selector(Coordinator.showPicker(_:)), for: .touchUpInside)
        return view
    }
    func updateUIView(_ view: PickerView, context: Context) {
        view.button.accessibilityLabel = accessibilityName
    }
    static func dismantleUIView(_ view: PickerView, coordinator: Coordinator) {
        coordinator.dismiss()
    }
}


