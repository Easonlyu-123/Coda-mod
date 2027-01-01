import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var settings: SettingsManager
    @EnvironmentObject private var account: AccountStore
    @StateObject private var accountsPresentation = MusicAccountsPresentation()
    @Environment(\.openDestination) private var openDestination
    @StateObject private var storageModel = StorageSpaceModel()
    @ObservedObject private var theme = CodaThemeManager.shared
    @ObservedObject private var customSources = CustomJSSourceStore.shared
    @State private var pendingStorageDeletion: StorageItem?
    @State private var automaticCacheLimitMB: Int?
    @State private var showsDisclaimer = false
    #if DEBUG
    @State private var showsOnboardingPreview = false
    #endif

    /// iPhone presents settings in a sheet with its own stack; Mac and iPad
    /// show them in the main content column and push shared destinations.
    private enum SettingsPage: Hashable {
        case licenses
    }

    private var usesMainColumn: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    var body: some View {
        settingsForm
            .accessibilityIdentifier("settingsForm")
    }

    private var settingsForm: some View {
        Form {
            Group {
                MusicAccountsSection(presentation: accountsPresentation)
                #if DEBUG
                TemporarySettingsSection(showOnboarding: { showsOnboardingPreview = true })
                #endif
                #if os(macOS)

                AutoMixSettingsSection()
                #endif

                #if os(macOS)
                Section("外观") {
                    Toggle("桌面歌词", isOn: $settings.showDesktopLyrics)
                    if settings.showDesktopLyrics {
                        Toggle("桌面歌词水平居中", isOn: $settings.desktopLyricsCentered)
                    }
                    Text("在屏幕上悬浮显示当前歌词，可拖动调整位置")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                Section("音源") {
                    NavigationLink {
                        CustomJSSourcesView()
                    } label: {
                        HStack {
                            Label("自定义音源（JS）", systemImage: "doc.text")
                            Spacer()
                            Text(customSources.enabledSources.isEmpty
                                 ? String(localized: "未添加")
                                 : String(localized: "\(customSources.enabledSources.count) 个已启用"))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .pageFormNavigationRow()
                }

                Section("音源尝试") {
                    Picker("单个音源尝试时长", selection: $settings.sourceAttemptSeconds) {
                        Text("3 秒").tag(3)
                        Text("5 秒").tag(5)
                        Text("8 秒").tag(8)
                        Text("10 秒").tag(10)
                        Text("15 秒").tag(15)
                        Text("20 秒").tag(20)
                        Text("30 秒").tag(30)
                    }
                    Picker("同时尝试音源数", selection: $settings.parallelSources) {
                        Text("逐个尝试").tag(1)
                        Text("同时 2 个").tag(2)
                        Text("同时 3 个").tag(3)
                        Text("同时 4 个").tag(4)
                    }
                    Text("按音源顺序分组：同一组的音源同时尝试，谁先成功就用谁；这一组都失败再试下一组，找源更快。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }

                #if os(iOS)
                Section("播放") {
                    Picker("歌曲过渡", selection: $settings.songFadeSeconds) {
                        Text("关闭").tag(0.0)
                        Text("淡出淡入 1 秒").tag(1.0)
                        Text("淡出淡入 2 秒").tag(2.0)
                        Text("淡出淡入 3 秒").tag(3.0)
                        Text("淡出淡入 4 秒").tag(4.0)
                    }
                    Text("一首歌播完时声音平滑淡出，下一首再淡入，让歌曲之间衔接更自然；手动切歌仍立即响应。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                    Picker("下一首提前加载", selection: $settings.preloadNextSeconds) {
                        Text("关闭").tag(0)
                        Text("结尾前 5 秒").tag(5)
                        Text("结尾前 10 秒").tag(10)
                        Text("结尾前 15 秒").tag(15)
                        Text("结尾前 20 秒").tag(20)
                        Text("结尾前 30 秒").tag(30)
                        Text("结尾前 45 秒").tag(45)
                    }
                    Text("歌曲快播完时，在后台按当前音源顺序（含同时尝试音源数）预先加载下一首，播完直接接着放，衔接更顺滑。")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                Section("主题") {
                    NavigationLink {
                        CodaThemeSettingsView()
                    } label: {
                        HStack {
                            Label("主题", systemImage: "paintpalette")
                            Spacer()
                            Text(theme.themeID.displayName)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .pageFormNavigationRow()
                    Toggle(isOn: $settings.coverReactiveColors) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放页跟随封面变色")
                            Text("打开后播放页的背景和强调色跟着当前歌曲封面走，关了就用主题的颜色")
                                .font(Theme.Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // On iPhone the sheet's openDestination closes settings first.
                StorageSpaceSections(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                                     automaticLimitMB: automaticCacheLimitMB) {
                    openDestination(.downloaded)
                }

                #if os(macOS)
                Section("通用") {
                    NavigationLink(value: Destination.shortcuts) {
                        Label("快捷键", systemImage: "keyboard")
                    }
                    .pageFormNavigationRow()
                }
                #endif

                if account.provider == .netease { SyncSettingsSection() }

                if usesMainColumn {
                    AboutSections(licensesRoute: Destination.openSourceLicenses, showsDisclaimer: $showsDisclaimer)
                } else {
                    AboutSections(licensesRoute: SettingsPage.licenses, showsDisclaimer: $showsDisclaimer)
                }
            }
            .pageFormRows()
        }
        .pageFormStyle()
        .nativeTabBarScrolling()
        // Host presentations on the Form, never on a Section: iOS dismisses them when the List re-renders.
        .modifier(MusicAccountsPresenter(presentation: accountsPresentation))
        .storageSpaceHost(model: storageModel, pendingDeletion: $pendingStorageDeletion,
                          automaticLimitMB: $automaticCacheLimitMB)
        .sheet(isPresented: $showsDisclaimer) { DisclaimerView() }
        #if DEBUG
        .sheet(isPresented: $showsOnboardingPreview) {
            // Preview: never changes the accepted disclaimer version or completion state.
            OnboardingView(onDeclineDisclaimer: { showsOnboardingPreview = false },
                           onFinish: { showsOnboardingPreview = false })
        }
        #endif
        .navigationDestination(for: SettingsPage.self) { page in
            switch page {
            case .licenses:
                OpenSourceLicensesView()
            }
        }
    }

}
