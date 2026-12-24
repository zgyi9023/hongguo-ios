import SwiftUI
#if DEBUG
import UIKit
#endif
import UserNotifications

@main
struct HongguoApp: App {
    /// Supplies the orientation lock used by 全屏观看.
    @UIApplicationDelegateAdaptor(HongguoAppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var library = LibraryStore.shared
    /// The default cache is small; covers are preloaded into it, and are about 50 KB each.
    init() {
        #if targetEnvironment(macCatalyst)
        URLCache.shared = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024)
        #else
        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024)
        #endif
        UNUserNotificationCenter.current().delegate = LocalReservations.shared
    }
    var body: some Scene {
        #if targetEnvironment(macCatalyst)
        WindowGroup { RootView().environmentObject(model).environmentObject(library)
            .frame(minWidth: 900, minHeight: 600) }
        #else
        WindowGroup { RootView().environmentObject(model).environmentObject(library) }
        #endif
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("hasChosenTheme") private var hasChosenTheme = false
    @State private var welcomeVisible = false
    @State private var pendingTheme = AppTheme.immersive
    @ObservedObject private var reservations = LocalReservations.shared
    #if DEBUG
    @State private var debugDetailDrama: Drama?
    @State private var debugGridDetail: DramaDetail?
    @State private var debugBrowsingDetail: DramaDetail?
    #endif

    var body: some View {
        RootTabView(selection: model.tabSelection)
        .fullScreenCover(item: $model.playback) { request in PlayerScreen(request: request, model: model).id(request.id).environmentObject(library) }
        .overlay { openingOverlay }
        .alert("暂时无法播放", isPresented: openErrorVisible) { Button("好") { model.openError = nil } } message: { Text(model.openError ?? "") }
        .sheet(isPresented: $welcomeVisible, onDismiss: { hasChosenTheme = true }) { themeWelcome }
        .onChange(of: model.windowStyle) { _ in model.applyWindowStyle() }
        .onAppear { model.startAppearanceTracking(); if !hasChosenTheme { pendingTheme = model.theme; welcomeVisible = true } }
        .onChange(of: systemScheme) { _ in model.refreshSystemAppearance() }
        .onChange(of: scenePhase) { phase in
            AccountService.shared.setAppActive(phase == .active)
            if phase != .active { model.recommendationPreloads.clear(); library.flush() }
            else { model.startAppearanceTracking(); AccountService.shared.resumePendingUploads() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            model.recommendationPreloads.clear()
        }
        .modifier(LaunchUpdatePrompt(deferred: updatePromptDeferred))

        #if DEBUG
        .task { await debugSnapshotIfRequested() }
        .fullScreenCover(item: $debugDetailDrama) { drama in
            NavigationStack { DetailView(drama: drama) }
                .environmentObject(model).environmentObject(library)
        }
        .fullScreenCover(isPresented: Binding(get: { debugGridDetail != nil }, set: { if !$0 { debugGridDetail = nil } })) {
            if let detail = debugGridDetail {
                NavigationStack {
                    EpisodeSelectionGrid(model: model, detail: detail, selected: 8, inPlayer: true,
                                         initialBrowsing: debugBrowsingDetail,
                                         selectSeasonEpisode: { _, _ in }, select: { _ in })
                        .navigationTitle(detail.episodeCountLabel("全部"))
                        .navigationBarTitleDisplayMode(.inline)
                }
                .preferredColorScheme(.dark)
                .environmentObject(model).environmentObject(library)
            }
        }
        #endif
        .task {
            AccountService.shared.setAppActive(scenePhase == .active)
            await AccountService.shared.restoreAtLaunch()
        }
        .task(id: scenePhase) { if scenePhase == .active { await reservations.refresh() } }
        .sheet(isPresented: Binding(get: { reservations.showReservations && !welcomeVisible && model.playback == nil },
                                    set: { reservations.showReservations = $0 })) {
            NavigationStack { NewDramaCalendarView(showReservations: true) }
                .environmentObject(model).environmentObject(library)
        }
    }

    @ViewBuilder private var openingOverlay: some View {
        if model.openingDramaID != nil { ZStack { Color.black.opacity(0.12).ignoresSafeArea(); ProgressView("正在获取选集…").padding(23).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19)) } }
    }
    private var openErrorVisible: Binding<Bool> { Binding(get: { model.openError != nil }, set: { if !$0 { model.openError = nil } }) }
    private var updatePromptDeferred: Bool { welcomeVisible || model.playback != nil || reservations.showReservations }

    private var themeWelcome: some View {
        NavigationStack {
            ScrollView { VStack(alignment: .leading, spacing: 18) { Text("选择喜欢的界面风格").font(.title2.bold()).foregroundStyle(model.appearance.ink); Text("三种风格，同样精彩。之后可在「我的 › 软件设置 › 外观设置」随时切换。").font(.subheadline).foregroundStyle(model.appearance.muted); ForEach(AppTheme.allCases) { theme in Button { pendingTheme = theme } label: { ThemePreview(theme: theme, selected: pendingTheme == theme) }.buttonStyle(.plain) }; Button { model.theme = pendingTheme; hasChosenTheme = true; welcomeVisible = false } label: { Text("开始发现好故事").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 8) }.buttonStyle(.borderedProminent).tint(model.appearance.accent); Button("暂不选择，保持当前风格") { hasChosenTheme = true; welcomeVisible = false }.font(.caption).frame(maxWidth: .infinity).foregroundStyle(model.appearance.muted) }.padding(22) }.background(model.appearance.background).toolbar { ToolbarItem(placement: .confirmationAction) { Button("稍后") { hasChosenTheme = true; welcomeVisible = false } } }
        }.presentationDragIndicator(.visible)
    }
}

