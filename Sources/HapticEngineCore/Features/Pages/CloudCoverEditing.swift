#if os(iOS)
import CryptoKit
import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CloudCoverStorage {
    private static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "MusicCloudCovers", directoryHint: .isDirectory)
    }

    private static func path(_ scope: String) -> URL {
        let key = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: key + ".jpg")
    }

    static func existing(_ scope: String) -> URL? {
        let file = path(scope)
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              let date = values.contentModificationDate else { return nil }
        var parts = URLComponents(url: file, resolvingAgainstBaseURL: false)
        parts?.fragment = String(date.timeIntervalSince1970)
        return parts?.url ?? file
    }

    static func read(_ url: URL) throws -> Data {
        let file = URL(fileURLWithPath: url.path).standardizedFileURL
        guard file.deletingLastPathComponent().path == directory.standardizedFileURL.path,
              file.lastPathComponent.range(of: #"^[0-9a-f]{64}\.jpg$"#, options: .regularExpression) != nil,
              (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
                  $0.isRegularFile == true && $0.isSymbolicLink != true
              }) == true else { throw CocoaError(.fileReadNoPermission) }
        return try Data(contentsOf: file)
    }

    static func write(_ bytes: Data, scope: String) throws -> URL {
        let file = path(scope)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: file, options: .atomic)
        return existing(scope) ?? file
    }

    static func load(_ data: Data) throws -> CGImage {
        guard data.count <= 64 * 1024 * 1024,
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
        return image
    }
}

@MainActor
enum CloudCoverSource: String, Identifiable {
    case files, photos
    var id: Self { self }
}

private struct CloudCoverSourceActionKey: EnvironmentKey {
    static let defaultValue: ((CloudCoverSource) -> Void)? = nil
}

private struct EditableCoverAccessibilityLabelKey: EnvironmentKey {
    static let defaultValue = Text("音乐云盘封面")
}

extension EnvironmentValues {
    var editableCoverAccessibilityLabel: Text {
        get { self[EditableCoverAccessibilityLabelKey.self] }
        set { self[EditableCoverAccessibilityLabelKey.self] = newValue }
    }

    var openCloudCoverSource: ((CloudCoverSource) -> Void)? {
        get { self[CloudCoverSourceActionKey.self] }
        set { self[CloudCoverSourceActionKey.self] = newValue }
    }
}

struct CloudCoverArtworkMenu: ViewModifier {
    @Environment(\.openCloudCoverSource) private var openSource
    @Environment(\.editableCoverAccessibilityLabel) private var coverLabel

    @ViewBuilder
    func body(content: Content) -> some View {
        if let openSource {
            content
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contextMenu {
                    Menu {
                        Button("从文件选取", systemImage: "folder") { openSource(.files) }
                        Button("从相册选取", systemImage: "photo.on.rectangle") { openSource(.photos) }
                    } label: { Label("更改此封面", systemImage: "photo") }
                }
                .accessibilityLabel(coverLabel)
                .accessibilityAction(named: Text("从文件选取")) { openSource(.files) }
                .accessibilityAction(named: Text("从相册选取")) { openSource(.photos) }
        } else {
            content.accessibilityHidden(true)
        }
    }
}

