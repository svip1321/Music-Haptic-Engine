import SwiftUI

/// Public SwiftUI progress styling, matching the segmented storage indicator
/// in system settings. There is no private Settings-framework dependency.
struct StorageCapacityBar: View {
    let capacity: DeviceStorageCapacity?
    let appBytes: Int64
    let isMeasuring: Bool
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleFractions = [0.0, 0.0, 1.0]

    private var target: [Double] { capacity?.fractions(appBytes: appBytes) ?? [0, 0, 1] }

    private var spokenCapacity: Text {
        if let capacity {
            return Text("已用 \(format(capacity.used))，共 \(format(capacity.total))")
        }
        return isMeasuring ? Text("正在计算存储空间…") : Text("暂时无法读取设备容量")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ProgressView(value: capacity.map { Double($0.used) }, total: Double(max(1, capacity?.total ?? 1)))
                .progressViewStyle(SegmentedStorageProgressStyle(fractions: visibleFractions, height: height))
                .accessibilityLabel("设备存储占用")
                .accessibilityValue(spokenCapacity)
                .accessibilityIdentifier("storage-capacity-bar")
                .task(id: target) {
                    let measured = target
                    guard visibleFractions != measured else { return }
                    // Show one frame of the pale track even on a cache hit.
                    if visibleFractions == [0, 0, 1], !reduceMotion {
                        try? await Task.sleep(for: .milliseconds(34))
                    }
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : .timingCurve(0.24, 0.66, 0.30, 1, duration: 0.56)) {
                        visibleFractions = measured
                    }
                }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.component) { legend }
                VStack(alignment: .leading, spacing: Theme.Spacing.small) { legend }
            }
            .font(Theme.Typography.caption)
        }
    }

    @ViewBuilder
    private var legend: some View {
        item("Music", color: .red)
        item("其他已用", color: StorageCapacityPalette.otherUsed)
        item("可用", color: .primary.opacity(0.12))
    }

    private func item(_ title: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: Theme.Spacing.tight) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).foregroundStyle(.secondary)
        }
    }

    private func format(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

private enum StorageCapacityPalette {
    static let otherUsed = Color(red: 0.72, green: 0.64, blue: 0.88) // Lavender
}

private struct SegmentedStorageProgressStyle: ProgressViewStyle {
    let fractions: [Double]
    let height: CGFloat
    private let colors: [Color] = [.red, StorageCapacityPalette.otherUsed, .primary.opacity(0.04)]

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ForEach(fractions.indices, id: \.self) { index in
                    colors[index]
                        .frame(width: geometry.size.width * fractions[index])
                        .overlay(alignment: .trailing) {
                            if index < fractions.count - 1 {
                                Rectangle().fill(.background).frame(width: min(1, geometry.size.width * fractions[index] / 2))
                            }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
        }
        .frame(height: height)
    }
}


#if os(iOS)
/// Each band's edges animate in a fixed-size coordinate space. The settings
/// Form is not repeatedly resized while the storage bar draws itself.
private struct StorageBandShape:Shape {
    var start:Double
    var end:Double
    var animatableData:AnimatablePair<Double,Double> {
        get{.init(start,end)}
        set{start=newValue.first;end=newValue.second}
    }
    func path(in rect:CGRect)->Path {
        let lo=min(1,max(0,start)),hi=min(1,max(lo,end))
        return Path(CGRect(x:rect.minX+rect.width*lo,y:rect.minY,width:rect.width*(hi-lo),height:rect.height))
    }
}

/// One admission per committed settings-root entry, even when TabView
/// keeps its settings stack mounted. Data refreshes never create a new pulse.
struct StorageEntryFlowGate {
    static let duration: TimeInterval = 0.56
    private(set) var latest: Date?
    mutating func admit(_ entry: Date?, now: Date, active: Bool,
                        reduceMotion: Bool, hasPaintedBands: Bool) -> Bool {
        guard let entry, latest.map({ entry > $0 }) ?? true else { return false }
        latest = entry
        let age = now.timeIntervalSince(entry)
        return active && !reduceMotion && hasPaintedBands && age >= 0 && age < Self.duration
    }
}

/// A breakdown of the app's own footprint, not a fraction of the device or the
/// song-cache quota. All boundaries advance on the same curve.
struct AppStorageCompositionBar: View {
    let snapshot: StorageUsageSnapshot?
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fractions = Array(repeating: 0.0, count: 6)
    @Environment(\.appRootTitleEntryDate) private var entryDate
    @Environment(\.scenePhase) private var scene
    @State private var entryGate = StorageEntryFlowGate()
    @State private var flowTrigger = 0
    static let bandLabels: [LocalizedStringKey] = ["本地歌曲", "音频处理缓存", "图片缓存", "其他缓存", "模型文件", "应用数据"]
    static let bandIcons = ["music.note", "waveform", "photo.on.rectangle", "clock.arrow.circlepath", "cpu", "internaldrive"]
    private var labels: [LocalizedStringKey] { Self.bandLabels }
    static let bandPalette: [Color] = [
        Color(red: 75.0/255, green: 64.0/255, blue: 101.0/255),
        Color(red: 156.0/255, green: 137.0/255, blue: 192.0/255),
        Color(red: 222.0/255, green: 211.0/255, blue: 236.0/255),
        Color(red: 115.0/255, green: 95.0/255, blue: 144.0/255),
        Color(red: 190.0/255, green: 171.0/255, blue: 217.0/255),
        Color(red: 168.0/255, green: 165.0/255, blue: 183.0/255)
    ]

    private var palette: [Color] { Self.bandPalette }

    private var target: [Double] {
        guard let snapshot, snapshot.appBytes > 0 else { return Array(repeating: 0, count: labels.count) }
        return snapshot.appStorageBands.map { Double($0) / Double(snapshot.appBytes) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) {
            ZStack(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.08))
                flowingBands
            }
            .clipShape(RoundedRectangle(cornerRadius:4,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:4,style:.continuous)
                .strokeBorder(.primary.opacity(0.08),lineWidth:0.5))
            .frame(height: height)
            .appPageElementMotion(.card)
            .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Spacing.component) { ForEach(labels.indices, id: \.self) { legend($0) } }
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    HStack(spacing: Theme.Spacing.component) { ForEach(0..<3, id: \.self) { legend($0) } }
                    HStack(spacing: Theme.Spacing.component) { ForEach(3..<labels.count, id: \.self) { legend($0) } }
                }
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    ForEach(labels.indices, id: \.self) { legend($0) }
                }
            }
            .font(Theme.Typography.caption)
        }
        .accessibilityIdentifier("storage-app-composition")
        .onAppear { admitEntry(entryDate) }
        .onChange(of: entryDate) { date in admitEntry(date) }
        .task(id: target) {
            let next = target
            guard fractions != next else { return }
            // Start with the accepted data; only the segment shapes animate.
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .timingCurve(0.23, 0.70, 0.28, 1, duration: 0.56)) {
                fractions = next
            }
        }
    }

    private func admitEntry(_ date: Date?) {
        // If measurement hasn't painted any bands yet, its existing initial
        // data-fill animation already supplies the one entry transition.
        if entryGate.admit(date, now: Date(), active: scene == .active,
                           reduceMotion: reduceMotion,
                           hasPaintedBands: fractions.contains(where: { $0 > 0 })) {
            flowTrigger &+= 1
        }
    }

    private var bands: some View {
        ZStack(alignment: .leading) {
            ForEach(labels.indices, id: \.self) { index in
                let start = fractions.prefix(index).reduce(0,+)
                StorageBandShape(start:start,end:start+fractions[index])
                    .fill(palette[index])
            }
        }
    }

    @ViewBuilder private var flowingBands: some View {
        if #available(iOS 17, *) {
            let reduced = reduceMotion
            // Only the six colored bands share this system animation clock.
            // The rounded track, labels and layout keep their existing pose.
            bands.keyframeAnimator(initialValue: 1.0, trigger: flowTrigger) { content, value in
                content.scaleEffect(x: reduced ? 1 : min(1,max(0,value)), y: 1, anchor: .leading)
            } keyframes: { _ in
                KeyframeTrack(\.self) {
                    MoveKeyframe(0.0)
                    LinearKeyframe(1.0, duration: StorageEntryFlowGate.duration,
                        timingCurve: .bezier(startControlPoint: .init(x:0.23,y:0.70),
                                             endControlPoint: .init(x:0.28,y:1)))
                }
            }
        } else {
            bands
        }
    }

    private func legend(_ index: Int) -> some View {
        HStack(spacing: Theme.Spacing.tight) {
            Circle().fill(palette[index]).frame(width: 7, height: 7).appPageElementMotion(.button).accessibilityHidden(true)
            Text(labels[index]).foregroundStyle(.secondary).appPageElementMotion(.rowText)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(labels[index]))
        .accessibilityValue(snapshot.map {
            ByteCountFormatter.string(fromByteCount: $0.appStorageBands[index], countStyle: .file)
        } ?? "—")
    }
}
#endif