private struct RootTabView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var selection: TabSelection

    var body: some View {
        TabView(selection: Binding(get: { selection.index }, set: { index in
            if index == 2 { selection.libraryVisit += 1 }
            selection.index = index
        })) {
            stack { HomeView() }.tabItem {
                Image(uiImage: AppTabIcons.image(for: .home, selected: selection.index == 0, theme: model.theme))
                Text("首页")
            }.tag(0)
            stack { DiscoverView() }.tabItem {
                Image(uiImage: AppTabIcons.image(for: .explore, selected: selection.index == 1, theme: model.theme))
                Text("发现")
            }.tag(1)
            stack { LibraryView(visit: selection.libraryVisit) }.tabItem {
                Image(uiImage: AppTabIcons.image(for: .videoLibrary, selected: selection.index == 2, theme: model.theme))
                Text("片单")
            }.tag(2)
            stack { MyView() }.tabItem {
                Image(uiImage: AppTabIcons.image(for: .person, selected: selection.index == 3, theme: model.theme))
                Text("我的")
            }.tag(3)
        }
        .onChange(of: selection.index) { if $0 != 0 { model.recommendationPreloads.clear() } }
        .tint(model.appearance.accent)
        .toolbarBackground(model.appearance.background, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .environment(\.colorScheme, model.isDark ? .dark : .light)
    }

    private func stack<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        NavigationStack { content().navigationDestination(for: Drama.self) { DetailView(drama: $0) } }
    }
}

/// Launch-time update prompt, held while `deferred` (theme welcome or player on screen) so it never hides behind them.
private struct LaunchUpdatePrompt: ViewModifier {
    @EnvironmentObject private var model: AppModel
    let deferred: Bool
    @State private var release: UpdateManifest?
    @State private var sheetVisible = false

