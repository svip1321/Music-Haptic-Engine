import SwiftUI
import UIKit

extension View {
    @ViewBuilder func hapticSettingsForm(rootTitle: Bool = false) -> some View {
        if #available(iOS 18, *) {
            self.formStyle(HapticSettingsFormStyle(rootTitle: rootTitle))
        } else {
            self.formStyle(.grouped)
        }
    }
    /// Small leaves receive the same one-shot, viewport-scoped Music cue.
    func hapticSettingsInk(_ kind: AppPageElementKind = .rowText, phaseOffset:Double = 0) -> some View {
        appPageElementMotion(kind,phaseOffset:phaseOffset)
    }
    func hapticSettingsDetailTitle(_ title: String, forceLocal: Bool = false, localizes: Bool = true) -> some View {
        self.navigationTitle(localizes ? HapticL10n.raw(title) : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text(localizes ? HapticL10n.raw(title) : title).font(.headline)
                        .appPageTitleMotion(onOwnEntry: true)
                }
            }
            .appPageDestinationMotion(forceLocal: forceLocal)
    }
    @ViewBuilder func hapticSettingsNavigation() -> some View {
        if #available(iOS 18, *) { buttonStyle(HapticSettingsNavigationStyle()) }
        else { self }
    }
}

@available(iOS 18, *)
private struct HapticSettingsFormStyle: FormStyle {
    let rootTitle: Bool
    init(rootTitle: Bool) { self.rootTitle = rootTitle }
    private var phoneLayout = PhonePageLayout()
    var bodyInset: CGFloat { phoneLayout.contentInset }

    func makeBody(configuration: Configuration) -> some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if rootTitle { AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section) }
                // Settings' fixed set of sections is small. An eager root
                // gives the system snapshot and first foreground frame exactly
                // the same measured heights, without LazyVStack estimation.
                Group {
                    if rootTitle {
                        VStack(alignment:.leading,spacing:26) {
                            ForEach(sections:configuration.content) {section in HapticSettingsSection(section:section,eager:true)}
                            PlayerClearanceSpacer()
                        }
                    } else {
                        LazyVStack(alignment:.leading,spacing:26) {
                            ForEach(sections:configuration.content) {section in HapticSettingsSection(section:section,eager:false)}
                            PlayerClearanceSpacer()
                        }
                    }
                }
                .padding(.horizontal, bodyInset)
                .padding(.top, rootTitle ? 0 : 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(HapticRootLift(enabled: rootTitle))
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .toggleStyle(HapticSettingsToggleStyle())
        .labelStyle(HapticSettingsLabelStyle())
        .labeledContentStyle(HapticSettingsValueStyle())
        .pickerStyle(.menu)
    }
}

@available(iOS 18, *)
private struct HapticRootLift: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.appTabRootTitleLift() }
        else { content }
    }
}

@available(iOS 18, *)
private struct HapticSettingsSection: View {
    let section: SectionConfiguration
    let eager:Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !section.header.isEmpty {
                section.header
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .hapticSettingsInk(.section)
                    .padding(.horizontal, 20)
                    .zIndex(1)
            }
            if !section.content.isEmpty {
                Group {
                    if eager {
                        VStack(alignment:.leading,spacing:0) {rows}
                    } else {
                        LazyVStack(alignment:.leading,spacing:0) {rows}
                    }
                }
                .background {
                    // Only the rounded background, not the row group, moves.
                    // Bound the transform itself; never crop the rounded path.
                    Color.clear.hapticRoundedPanel(scheme:scheme)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            if !section.footer.isEmpty {
                section.footer
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .hapticSettingsInk(.section)
                    .padding(.horizontal, 20)
                    .zIndex(1)
            }
        }
    }
    @ViewBuilder private var rows:some View {
                    ForEach(section.content) { row in
                        row
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 12)
                            // Clip only the padded row bounds, never its inner glyphs.
                            // This leaves room for each independent leaf to rebound.
                            .clipped()
                        if row.id != section.content.last?.id {
                            Divider().padding(.leading, 20).padding(.trailing, 20)
                        }
                    }
    }

}

@available(iOS 18, *)
private struct HapticSettingsLabelStyle: LabelStyle {
    @Environment(\.appThemePalette) private var appThemePalette
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.icon
                .foregroundStyle(appThemePalette.accent)
                .frame(width: 24)
                .hapticSettingsInk(.button)
            configuration.title
                .hapticSettingsInk(.rowText, phaseOffset:0.12)
        }
    }
}

@available(iOS 18, *)
private struct HapticSettingsToggleStyle: ToggleStyle {
    @Environment(\.appThemePalette) private var appThemePalette
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(appThemePalette.accent)
                .hapticSettingsInk(.button, phaseOffset:0.38)
        }
    }
}

@available(iOS 18, *)
private struct HapticSettingsValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
            Spacer(minLength: 8)
            configuration.content
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .hapticSettingsInk(.button, phaseOffset:0.38)
        }
    }
}

@available(iOS 18, *)
private struct HapticSettingsNavigationStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 6)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
                .hapticSettingsInk(.button, phaseOffset:0.38)
        }
        .contentShape(Rectangle())
        .opacity(configuration.isPressed ? 0.65 : 1)
    }
}
