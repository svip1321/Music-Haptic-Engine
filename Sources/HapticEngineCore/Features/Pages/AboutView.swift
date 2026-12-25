import SwiftUI

private struct AboutLinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let detail: String?
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Label(title, systemImage: systemImage)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(url.absoluteString))
    }
}

/// Project licenses and genuine upstream acknowledgements.
struct OpenSourceLicensesView: View {
    private let info = AppAboutInfo()
    private let groups = BundledLegalDocument.thirdPartyNotices.text.map(ThirdPartyNotices.parse) ?? []
    @State private var document: BundledLegalDocument?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Group {
                Section {
                    documentRow(.license, title: "Music Haptic Engine", license: "GNU AGPL v3.0")
                    documentRow(.copying, title: "GNU GPL v3.0", license: "LGPL 引用的通用条款")
                    documentRow(.thirdPartyNotices, title: "第三方声明", license: "完整的引用说明与修改记录")
                } header: {
                    Text("许可证")
                }

                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    Section(LocalizedStringKey(group.title)) {
                        ForEach(Array(group.entries.enumerated()), id: \.offset) { _, entry in
                            ProjectRow(entry: entry)
                        }
                    }
                }

                if groups.isEmpty, let url = info.fileURL("ThirdPartyNotices/README.md") {
                    Section("致谢") {
                        AboutLinkRow(title: "在 GitHub 查看第三方声明", systemImage: "doc.text.magnifyingglass", detail: nil, url: url)
                    }
                }

                Section {
                    Text("感谢以上开源项目及其作者。各项目的许可证以其仓库中的文本为准。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        .navigationTitle("开源许可与致谢")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $document) { LegalDocumentSheet(document: $0) }
    }

    private func documentRow(_ doc: BundledLegalDocument, title: LocalizedStringKey, license: LocalizedStringKey) -> some View {
        Button {
            if doc.bundleURL != nil {
                document = doc
            } else if let url = info.fileURL(doc.rawValue) {
                openURL(url)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(license)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).appPageControlMotion()
    }
}

private struct ProjectRow: View {
    let entry: ThirdPartyNoticeEntry

    var body: some View {
        if let url = entry.url {
            Link(destination: url) { content(showsArrow: true) }
                .buttonStyle(.plain)
        } else {
            content(showsArrow: false)
        }
    }

    private func content(showsArrow: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: entry.name)
                if let license = entry.license {
                    Text(LocalizedStringKey(license))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if showsArrow {
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct LegalDocumentSheet: View {
    let document: BundledLegalDocument
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: document.text ?? "")
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(Text(verbatim: document.rawValue))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }.appPageControlMotion()
                }
            }
        }
        .appPageDestinationMotion(forceLocal: true)
    }
}