    private var alertVisible: Binding<Bool> {
        Binding(get: { release != nil && !deferred }, set: { if !$0 { release = nil } })
    }
    private func summary(_ manifest: UpdateManifest) -> String {
        let heading = "\(manifest.version)（\(manifest.build)）已发布，当前为 \(UpdateService.shared.currentVersion)。"
        return ([heading] + manifest.releaseNotes.prefix(4).map { "• " + $0 }).joined(separator: "\n")
    }
    func body(content: Content) -> some View {
        content
            .alert("发现新版本", isPresented: alertVisible, presenting: release) { manifest in
                Button("查看更新") { release = nil; sheetVisible = true }
                Button("忽略此版本") { UpdateService.shared.ignore(manifest); release = nil }
                Button("稍后", role: .cancel) { release = nil }
            } message: { manifest in Text(summary(manifest)) }
            .sheet(isPresented: $sheetVisible) {
                NavigationStack { UpdateView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { sheetVisible = false } } } }
                    .environmentObject(model)
            }
            .task {
                // Delay automatic launch update check so cold-start feed and preview playback get full network priority.
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard !Task.isCancelled else { return }
                #if !targetEnvironment(macCatalyst)
                release = await UpdateService.shared.checkOnLaunch()
                #endif
            }
    }
}

#if DEBUG
extension RootView {
    /// Headless verification hook (Debug only): HONGSANFANG_DEBUG_SNAPSHOT=/path.png
    /// HONGSANFANG_DEBUG_ACTION=home|discover|play renders the key window to a PNG.
    @MainActor func debugSnapshotIfRequested() async {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["HONGSANFANG_DEBUG_SNAPSHOT"] else { return }
        let action = env["HONGSANFANG_DEBUG_ACTION"] ?? "home"
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        if action == "discover" {
            model.tabSelection.index = 1
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        } else if action == "play" {
            if let page = try? await DramaAPI.shared.home(feed: "recommend", offset: 0),
               let first = page.dramas.first {
                model.play(first)
            }
            try? await Task.sleep(nanoseconds: 9_000_000_000)
        } else if action == "watched-detail" || action == "watched-player" {
            // Seed watched marks (episodes 1-8 actually recorded) on a long series, then render
            // the detail episode grid or the player episode sheet for visual verification.
            if let page = try? await DramaAPI.shared.home(feed: "recommend", offset: 0),
               let candidate = page.dramas.first(where: { $0.episodeCount >= 20 }),
               let detail = try? await DramaAPI.shared.detail(drama: candidate), detail.episodes.count >= 12 {
                for episode in detail.episodes.prefix(8) {
                    library.record(drama: detail.drama, episode: episode, position: 30)
                }
                library.flush()
                if action == "watched-detail" {
                    debugDetailDrama = detail.drama
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                } else {
                    // Render the in-player episode grid directly: Catalyst modal sheets do not
                    // appear in drawHierarchy snapshots, so presenting the sheet proves nothing here.
                    debugGridDetail = detail
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                }
            }
        } else if action == "season-browse" {
            // Anchor on a multi-season series, browse another season in the grid:
            // the grid must show the browsed season while the anchor stays put.
            if let page = try? await DramaAPI.shared.search(query: "大乾毒士", offset: 0),
               let candidate = page.dramas.first(where: { $0.title.contains("第十季") }) ?? page.dramas.first,
               let anchor = try? await DramaAPI.shared.detail(drama: candidate) {
                let works = (try? await DramaAPI.shared.related(id: anchor.drama.id)) ?? []
                let choices = RelatedWorks.seasonChoices(currentID: anchor.drama.id, title: anchor.drama.title, works: works)
                if let other = choices.compactMap(\.work).first(where: { !$0.upcoming }),
                   let browsed = try? await DramaAPI.shared.detail(drama: other.drama) {
                    debugBrowsingDetail = browsed
                    debugGridDetail = anchor
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                }
            }
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        // Catalyst sheets may live in their own window: dump every visible window.
        let windows = scene.windows.filter { !$0.isHidden && $0.alpha > 0 }
        for (index, window) in windows.enumerated() {
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            if let data = image.pngData() {
                try? data.write(to: URL(fileURLWithPath: index == windows.count - 1 ? path : path + ".w\(index).png"))
            }
        }
    }
}
#endif
