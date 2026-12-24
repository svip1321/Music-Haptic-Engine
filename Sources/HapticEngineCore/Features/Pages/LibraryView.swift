import SwiftUI

// The same library page is used by phone tabs and compact windows.

struct LibraryView: View {
    @Binding var showLogin: Bool
    var shortcutPulseChannel:AppChromePulseChannel? = nil
    @State private var shortcutGroupPulse:Date?
    @Environment(\.openDestination) private var openDestination
    @EnvironmentObject private var account: AccountStore
    @ObservedObject private var aggregate = AggregateMode.shared
    @State private var showSettings = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settingsTapPulse: Date?

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    var body: some View {
        Group {
            if isPhone {
                phonePage
            } else {
                tabletPage
            }
        }
        .onReceive(shortcutPulseChannel?.events ?? AppChromePulseChannel.empty) { stamp in
            guard let stamp,Date().timeIntervalSince(stamp)<AppTabMotionTiming.duration,
                  shortcutGroupPulse.map({stamp>$0}) ?? true else{return}
            shortcutGroupPulse=stamp
        }
        .textCase(nil)
        .appTabRootNavigationTitle(HapticL10n.string( "音乐库"))
        .panelRefresh(key: "ios-library:\(account.sessionRevision):\(account.libraryRevision):\(SidebarResources.playbackRevision)") { force in
            async let saved: Void = AggregateCollections.shared.refresh(force: force)
            await refresh(force: force)
            await saved
        }
        .toolbar {
            #if os(iOS) && compiler(>=6.2)
            if #available(iOS 26.0,*), animatesPhoneShortcuts {
                ToolbarItem(placement:.primaryAction) {
                    Button(action:openSettings) {
                        ZStack {
                            Color.clear.frame(width:44,height:44)
                                .compatGlass(interactive:true,in:Circle())
                                .libraryGlassBasePulse([settingsTapPulse,shortcutGroupPulse].compactMap { $0 }.max(),
                                                       duration:settingsGroupIsLatest ? AppTabMotionTiming.duration : SettingsGearMotion.duration)
                            settingsToolbarGlyph
                        }
                        .frame(width:44,height:44)
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("设置")
                }
                // The glass is still native, but now the actual circle is
                // part of the label and can animate separately from the gear.
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement:.primaryAction) {
                    Button(action:openSettings) { settingsToolbarGlyph }
                        .accessibilityLabel("设置")
                }
            }
            #else
            ToolbarItem(placement:.primaryAction) {
                Button(action:openSettings) { settingsToolbarGlyph }
                    .accessibilityLabel("设置")
            }
            #endif
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
                    .navigationTitle("设置")
                    .appPageDestinationMotion()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") {
                                showSettings = false
                            }.appPageControlMotion()
                        }
                    }
            }
            .environment(\.appPageRootOwnsCue, false)
            .environment(\.appPageElementCue, nil)
            .environment(\.appPageSongMotionChannel,nil)
            .environment(\.appPageSettingsRowsStatic,true)
            .environment(\.appPageNewControlMotionEnabled,false)
            .environment(\.openDestination, { destination in
                showSettings = false
                openDestination(destination)
            })
        }
    }

    private func openSettings() {
        if animatesPhoneShortcuts && !reduceMotion { settingsTapPulse=Date() }
        showSettings=true
    }

    private var settingsGroupIsLatest:Bool {
        guard let shortcutGroupPulse else{return false}
        return settingsTapPulse.map{$0 <= shortcutGroupPulse} ?? true
    }

    @ViewBuilder private var settingsToolbarGlyph: some View {
        #if os(iOS)
        if animatesPhoneShortcuts && !reduceMotion {
            LibrarySettingsGearGlyph(pulse: [settingsTapPulse, shortcutGroupPulse].compactMap { $0 }.max(),synchronized:settingsGroupIsLatest)
        } else {
            Image(systemName: "gearshape")
        }
        #else
        Image(systemName: "gearshape")
        #endif
    }

    private func refresh(force: Bool) async {
        if account.provider.supports(.profileStatistics), account.authenticatedAccountID != nil {
            if isPhone { await account.refreshSublists(force: force) }
            return
        }
        await account.refreshLibrary(force: force)
        if account.provider.supports(.collectionArtists) { await account.refreshSublists(force: force) }
    }

    private var phonePage: some View {
        ProfileDetailPage() {
            // Its own stack, so the title can lift it; same spacing as the page's.
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                // The section spacing, then the account header's top padding.
                AppTabRootTitleHeader(pageGapBelow: Theme.Spacing.section + Theme.Spacing.component)
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                accountHeader
                    .padding(.horizontal, phoneLayout.contentInset)
                    .padding(.top, Theme.Spacing.component)
                if !aggregate.providers.isEmpty { AggregateLibrarySections() }
                PlayerClearanceSpacer()
            }
            .appTabRootTitleLift()
        }
    }

    private var tabletPage: some View {
        List {
            Section {
                if account.provider.supports(.accountSync) { SyncedLoginButtons() }
                accountHeader
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 16, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if !aggregate.providers.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: Theme.Spacing.section) { AggregateLibrarySections() }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            Section {
                PlayerClearanceSpacer()
                    .listRowBackground(Color.clear)
            }
        }
    }

    private var animatesPhoneShortcuts: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone
        #else
        false
        #endif
    }

    private var accountHeader: some View {
        LibraryAccountHeader(
            entries: LibraryAccountEntry.enabled,
            loginProvider: account.provider,
            hasCloud: aggregate.hasCloud,
            onLogin: { showLogin = true },
            onCloud: { openPhoneShortcut(.cloud) },
            onRecents: { openPhoneShortcut(.recents, requiresLogin: false) },
            onDownloads: { openPhoneShortcut(.downloaded, requiresLogin: false) },
            animatesShortcuts: animatesPhoneShortcuts,
            shortcutGroupPulse: shortcutGroupPulse
        ) {
            profileMoreActions
        }
    }

    private func openPhoneShortcut(_ destination: Destination, requiresLogin: Bool = true) {
        if requiresLogin && !account.hasAuthCookie {
            showLogin = true
        } else {
            openDestination(destination)
        }
    }

    @ViewBuilder
    private var profileMoreActions: some View {
        if !aggregate.providers.isEmpty {
            Button { openPhoneShortcut(.collections, requiresLogin: false) } label: {
                Label("我的收藏", systemImage: "star")
            }
        }
        if account.provider.supports(.playRanking), isPhone {
            Button { openPhoneShortcut(.playRanking) } label: {
                Label("播放排行", systemImage: "chart.bar")
            }
        }
    }
}
