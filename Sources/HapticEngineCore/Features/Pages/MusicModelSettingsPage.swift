#if os(iOS)
import SwiftUI
import Combine

struct MusicModelSettingsPage: View {
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @State private var sofaFiles: [MusicSOFALanguage: MusicModelRuntime.FilePresence] = [:]
    // Reserve the exact supported model rows before the asynchronous file
    // check. Otherwise the entire SOFA section changes vertical position
    // when inventory arrives during the native push transition.
    @State private var vocalRows: [MusicModelAssets.VocalRow] = MusicVocalModel.allCases.map {
        .init(id:$0.id,label:$0.label,model:$0,state:.missing)
    }
    @State private var inventoryReady=false
    @State private var needsForegroundRefresh=false
    @State private var selected = MusicVocalModel.selected
    @State private var refreshID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fileCheck: FileCheck = .idle
    @State private var runningKey: String?
    @State private var runtimeTask: Task<Void, Never>?
    private let modelJobs = MusicAlignmentJobs.shared.display
    @State private var modelTaskRunning=MusicAlignmentJobs.shared.display.modelTaskRunning
    @State private var runtimeResults: [String: DiagnosticResult] = [:]

    private enum FileCheck: Equatable {
        case idle, running, finished
    }

    private var feedbackAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.18)
    }

    private enum DiagnosticResult {
        case passed
        case failed(String)
        var shortLabel: String {
            switch self {
            case .passed: "自检通过"
            case .failed: "自检失败"
            }
        }

        var message: String {
            switch self {
            case .passed: "本机推理自检通过"
            case .failed(let reason): reason
            }
        }
    }

    var body: some View {
        let _ = locale
        Form {
            Section(HapticL10n.raw("人声分离")) {
                ForEach(vocalRows) { row in vocalRow(row) }
                if modelTaskRunning {
                    PreviewProtocolLineText("模型运行中，结束或暂停后可切换", textStyle: .footnote, ink: .secondary)
                }
                actionRow("检查本地文件", busy: fileCheck == .running,
                          result: fileCheck == .finished ? "检查完成" : nil) {
                    guard fileCheck != .running, runtimeTask == nil else { return }
                    fileCheck = .running
                    Task { await refresh(manual: true) }
                }
                .disabled(runtimeTask != nil || fileCheck == .running)
                actionRow("本机推理自检", busy: runningKey == vocalKey(selected)) {
                    runDiagnostic(model: selected)
                }
                .disabled(modelTaskRunning || runtimeTask != nil || fileCheck == .running ||
                          !vocalRows.contains(where: { $0.model == selected && $0.state == .verified }))
            }
            Section(HapticL10n.raw("SOFA 歌词对齐")) {
                PreviewProtocolLineText("可把转换后的 ONNX 和配套配置放进 文件 → 我的 iPhone → 触感引擎 → model。自检在本机离线执行，不播放声音；自检通过不等于已验证逐字歌词。", textStyle: .caption1, ink: .secondary)
                ForEach([MusicSOFALanguage.zh, .ja, .ko, .en]) { language in
                    sofaRow(language)
                }
            }
        }
        .hapticSettingsForm()
        .hapticSettingsDetailTitle("模型管理")
        .onReceive(modelJobs.$modelTaskRunning.removeDuplicates()) { value in
            if modelTaskRunning != value { modelTaskRunning=value }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .background { needsForegroundRefresh=true }
            // Notification/Control Center only makes the scene inactive.
            // That is not a file-system mutation and needs no revalidation.
            guard newPhase == .active, needsForegroundRefresh else { return }
            needsForegroundRefresh=false
            Task { await refresh() }
        }
        .onDisappear {
            refreshID = UUID()
            fileCheck = .idle
            runtimeTask?.cancel()
        }
    }

    @MainActor private func refresh(manual: Bool = false) async {
        guard manual ? fileCheck == .running : fileCheck != .running else { return }
        let id = UUID()
        refreshID = id
        async let vocals = MusicModelAssets.shared.vocalInventory()
        async let sofa = MusicModelRuntime.shared.phoneModelFiles()
        let (rows, files) = await (vocals, sofa)
        // Keep the inline busy indicator perceptible even when the inventory is cached.
        if manual { try? await Task.sleep(nanoseconds: 260_000_000) }
        guard !Task.isCancelled, refreshID == id else { return }
        func rank(_ row: MusicModelAssets.VocalRow) -> Int {
            if row.model == .kimVocal2 { return 0 }
            if row.model == .original9482 { return 1 }
            return 2
        }
        let sorted = rows.sorted {
            let first = rank($0), second = rank($1)
            if first != second { return first < second }
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let unchanged=vocalRows.count==sorted.count && zip(vocalRows,sorted).allSatisfy { old,new in
            old.id==new.id && old.label==new.label && old.model==new.model && old.state==new.state
        }
        if !unchanged { vocalRows=sorted }
        if sofaFiles != files { sofaFiles=files }
        let actual=MusicVocalModel.selected
        if selected != actual { selected=actual }
        if !inventoryReady { inventoryReady=true }
        if manual {
            runtimeResults = [:]
            fileCheck = .finished
        }
    }

    private func actionRow(_ title: String, busy: Bool, result: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(HapticL10n.raw(title)).foregroundStyle(.tint).hapticSettingsInk()
                Spacer()
                ZStack(alignment: .trailing) {
                    if busy {
                        ProgressView().controlSize(.small).hapticSettingsInk(.button)
                            .transition(.opacity)
                    } else if let result {
                        HStack(spacing:4) {
                            Image(systemName:"checkmark").hapticSettingsInk(.button, phaseOffset:0.38)
                            Text(HapticL10n.raw(result)).hapticSettingsInk(.rowText, phaseOffset:0.22)
                        }
                            .font(.footnote).foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .animation(feedbackAnimation, value: busy)
        }
        .buttonStyle(CheckButtonStyle(reduceMotion: reduceMotion))
        .accessibilityValue(HapticL10n.raw(busy ? "进行中" : result ?? ""))
    }

    private struct CheckButtonStyle: ButtonStyle {
        var reduceMotion: Bool
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.60 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        }
    }

    private func columns<Leading: View, Center: View, Trailing: View>(
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder center: () -> Center,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            leading().frame(maxWidth: .infinity, alignment: .leading)
            center().frame(maxWidth: .infinity, alignment: .center)
            trailing().frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: 36)
    }

    private func vocalRow(_ row: MusicModelAssets.VocalRow) -> some View {
        let verified = inventoryReady && row.model != nil && row.state == .verified
        let active = verified && row.model == selected
        let label: String
        if !inventoryReady { label="检查中" }
        else if row.model == nil { label = "不支持" }
        else {
            switch row.state {
            case .missing: label = "未安装"
            case .invalid: label = "校验未通过"
            case .verified: label = "就绪"
            }
        }
        let checked = row.model.flatMap { runtimeResults[vocalKey($0)] }
        let isTesting = row.model.map { runningKey == vocalKey($0) } ?? false
        let status = isTesting ? "自检中" : checked?.shortLabel ?? label
        let ready: Bool
        if case .failed? = checked { ready = false } else { ready = verified }
        return Button {
            guard verified, !modelJobs.modelTaskRunning, runtimeTask == nil, let model = row.model else { return }
            MusicVocalModel.select(model)
            selected = MusicVocalModel.selected
        } label: {
            columns {
                Text(row.label).foregroundStyle(.primary).lineLimit(2).hapticSettingsInk()
            } center: {
                Text(HapticL10n.raw(status)).font(.subheadline).multilineTextAlignment(.center).hapticSettingsInk(.rowText, phaseOffset:0.22)
                    .foregroundStyle(ready && !isTesting ? Color.green : Color.secondary)
            } trailing: {
                Image(systemName: active ? "circle.fill" : "circle").hapticSettingsInk(.button, phaseOffset:0.48)
                    .foregroundStyle(verified ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!verified || modelTaskRunning || runtimeTask != nil)
        .accessibilityValue((active ? HapticL10n.raw("已选中，") : "") + HapticL10n.raw(checked?.message ?? status))
        .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    private func sofaRow(_ language: MusicSOFALanguage) -> some View {
        let presence = sofaFiles[language]
        let checked = runtimeResults[language.rawValue]
        let isTesting = runningKey == language.rawValue
        let label = isTesting ? "自检中" : checked?.shortLabel ?? sofaFileLabel(presence)
        let ready: Bool
        switch checked {
        case .passed: ready = true
        case .failed: ready = false
        case nil: ready = presence == .present
        }
        return columns {
            Text(HapticL10n.raw(language.label)).hapticSettingsInk()
        } center: {
            Text(HapticL10n.raw(label)).font(.subheadline).multilineTextAlignment(.center).hapticSettingsInk(.rowText, phaseOffset:0.22)
                .foregroundStyle(ready && !isTesting ? Color.green : Color.secondary)
                .accessibilityLabel(HapticL10n.raw(checked?.message ?? label))
        } trailing: {
            Button {
                runDiagnostic(language: language)
            } label: {
                ZStack(alignment: .trailing) {
                    Text(HapticL10n.raw("自检")).opacity(isTesting ? 0 : 1).hapticSettingsInk(.button, phaseOffset:0.48)
                    if isTesting { ProgressView().controlSize(.small).hapticSettingsInk(.button, phaseOffset:0.48).transition(.opacity) }
                }
                .animation(feedbackAnimation, value: isTesting)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(HapticL10n.raw("自检") + " " + HapticL10n.raw(language.label))
            .accessibilityValue(isTesting ? HapticL10n.raw("进行中") : "")
            .disabled(presence != .present || modelTaskRunning || runtimeTask != nil || fileCheck == .running)
            
        }
    }

    private func sofaFileLabel(_ state: MusicModelRuntime.FilePresence?) -> String {
        switch state {
        case .none: "检查中"
        case .missing: "未找到模型"
        case .missingConfig: "缺少配置"
        case .missingDictionary: "缺少英语词典"
        case .unexpectedSize: "文件大小不符"
        case .present: "就绪"
        }
    }

    private func vocalKey(_ model: MusicVocalModel) -> String { "uvr:" + model.rawValue }

    private func runDiagnostic(language: MusicSOFALanguage? = nil, model: MusicVocalModel? = nil) {
        guard runtimeTask == nil, fileCheck != .running else { return }
        let key = language?.rawValue ?? model.map(vocalKey) ?? ""
        guard !key.isEmpty, MusicAlignmentJobs.shared.beginSelfTest() else { return }
        runtimeResults[key] = nil
        runningKey = key
        runtimeTask = Task { @MainActor in
            defer {
                runningKey = nil
                runtimeTask = nil
                MusicAlignmentJobs.shared.endSelfTest()
            }
            do {
                if let language { try await MusicModelRuntime.shared.checkSOFA(language) }
                else if let model { try await MusicModelRuntime.shared.checkUVR(model) }
                if !Task.isCancelled { runtimeResults[key] = .passed }
            } catch MusicModelRuntime.Failure.missing {
                if !Task.isCancelled { runtimeResults[key] = .failed("缺少模型或配置") }
            } catch MusicModelRuntime.Failure.invalid {
                if !Task.isCancelled { runtimeResults[key] = .failed("版本不匹配") }
            } catch {
                if !Task.isCancelled { runtimeResults[key] = .failed("推理出错，可导出日志") }
            }
        }
    }
}
#endif