struct CloudCoverEditor: View {
    let scope: String
    var initialSource: CloudCoverSource? = nil
    let onSave: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picker: CloudCoverSource?
    @State private var pendingSelection: CloudCoverSelection?
    @State private var handledInitialSource = false
    @State private var image: CGImage?
    @State private var loading = false
    @State private var saving = false
    @State private var error: String?
    @StateObject private var controller = CloudCropController()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                topButton("xmark", title: "取消") { dismiss() }
                    .disabled(saving)
                Spacer()
                Text(image == nil ? "更改云盘封面" : "裁切云盘封面")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                topButton("checkmark", title: "完成", action: save)
                    .disabled(image == nil || loading)
                    .opacity(image == nil ? 0 : 1)
                    .accessibilityHidden(image == nil)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if let image {
                GeometryReader { geo in
                    let side = max(0, min(geo.size.width - 32, geo.size.height - 48))
                    VStack(spacing: 12) {
                        CloudSquareCrop(image: image, controller: controller)
                            .frame(width: side, height: side)
                            .overlay { Rectangle().strokeBorder(Color.primary.opacity(0.18)).allowsHitTesting(false) }
                        Text("双指缩放，拖动调整位置").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if !handledInitialSource || loading {
                Spacer()
                ProgressView()
                Spacer()
            } else {
                VStack(spacing: 18) {
                    Button("从文件选取", systemImage: "folder") { picker = .files }.appPageControlMotion()
                    Button("从相册选取", systemImage: "photo.on.rectangle") { picker = .photos }.appPageControlMotion()
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .appPageDestinationMotion(forceLocal:true)
        .interactiveDismissDisabled(loading || image != nil)
        .task {
            guard !handledInitialSource, let initialSource else { return }
            do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            handledInitialSource = true
            picker = initialSource
        }
        .sheet(item: $picker, onDismiss: finishPicker) { source in
            CloudCoverNativePicker(source: source) { selection in
                pendingSelection = selection
                picker = nil
            }
            .ignoresSafeArea()
        }
        .alert("封面未更改", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func topButton(_ symbol: String, title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
                .compatGlass(interactive: true, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title)).appPageControlMotion()
    }

    private func finishPicker() {
        let selection = pendingSelection
        pendingSelection = nil
        switch selection {
        case .file(let file):
            open {
                let scoped = file.startAccessingSecurityScopedResource()
                defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                      size <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                return try Data(contentsOf: file)
            }
        case .photo(let photo):
            open { try await photo.load() }
        case nil:
            if image == nil, initialSource != nil { dismiss() }
        }
    }

    private func open(_ source: @escaping @Sendable () async throws -> Data) {
        loading = true
        Task {
            defer { loading = false }
            do {
                image = try await Task.detached(priority: .userInitiated) {
                    try CloudCoverStorage.load(await source())
                }.value
            } catch { self.error = "无法读取图片，请换一张图片" }
        }
    }

    private func save() {
        guard let crop = controller.scroll?.croppedImage else {
            error = "还没加载好图片，请稍等"
            return
        }
        guard !saving, !loading else { return }
        let scope = self.scope
        saving = true
        loading = true
        Task {
            defer { loading = false; saving = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    let size = CGSize(width: 1024, height: 1024)
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    format.opaque = true
                    let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.88) { context in
                        UIColor.white.setFill()
                        let rect = CGRect(origin: .zero, size: size)
                        context.fill(rect)
                        UIImage(cgImage: crop).draw(in: rect)
                    }
                    return try CloudCoverStorage.write(data, scope: scope)
                }.value
                onSave(url)
                dismiss()
            } catch { self.error = "封面未保存，请重试" }
        }
    }
}

private enum CloudCoverSelection {
    case file(URL)
    case photo(CloudCoverPhoto)
}

private struct CloudCoverPhoto: @unchecked Sendable {
    let provider: NSItemProvider

    func load() async throws -> Data {
        guard let identifier = provider.registeredTypeIdentifiers.first(where: {
            UTType($0)?.conforms(to: .image) == true
        }) else { throw CocoaError(.fileReadCorruptFile) }
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
            }
        }
    }
}

/// Picker delegates collect the choice, but never dismiss the outer crop
/// host. Decode and present the crop only after this nested sheet closes.
private struct CloudCoverNativePicker: UIViewControllerRepresentable {
    let source: CloudCoverSource
    let onSelection: (CloudCoverSelection?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    func makeUIViewController(context: Context) -> UIViewController {
        switch source {
        case .files:
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: false)
            picker.delegate = context.coordinator
            return picker
        case .photos:
            var configuration = PHPickerConfiguration()
            configuration.filter = .images
            configuration.selectionLimit = 1
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = context.coordinator
            return picker
        }
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate, PHPickerViewControllerDelegate {
        let onSelection: (CloudCoverSelection?) -> Void
        init(onSelection: @escaping (CloudCoverSelection?) -> Void) { self.onSelection = onSelection }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onSelection(urls.first.map(CloudCoverSelection.file))
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onSelection(nil) }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onSelection(results.first.map { .photo(CloudCoverPhoto(provider: $0.itemProvider)) })
        }
    }
}

@MainActor private final class CloudCropController: ObservableObject {
    weak var scroll: CloudCropScroll?
}

private struct CloudSquareCrop: UIViewRepresentable {
    let image: CGImage
    let controller: CloudCropController

    func makeUIView(context: Context) -> CloudCropScroll {
        let scroll = CloudCropScroll(image: image)
        controller.scroll = scroll
        return scroll
    }

    func updateUIView(_ scroll: CloudCropScroll, context: Context) {}
}

@MainActor private final class CloudCropScroll: UIScrollView, UIScrollViewDelegate {
    private let image: CGImage
    private let picture = UIImageView()
    private var previousSize = CGSize.zero

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        picture.image = UIImage(cgImage: image)
        picture.frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        addSubview(picture)
        delegate = self
        contentSize = picture.frame.size
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        bounces = false
        bouncesZoom = false
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard previousSize != bounds.size, bounds.width > 0, bounds.height > 0 else { return }
        previousSize = bounds.size
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let fit = max(bounds.width / width, bounds.height / height)
        maximumZoomScale = max(minimumZoomScale, fit * 8)
        minimumZoomScale = fit
        maximumZoomScale = fit * 8
        zoomScale = fit
        contentOffset = CGPoint(x: max(0, (width * fit - bounds.width) / 2),
                                y: max(0, (height * fit - bounds.height) / 2))
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

    var croppedImage: CGImage? {
        guard previousSize != .zero, zoomScale > 0 else { return nil }
        let side = max(1, min(image.width, image.height, Int((min(bounds.width, bounds.height) / zoomScale).rounded())))
        let x = max(0, min(image.width - side, Int((contentOffset.x / zoomScale).rounded())))
        let y = max(0, min(image.height - side, Int((contentOffset.y / zoomScale).rounded())))
        return image.cropping(to: CGRect(x: x, y: y, width: side, height: side))
    }
}
#endif
