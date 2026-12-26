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
    @StateObject private var route: PlaybackDevicePresentationStore
    private var deviceName:String { route.presentation.name }
    private var deviceSymbol:String { route.presentation.symbol }

    init(showsName:Bool=true,tint:Color = .white.opacity(0.85),
         usesPlaybackPageDeviceIcons:Bool=false) {
        self.showsName=showsName
        self.tint=tint
        self.usesPlaybackPageDeviceIcons=usesPlaybackPageDeviceIcons
        _route=StateObject(wrappedValue:PlaybackDevicePresentationStore(pageIcons:usesPlaybackPageDeviceIcons))
    }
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
        .onAppear { route.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            route.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            route.refresh()
        }
    }

}

/// The name and icon are an indivisible presentation; the first visible
/// frame already uses the current route. Do not publish a dummy phone icon
/// and then patch the name/symbol in two separate SwiftUI transactions.
struct PlaybackDevicePresentation:Equatable {
    let name:String
    let symbol:String

    static func make(outputs:[(port:AVAudioSession.Port,name:String)],deviceName:String,
                     isPad:Bool,pageIcons:Bool,symbolExists:(String)->Bool)->Self {
        var seen=Set<String>()
        let names=outputs.map { output in
            output.port == .builtInSpeaker || output.port == .builtInReceiver ? deviceName : output.name
        }.filter{ !$0.isEmpty && seen.insert($0).inserted }
        let deviceSymbol=isPad ? "ipad":"iphone"
        let symbol=outputs.first.map { output in
            let fallback=fallbackSymbol(port:output.port,name:output.name,deviceSymbol:deviceSymbol)
            if pageIcons {
                return PlaybackPageDeviceIcon.candidates(port:output.port,name:output.name).first(where:symbolExists) ?? fallback
            }
            return fallback
        } ?? deviceSymbol
        return Self(name:names.isEmpty ? deviceName:names.joined(separator:"、"),symbol:symbol)
    }
    private static func fallbackSymbol(port:AVAudioSession.Port,name:String,deviceSymbol:String)->String {
        let compact=name.lowercased().filter{ !$0.isWhitespace && $0 != "-" }
        switch port {
        case .builtInSpeaker,.builtInReceiver: return deviceSymbol
        case .bluetoothA2DP,.bluetoothHFP,.bluetoothLE:
            if compact.contains("airpodsmax") {return "airpodsmax"}
            if compact.contains("airpodspro") {return "airpodspro"}
            if compact.contains("airpods") {return "airpods"}
            return "headphones"
        case .headphones:return "headphones"
        case .airPlay:
            if compact.contains("homepodmini") {return "homepodmini"}
            if compact.contains("homepod") {return "homepod"}
            if compact.contains("appletv") {return "appletv"}
            if compact.contains("macbook") {return "laptopcomputer"}
            if compact.contains("mac") {return "desktopcomputer"}
            return "hifispeaker"
        case .HDMI,.displayPort:return "display"
        default:return "hifispeaker"
        }
    }
    @MainActor static func capture(pageIcons:Bool)->Self {
        let outputs=AVAudioSession.sharedInstance().currentRoute.outputs.map{(port:$0.portType,name:$0.portName)}
        return make(outputs:outputs,deviceName:UIDevice.current.model,
                    isPad:UIDevice.current.userInterfaceIdiom == .pad,pageIcons:pageIcons,
                    symbolExists:{UIImage(systemName:$0) != nil})
    }
}

@MainActor
private final class PlaybackDevicePresentationStore:ObservableObject {
    private let pageIcons:Bool
    @Published private(set) var presentation:PlaybackDevicePresentation
    init(pageIcons:Bool) {
        self.pageIcons=pageIcons
        presentation=PlaybackDevicePresentation.capture(pageIcons:pageIcons)
    }
    func refresh() {
        let next=PlaybackDevicePresentation.capture(pageIcons:pageIcons)
        guard next != presentation else{return}
        var transaction=Transaction(animation:nil)
        transaction.disablesAnimations=true
        withTransaction(transaction) {presentation=next}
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


