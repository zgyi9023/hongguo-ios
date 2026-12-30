// SPDX-License-Identifier: GPL-3.0-only
#if os(tvOS)
import SwiftUI
import AVFoundation

// MARK: - Apple TV (tvOS) shell
//
// 红三方 tvOS 完整版：顶部 Tab + 焦点引擎。逻辑层（DramaAPI / AppModel /
// LibraryStore / AccountService / PlayerSession / 弹幕）与 iOS、Mac 共用；
// 离线下载在 tvOS 不提供（本地存储不可靠），历史靠云端自动同步。

struct TVRootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: Int = {
        #if DEBUG
        if let raw = ProcessInfo.processInfo.environment["HONGSANFANG_TV_TAB"], let value = Int(raw) {
            return min(max(value, 0), 6)
        }
        #endif
        return 0
    }()

    var body: some View {
        TabView(selection: $tab) {
            TVRecommendView()
                .tabItem { Label("推荐", systemImage: "play.rectangle.fill") }.tag(0)
            NavigationStack { TVDiscoverView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("发现", systemImage: "magnifyingglass") }.tag(1)
            NavigationStack { TVSearchView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("搜索", systemImage: "text.magnifyingglass") }.tag(2)
            NavigationStack { TVRankView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("排行", systemImage: "chart.bar.fill") }.tag(3)
            NavigationStack { TVHistoryView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }.tag(4)
            NavigationStack { TVLibraryView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("片单", systemImage: "bookmark.fill") }.tag(5)
            NavigationStack { TVMyView().background(Color(hex: 0x101114).ignoresSafeArea()) }
                .tabItem { Label("我的", systemImage: "person.crop.circle") }.tag(6)
        }
        .tint(Color(hex: 0xF08058))
        // Tab switches cross-fade instead of snapping (off with Reduce Motion).
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: tab)
    }
}

// MARK: Shared bits

/// tvOS reports a 1920x1080 point canvas for both 1080p and 4K output, but
/// TVs may overscan. Keep interactive content inside a generous safe margin
/// and derive widths from the actual container instead of fixed points, so
/// the same layout scales cleanly at either output resolution.
private enum TVLayout {
    static let horizontalMargin: CGFloat = 90
    static let gridSpacing: CGFloat = 36
    static let gridColumns = 6
    static var grid: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: gridSpacing), count: gridColumns)
    }
}

/// No visual of its own and no native focus wash (the default tvOS focus
/// morph paints a giant white blob over a full-screen label).
private struct TVInvisibleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct TVPosterCard: View {
    let drama: Drama
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PosterView(drama: drama).frame(maxWidth: .infinity)
            Text(drama.title).font(.system(size: 30, weight: .semibold)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if drama.episodeCount > 0 {
                Text("全 \(drama.episodeCount) 集").font(.system(size: 24)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TVDramaGrid: View {
    let dramas: [Drama]
    var onAppearLast: (() -> Void)? = nil
    @FocusState private var focusedID: String?
    var body: some View {
        LazyVGrid(columns: TVLayout.grid, spacing: 48) {
            ForEach(dramas) { drama in
                NavigationLink { DetailView(drama: drama) } label: { TVPosterCard(drama: drama) }
                    .buttonStyle(TVCardButtonStyle())
                    .focused($focusedID, equals: drama.id)
                    .onAppear { if drama.id == dramas.last?.id { onAppearLast?() } }
            }
        }
        .padding(.horizontal, TVLayout.horizontalMargin).padding(.vertical, 24)
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.environment["HONGSANFANG_TV_GRID_FOCUS"] == "1" {
                try? await Task.sleep(for: .seconds(1))
                focusedID = dramas.first?.id
            }
        }
        #endif
    }
}

private struct TVChipRow: View {
    let items: [(id: String, label: String)]
    @Binding var selection: String
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(items, id: \.id) { item in
                    Button(item.label) { selection = item.id }
                        .buttonStyle(TVFocusButtonStyle(filled: true))
                }
            }
            .padding(.horizontal, TVLayout.horizontalMargin).padding(.vertical, 8)
        }
    }
}

private struct TVLoadingState: View {
    let loading: Bool
    let error: String?
    let empty: Bool
    let retry: () -> Void
    var body: some View {
        if loading {
            ProgressView("正在加载…").padding(60)
        } else if let error {
            VStack(spacing: 24) {
                Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("重新加载", action: retry)
            }.padding(60)
        } else if empty {
            Text("暂无内容").foregroundStyle(.secondary).padding(60)
        }
    }
}

// MARK: 推荐轮播

private struct TVRecommendView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @StateObject private var loader = CatalogLoader()
    @StateObject private var preview = FeedPreview(library: .shared)
    @State private var index = 0
    @FocusState private var focus: String?
    @State private var debugDetail: Drama?
    @State private var pager: GuessPager?
    @State private var pagerKey: String?
    /// Preview sound on by default (user request 2026-12-30); the mute toggle
    /// in the info panel persists across launches and drama switches.
    @AppStorage("tvRecommendPreviewMuted") private var previewMuted = false

    private var current: Drama? {
        loader.dramas.indices.contains(index) ? loader.dramas[index] : nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let drama = current {
                GeometryReader { geometry in
                HStack(spacing: 0) {
                    infoPanel(drama)
                        .frame(width: geometry.size.width * 0.40)
                    ZStack {
                        AsyncImage(url: URL(string: drama.coverURL)) { phase in
                            if let image = phase.image {
                                image.resizable().scaledToFill()
                            } else { Color(white: 0.12) }
                        }
                        if preview.dramaID == drama.id, let player = preview.player {
                            // Mount as soon as the player exists: `rendered` is only
                            // set by the layer's first-frame callback, so gating the
                            // layer on it deadlocks into audio-only over the poster.
                            Color.black.opacity(0.35)
                            PlayerLayerView(player: player, aspectMode: .fit) {
                                preview.markRendered(for: player)
                            }
                        }
                        // Preview stage is its own focus target: up/down switch
                        // dramas ONLY while focus is here. The info-panel buttons
                        // keep plain focus-engine movement, so one remote press
                        // can no longer move focus and switch drama together
                        // (0.1.7 page-level onMoveCommand double-triggered).
                        Button { playCurrent(drama) } label: {
                            Color.clear.contentShape(Rectangle()).focusEffectDisabled()
                                .overlay {
                                    if focus == "stage" {
                                        RoundedRectangle(cornerRadius: 24)
                                            .stroke(Color(hex: 0xF08058), lineWidth: 5)
                                            .padding(18)
                                    }
                                }
                        }
                        .buttonStyle(TVInvisibleButtonStyle())
                        .focused($focus, equals: "stage")
                        .onMoveCommand { direction in
                            switch direction {
                            case .up: step(-1)
                            case .down: step(1)
                            case .left: focus = "play"
                            default: break
                            }
                        }
                        .accessibilityLabel("预览画面，上下键切剧，确认播放")
                    }
                    .frame(width: geometry.size.width * 0.60,
                           height: geometry.size.height)
                    .clipped()
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                }
            } else {
                TVLoadingState(loading: loader.isLoading, error: loader.error,
                               empty: !loader.isLoading) { load(reset: true) }
            }
        }
        // No page-level onMoveCommand: it fired alongside focus-engine
        // movement in the button rows, switching drama on every up/down.
        .onPlayPauseCommand { if let drama = current { playCurrent(drama) } }
        .task {
            // A slow login restore must not start an anonymous feed that is
            // immediately replaced (same guard as the phone/Mac home).
            if loader.dramas.isEmpty {
                _ = await account.waitForInitialVerificationIfNeeded(timeout: 4)
                if loader.dramas.isEmpty { load(reset: true) }
            }
        }
        .onChange(of: account.guessHistoryKey) { key in
            if let pagerKey, pagerKey != key { load(reset: true) }
        }
        #if DEBUG
        .task {
            // Headless verification: HONGSANFANG_TV_STEP=N logs the loaded
            // recommendation titles, then steps through N dramas (3s apart)
            // so screenshots can prove feed composition (真人/漫剧 mix).
            guard let raw = ProcessInfo.processInfo.environment["HONGSANFANG_TV_STEP"],
                  let steps = Int(raw), steps > 0 else { return }
            for _ in 0..<30 where loader.dramas.isEmpty {
                try? await Task.sleep(for: .seconds(1))
            }
            NSLog("TVRECOMMEND count=%d titles=%@", loader.dramas.count,
                  loader.dramas.map(\.title).joined(separator: " | "))
            for _ in 0..<steps {
                try? await Task.sleep(for: .seconds(3))
                step(1)
                NSLog("TVRECOMMEND index=%d title=%@", index, current?.title ?? "-")
            }
        }
        .task {
            // Headless verification: HONGSANFANG_TV_AUTOPLAY=1 opens the first drama.
            guard ProcessInfo.processInfo.environment["HONGSANFANG_TV_AUTOPLAY"] == "1" else { return }
            for _ in 0..<30 {
                if let drama = current { playCurrent(drama); return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task {
            // Headless verification: HONGSANFANG_TV_PLAY_QUERY=<query> searches
            // and plays the first match (e.g. a multi-season series for the
            // episode panel's season row).
            guard let query = ProcessInfo.processInfo.environment["HONGSANFANG_TV_PLAY_QUERY"],
                  !query.isEmpty else { return }
            if let page = try? await DramaAPI.shared.search(query: query, offset: 0),
               let drama = page.dramas.first {
                NSLog("TVRECOMMEND play-query=%@ title=%@", query, drama.title)
                model.play(drama)
            }
        }
        #endif
        #if DEBUG
        .onChange(of: focus) { value in
            NSLog("TVRECOMMEND focus=%@ index=%d", value ?? "nil", index)
        }
        .task {
            // HONGSANFANG_TV_FOCUS=play|stage|mute parks focus for screenshots.
            guard let target = ProcessInfo.processInfo.environment["HONGSANFANG_TV_FOCUS"] else { return }
            for _ in 0..<30 where current == nil { try? await Task.sleep(for: .seconds(1)) }
            try? await Task.sleep(for: .seconds(1))
            focus = target
        }
        #endif
        .onChange(of: index) { _ in syncPreview() }
        .onChange(of: loader.dramas.count) { _ in syncPreview() }
        .onChange(of: model.playback?.id) { id in
            if id == nil { syncPreview() } else { preview.stop() }
        }
        .onDisappear { preview.stop() }
        #if DEBUG
        .fullScreenCover(item: $debugDetail) { drama in
            NavigationStack { DetailView(drama: drama) }
        }
        .task {
            guard ProcessInfo.processInfo.environment["HONGSANFANG_TV_DETAIL"] == "1" else { return }
            for _ in 0..<30 {
                if let drama = current { debugDetail = drama; return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        #endif
    }

    private func infoPanel(_ drama: Drama) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            Spacer()
            Text("\(index + 1) / \(loader.dramas.count)")
                .font(.headline).foregroundStyle(.white.opacity(0.55))
            Text(drama.title).font(.system(size: 48, weight: .bold))
                .foregroundStyle(.white).lineLimit(3)
            if drama.episodeCount > 0 {
                Text("全 \(drama.episodeCount) 集")
                    .font(.title3).foregroundStyle(Color(hex: 0xF08058))
            }
            if !drama.summary.isEmpty {
                Text(drama.summary).font(.body).foregroundStyle(.white.opacity(0.72))
                    .lineLimit(4)
            }
            HStack(spacing: 16) {
                Button {
                    playCurrent(drama)
                } label: {
                    Label("立即播放", systemImage: "play.fill").font(.headline.bold()).lineLimit(1).fixedSize()
                }
                .buttonStyle(TVFocusButtonStyle(filled: true))
                .focused($focus, equals: "play")
                NavigationLink { DetailView(drama: drama) } label: {
                    Label("选集", systemImage: "square.grid.2x2").font(.headline).lineLimit(1).fixedSize()
                }
                .buttonStyle(TVFocusButtonStyle(filled: true))
                .focused($focus, equals: "episodes")
                Button {
                    model.toggleFavorite(drama)
                } label: {
                    Label(model.isFavorite(drama) ? "已收藏" : "收藏",
                          systemImage: model.isFavorite(drama) ? "star.fill" : "star")
                        .font(.headline).lineLimit(1).fixedSize()
                }
                .buttonStyle(TVFocusButtonStyle(filled: true))
                .focused($focus, equals: "favorite")
            }
            HStack(spacing: 8) {
                Button { step(-1) } label: { Label("上一部", systemImage: "chevron.up").lineLimit(1).fixedSize() }
                    .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 10)).disabled(index == 0)
                    .focused($focus, equals: "prev")
                Button { step(1) } label: { Label("下一部", systemImage: "chevron.down").lineLimit(1).fixedSize() }
                    .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 10))
                    .focused($focus, equals: "next")
                Button { load(reset: true) } label: { Label("换一批", systemImage: "arrow.clockwise").lineLimit(1).fixedSize() }
                    .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 10))
                    .focused($focus, equals: "refresh")
                // Second row: a fourth button in the first row overflowed the
                // 40% info panel and clipped this label behind the video.
                Button {
                    previewMuted.toggle()
                    preview.previewMuted = previewMuted
                    preview.player?.isMuted = previewMuted
                } label: {
                    Label(previewMuted ? "取消静音" : "静音",
                          systemImage: previewMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.headline).lineLimit(1).fixedSize()
                }
                .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 10))
                .focused($focus, equals: "mute")
            }
            Text("方向键选按钮 · 移到画面上下切剧 · 确认播放")
                .font(.caption).foregroundStyle(.white.opacity(0.45))
            Spacer()
        }
        .padding(.leading, TVLayout.horizontalMargin)
        .padding(.trailing, 40)
        .frame(maxHeight: .infinity)
        .background(Color(hex: 0x101114))
    }

    /// 立即播放: reuse the preview's already-loaded detail and hand its
    /// buffered player to the full session when available, instead of a
    /// fresh catalogue fetch that can come back empty for recommendation
    /// cards whose preview is already playing via first-episode VID.
    private func playCurrent(_ drama: Drama) {
        let resume = model.progress(for: drama.id)
        if let detail = preview.detail, detail.drama.id == drama.id, !detail.episodes.isEmpty {
            model.play(detail, resume: resume, recordsLocalHistory: true, feedPreview: preview)
        } else {
            model.play(drama, resume: resume, feedPreview: preview)
        }
    }

    private func step(_ delta: Int) {
        let next = index + delta
        guard loader.dramas.indices.contains(next) else {
            if delta > 0 { load() }
            return
        }
        index = next
        if next >= loader.dramas.count - 3 { load() }
    }

    /// Same mixed recommendation channel as phone/Mac (GuessPager, tab_type 16:
    /// 真人剧 + 漫剧 interleaved). The previous DramaAPI.home(feed: "recommend")
    /// mapped to the short_play category browse, which hard-filtered comics out.
    private func load(reset: Bool = false) {
        if reset { index = 0 }
        let owner = account.guessOwner
        let historyKey = account.guessHistoryKey
        let restart = reset || pager == nil || pagerKey != historyKey
        if restart {
            let previous = pager
            pager = GuessPager(owner: owner, channel: .recommendation, previous: previous,
                history: .shared, historyKey: historyKey,
                restoreCheckpoint: previous == nil,
                pullRefresh: previous != nil, fallbackOldestOnEmpty: true,
                onImpressions: { impressions in
                    Task { @MainActor in
                        guard AccountService.shared.guessOwner == owner else { return }
                        await AccountService.shared.reportRecommendationImpressions(owner: owner, impressions: impressions)
                    }
                },
                fetch: { cursor in try await AccountService.shared.guessBatch(owner: owner, cursor: cursor) },
                direct: { cursor in try await AccountService.shared.guessBatch(owner: owner, cursor: cursor, direct: true) })
            pagerKey = historyKey
        }
        guard let pager else { return }
        loader.load(reset: restart) { _ in try await pager.next() }
    }

    private func syncPreview() {
        guard model.playback == nil, let drama = current else { return }
        preview.previewMuted = previewMuted
        preview.play(drama, resume: model.progress(for: drama.id))
        if let pager {
            Task { await pager.visible([drama.id]) }
        }
    }
}

// MARK: 发现

private struct TVDiscoverView: View {
    @StateObject private var loader = CatalogLoader()
    @State private var genre = "short_play"
    @State private var sort = "hot_score"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                TVChipRow(items: [("short_play", "短剧"), ("comic_series", "漫剧"), ("ai_series", "AI 剧")],
                          selection: $genre)
                TVChipRow(items: [("hot_score", "最热"), ("online_time", "最新上架")],
                          selection: $sort)
                if loader.dramas.isEmpty {
                    TVLoadingState(loading: loader.isLoading, error: loader.error,
                                   empty: !loader.isLoading) { load(reset: true) }
                        .frame(maxWidth: .infinity)
                } else {
                    TVDramaGrid(dramas: loader.dramas) { load() }
                }
            }
        }
        .task { if loader.dramas.isEmpty { load(reset: true) } }
        .onChange(of: genre) { _ in load(reset: true) }
        .onChange(of: sort) { _ in load(reset: true) }
    }

    private func load(reset: Bool = false) {
        let genre = genre, sort = sort
        loader.load(reset: reset) { offset in
            try await DramaAPI.shared.browse(genre: genre, filters: ["sort": sort], offset: offset)
        }
    }
}

// MARK: 搜索

private struct TVSearchView: View {
    @StateObject private var loader = CatalogLoader()
    @State private var query = ""
    @State private var submitted = ""
    @State private var suggestions: [String] = []
    @AppStorage("tvSearchHistory") private var historyRaw = ""
    private var history: [String] {
        historyRaw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 24) {
                    TextField("输入剧名或关键词（支持拼音）", text: $query)
                        .font(.title3)
                        .onSubmit { submit(query) }
                    Button("搜索") { submit(query) }
                        .buttonStyle(TVFocusButtonStyle(filled: true))
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.horizontal, TVLayout.horizontalMargin).padding(.top, 20)

                if !suggestions.isEmpty {
                    TVChipRow(items: suggestions.map { ($0, $0) },
                              selection: Binding(get: { submitted }, set: { submit($0) }))
                }
                if submitted.isEmpty, !history.isEmpty {
                    Text("搜索历史").font(.title3.bold()).padding(.horizontal, TVLayout.horizontalMargin)
                    TVChipRow(items: history.map { ($0, $0) },
                              selection: Binding(get: { submitted }, set: { query = $0; submit($0) }))
                    Button("清空历史", role: .destructive) { historyRaw = "" }
                        .padding(.horizontal, TVLayout.horizontalMargin)
                }

                if !submitted.isEmpty {
                    if loader.dramas.isEmpty {
                        TVLoadingState(loading: loader.isLoading, error: loader.error,
                                       empty: !loader.isLoading) { load(reset: true) }
                            .frame(maxWidth: .infinity)
                    } else {
                        TVDramaGrid(dramas: loader.dramas) { load() }
                    }
                }
            }
        }
        .onChange(of: query) { value in
            Task {
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                suggestions = trimmed.isEmpty ? [] : ((try? await DramaAPI.shared.suggestions(query: trimmed)) ?? [])
            }
        }
    }

    private func submit(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        submitted = value
        var next = history.filter { $0 != value }
        next.insert(value, at: 0)
        historyRaw = next.prefix(12).joined(separator: "\n")
        load(reset: true)
    }

    private func load(reset: Bool = false) {
        let value = submitted
        loader.load(reset: reset) { offset in
            try await DramaAPI.shared.search(query: value, offset: offset)
        }
    }
}

// MARK: 排行

private struct TVRankView: View {
    @State private var board = RankBoard.all.rawValue
    @State private var entries: [RankEntry] = []
    @State private var page = 1
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                TVChipRow(items: RankBoard.allCases.map { ($0.rawValue, $0.label) },
                          selection: $board)
                if entries.isEmpty {
                    TVLoadingState(loading: loading, error: error, empty: !loading) {
                        Task { await load(reset: true) }
                    }.frame(maxWidth: .infinity)
                } else {
                    LazyVStack(spacing: 20) {
                        ForEach(entries) { entry in
                            NavigationLink { DetailView(drama: entry.drama) } label: {
                                HStack(spacing: 32) {
                                    Text("\(entry.rank)")
                                        .font(.system(size: 44, weight: .bold))
                                        .foregroundStyle(entry.rank <= 3 ? Color(hex: 0xF08058) : .secondary)
                                        .frame(width: 90)
                                    PosterView(drama: entry.drama).frame(width: 140)
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(entry.drama.title).font(.title3.bold()).lineLimit(2)
                                        if !entry.heat.isEmpty {
                                            Text(entry.heat).font(.caption).foregroundStyle(.secondary)
                                        }
                                        if entry.drama.episodeCount > 0 {
                                            Text("全 \(entry.drama.episodeCount) 集")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(24)
                            }
                            .buttonStyle(TVCardButtonStyle())
                            .onAppear { if entry.id == entries.last?.id { Task { await load() } } }
                        }
                    }
                    .padding(.horizontal, TVLayout.horizontalMargin).padding(.vertical, 20)
                }
            }
        }
        .task { if entries.isEmpty { await load(reset: true) } }
        .onChange(of: board) { _ in Task { await load(reset: true) } }
    }

    private func load(reset: Bool = false) async {
        guard !loading else { return }
        if reset { page = 1; entries = [] }
        loading = true; error = nil
        defer { loading = false }
        do {
            let result = try await DramaAPI.shared.rank(
                board: RankBoard(rawValue: board) ?? .all, page: page)
            let known = Set(entries.map(\.id))
            entries += result.entries.filter { !known.contains($0.id) }
            page += 1
        } catch {
            if entries.isEmpty { self.error = friendlyError(error) }
        }
    }
}

// MARK: 历史（独立一级页 + 手动同步）

/// Shared poster grid for 历史 / 片单： fixed 6 large cards inside the safe margin.
private struct TVEntryGrid: View {
    let rows: [(drama: Drama, subtitle: String, opens: Bool)]
    @FocusState private var focusedID: String?
    var body: some View {
        LazyVGrid(columns: TVLayout.grid, spacing: 48) {
            ForEach(rows, id: \.drama.id) { row in
                if row.opens {
                    NavigationLink { DetailView(drama: row.drama) } label: { card(row) }
                        .buttonStyle(TVCardButtonStyle())
                        .focused($focusedID, equals: row.drama.id)
                } else {
                    card(row)
                }
            }
        }
        .padding(.horizontal, TVLayout.horizontalMargin).padding(.vertical, 24)
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.environment["HONGSANFANG_TV_GRID_FOCUS"] == "1" {
                try? await Task.sleep(for: .seconds(1))
                focusedID = rows.first?.drama.id
            }
        }
        #endif
    }
    private func card(_ row: (drama: Drama, subtitle: String, opens: Bool)) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PosterView(drama: row.drama).frame(maxWidth: .infinity)
            Text(row.drama.title)
                .font(.system(size: 30, weight: .semibold)).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.subtitle)
                .font(.system(size: 24)).foregroundStyle(Color(hex: 0xF08058))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct TVHistoryView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 32) {
                    Text("观看历史").font(.system(size: 40, weight: .bold))
                        .padding(.leading, TVLayout.horizontalMargin)
                    Spacer()
                    syncButton
                }
                .padding(.top, 24)
                if let syncError = account.historySyncError {
                    Text(syncError).foregroundStyle(.orange).padding(.horizontal, TVLayout.horizontalMargin)
                }
                let entries = model.visibleHistory
                if entries.isEmpty {
                    Text(account.authenticated ? "暂无观看历史" : "暂无观看历史，登录后自动同步")
                        .foregroundStyle(.secondary).padding(60)
                        .frame(maxWidth: .infinity)
                } else {
                    TVEntryGrid(rows: entries.map {
                        ($0.drama, $0.episodeIndex > 0 ? "看到第 \($0.episodeIndex) 集" : "未开始", true)
                    })
                }
            }
        }
        .task { await account.autoSyncHistoryIfDue() }
        // Entering history also refreshes followed series' episode counts
        // (throttled inside refreshFollowing), so new episodes show without
        // waiting for the detail cache to expire.
        .task { await model.refreshFollowing() }
    }

    private var syncButton: some View {
        Button {
            Task { await account.syncHistoryNow(manual: true) }
        } label: {
            if account.historySyncing {
                Label("同步中…", systemImage: "arrow.triangle.2.circlepath")
            } else if !account.authenticated {
                Label("登录后同步", systemImage: "person.crop.circle.badge.questionmark")
            } else if account.historySyncError != nil {
                Label("同步失败 · 重试", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
            } else if let at = account.lastHistorySyncAt {
                Label("上次同步 \(at.formatted(date: .omitted, time: .shortened))",
                      systemImage: "checkmark.arrow.triangle.2.circlepath")
            } else {
                Label("手动同步", systemImage: "arrow.triangle.2.circlepath")
            }
        }
        .buttonStyle(TVFocusButtonStyle(filled: true))
        .disabled(account.historySyncing)
        .padding(.trailing, TVLayout.horizontalMargin)
    }
}

// MARK: 片单（收藏 / 点赞 / 预约）

private struct TVLibraryView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared
    @State private var section = "favorites"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                TVChipRow(items: [("favorites", "我的收藏"), ("likes", "我的点赞"), ("reservations", "我的预约")],
                          selection: $section)
                    .padding(.top, 24)
                let rows = currentRows
                if rows.isEmpty {
                    Text(emptyText).foregroundStyle(.secondary).padding(60)
                        .frame(maxWidth: .infinity)
                } else {
                    TVEntryGrid(rows: rows)
                }
            }
        }
        .task { await model.refreshFollowing() }
    }

    private var emptyText: String {
        switch section {
        case "likes": return account.authenticated ? "暂无点赞" : "登录后查看点赞"
        case "reservations": return account.authenticated ? "暂无预约" : "登录后查看预约"
        default: return "暂无收藏"
        }
    }

    private var currentRows: [(drama: Drama, subtitle: String, opens: Bool)] {
        switch section {
        case "likes":
            return account.likes.map { ($0, "已点赞", true) }
        case "reservations":
            let sorted = account.reservations.sorted { lhs, rhs in
                if lhs.online != rhs.online { return !lhs.online }
                let l = lhs.publishAt ?? 0, r = rhs.publishAt ?? 0
                if (l > 0) != (r > 0) { return l > 0 }
                return l < r
            }
            return sorted.map { reservation in
                let label = releaseLabel(reservation.publishText, publishAtMs: reservation.publishAt ?? 0)
                return (reservation.drama,
                        reservation.online ? "已上线" : (label.isEmpty ? "上线时间暂未公布" : label),
                        reservation.canOpen)
            }
        default:
            return model.visibleFavorites.map {
                ($0.drama, $0.episodeIndex > 0 ? "看到第 \($0.episodeIndex) 集" : "未开始", true)
            }
        }
    }
}

// MARK: 我的

private struct TVMyView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared
    @State private var showAccount = false

    var body: some View {
        List {
            Section("账号") {
                NavigationLink(isActive: $showAccount) {
                    AccountView()
                } label: {
                    Label(account.authenticated
                          ? (account.nickname.isEmpty ? "已登录" : account.nickname)
                          : "扫码登录红果账号",
                          systemImage: "person.crop.circle")
                }
                if account.authenticated {
                    Toggle("自动同步播放记录", isOn: $account.progressUploadsEnabled)
                    Button {
                        Task { await account.syncHistoryNow(manual: true) }
                    } label: {
                        Label(account.historySyncing ? "同步中…" : "手动同步观看记录",
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(account.historySyncing)
                }
            }
            Section("弹幕") {
                Toggle("显示弹幕", isOn: Binding(
                    get: { model.danmaku.enabled },
                    set: { var next = model.danmaku; next.enabled = $0; model.setDanmaku(next) }))
                // Explicit pickers: the shared settings panel's sliders are
                // drag-based and inert under the Siri remote.
                Picker("弹幕字号", selection: Binding(
                    get: { max(model.danmaku.font, 1) },
                    set: { var next = model.danmaku; next.font = $0; model.setDanmaku(next) })) {
                    Text("小").tag(1)
                    Text("中").tag(2)
                    Text("大").tag(3)
                    Text("特大").tag(4)
                }
                .disabled(!model.danmaku.enabled)
                Picker("弹幕透明度", selection: Binding(
                    get: { model.danmaku.opacity },
                    set: { var next = model.danmaku; next.opacity = $0; model.setDanmaku(next) })) {
                    ForEach(DanmakuPrefs.opacitySteps, id: \.self) { step in
                        Text("\(step)%").tag(step)
                    }
                }
                .disabled(!model.danmaku.enabled)
                Picker("弹幕显示区域", selection: Binding(
                    get: { max(model.danmaku.coverage, 1) },
                    set: { var next = model.danmaku; next.coverage = $0; model.setDanmaku(next) })) {
                    Text("顶部 1/4").tag(1)
                    Text("顶部 1/3").tag(2)
                    Text("顶部 1/2").tag(3)
                    Text("全屏").tag(4)
                }
                .disabled(!model.danmaku.enabled)
                NavigationLink("弹幕设置") {
                    DanmakuSettingsPanel(model: model)
                }
            }
            Section("画质提升") {
                Toggle("画质提升", isOn: $model.sharpenEnabled)
                Picker("提升强度", selection: $model.sharpenAmount) {
                    Text("弱").tag(25.0)
                    Text("适中").tag(45.0)
                    Text("强").tag(65.0)
                    Text("很强").tag(85.0)
                }
                .disabled(!model.sharpenEnabled)
                Toggle("超分增强（MetalFX）", isOn: $model.upscaleEnabled)
                    .disabled(!model.sharpenEnabled)
                Text("源流最高 1080p、码率较低，画质提升用锐化改善清晰观感，变不出原始细节。超分增强把画面算法补到电视显示尺寸（4K 上竖屏约 1215×2160），不支持的设备自动回退纯锐化。关闭画质提升后走原生画面、零额外开销。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("声音") {
                Picker("背景音压低", selection: $model.backgroundDuckingMode) {
                    ForEach(BackgroundDuckingMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                if let notice = model.backgroundDuckingNotice {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                Text("压低背景音乐、突出对白：弱档约压 6dB、强档约压 9dB（合成素材实测），自动按设备性能选档，播放菜单可随时切换。关闭为原生声音、零开销。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("播放") {
                Picker("倍速", selection: Binding(
                    get: { model.speed },
                    set: { model.speed = $0 })) {
                    ForEach([Float(0.75), 1, 1.25, 1.5, 2], id: \.self) { rate in
                        Text(PlaybackSpeed.label(rate)).tag(rate)
                    }
                }
                Toggle("自动连播下一集", isOn: $model.autoNext)
            }
            Section("关于") {
                LabeledContent("应用", value: "红三方 Apple TV 版")
                LabeledContent("版本", value: UpdateService.shared.currentVersion)
                Text("基于开源项目 OOIUa/hongguo-ios 二次开发，按 GPL-3.0 开源，改版源码同样公开。非官方客户端，与红果短剧及其运营方无隶属关系。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 1400)
        .frame(maxWidth: .infinity)
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.environment["HONGSANFANG_TV_QR"] == "1" {
                try? await Task.sleep(for: .seconds(1))
                showAccount = true
            }
        }
        #endif
    }
}

// MARK: 播放页（遥控语义）

struct TVPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var model: AppModel
    @StateObject private var session: PlayerSession
    @StateObject private var surface = PlayerSurface()
    @State private var controlsVisible = true
    @State private var focusMode = false
    @State private var episodesVisible: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["HONGSANFANG_TV_EPISODES"] == "1"
        #else
        return false
        #endif
    }()
    @State private var hideTask: Task<Void, Never>?
    /// Which control-bar option panel is open ("speed"/"quality"/"sharpen").
    /// A plain in-view panel, not SwiftUI Menu: session.position republishes
    /// twice a second and rebuilds the controls, which made the system menu
    /// panel flicker/re-present continuously while selecting.
    @State private var menuPanel: String?
    @State private var related: [RelatedWork] = []
    /// Season browsed in the episode panel; nil shows the playing season.
    /// Browsing a season never interrupts playback — only tapping an
    /// episode of another season switches (same rule as detail/Mac).
    @State private var browsingSeason: DramaDetail?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: String?
    /// Apple-style panel motion; nil (instant) under Reduce Motion.
    private var panelAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.38) }

    init(request: PlaybackRequest, model: AppModel) {
        self.model = model
        _session = StateObject(wrappedValue: PlayerSession(request: request, app: model))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurfaceView(surface: surface, aspectMode: .fit,
                              sharpenAmount: model.effectiveSharpenAmount, upscaleEnabled: model.sharpenEnabled && model.upscaleEnabled, videoSize: session.videoSize)
                .ignoresSafeArea()
            if model.danmaku.enabled, session.duration > 0 {
                GeometryReader { stage in
                    let band = stage.size.height * CGFloat(DanmakuPrefs.coverageFraction(max(model.danmaku.coverage, 1)))
                    DanmakuOverlay(seriesID: session.detail.drama.id,
                                   episodeID: session.episode.id,
                                   durationSeconds: session.duration,
                                   player: session.player,
                                   settings: model.danmaku,
                                   bandHeight: band,
                                   videoHeight: stage.size.height)
                        .frame(height: min(band + 30, stage.size.height))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }
                .ignoresSafeArea()
            }
            if session.buffering || session.preparing {
                ProgressView().controlSize(.large)
            }
            if let error = session.error {
                VStack(spacing: 24) {
                    Text(error).foregroundStyle(.white).multilineTextAlignment(.center)
                    Button("重试") { session.load(index: session.index) }
                    Button("返回") { dismiss() }
                }
                .padding(60)
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 24))
            }
            if controlsVisible && !episodesVisible {
                controls.transition(.opacity.combined(with: .offset(y: 24)))
            }
            if !focusMode && !episodesVisible {
                // A real Button (not Color.clear + tap gesture) so the Siri
                // remote select press reliably enters menu focus mode.
                Button { enterFocusMode() } label: {
                    Color.clear.contentShape(Rectangle()).focusEffectDisabled()
                }
                .buttonStyle(TVInvisibleButtonStyle())
                .focused($focus, equals: "stage")
                .onMoveCommand { direction in
                    showControls()
                    switch direction {
                    case .left: session.seekBy(-10)
                    case .right: session.seekBy(10)
                    case .up: session.previous()
                    case .down: session.next()
                    default: break
                    }
                }
            }
            if episodesVisible {
                episodePanel.transition(.move(edge: .trailing))
            }
            if let menuPanel, controlsVisible, !episodesVisible {
                optionPanel(menuPanel)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .preferredColorScheme(.dark)
        .onPlayPauseCommand { session.toggle(); showControls() }
        .onExitCommand {
            if menuPanel != nil { closeMenuPanel() }
            else if episodesVisible { withAnimation(panelAnimation) { episodesVisible = false }; enterFocusMode() }
            else if focusMode { exitFocusMode() }
            else if controlsVisible { enterFocusMode() }
            else { dismiss() }
        }
        .onChange(of: focus) { value in
            #if DEBUG
            NSLog("[TVPlayer] focus=%@", value ?? "nil")
            #endif
            if focusMode { scheduleHide() }
        }
        .task {
            session.setSceneActive(scenePhase == .active)
            surface.bind(session)
            session.start()
            focus = "stage"
            showControls()
            #if DEBUG
            if ProcessInfo.processInfo.environment["HONGSANFANG_TV_CONTROLS"] == "1" {
                try? await Task.sleep(for: .seconds(2))
                enterFocusMode()
                if let menu = ProcessInfo.processInfo.environment["HONGSANFANG_TV_MENU"] {
                    try? await Task.sleep(for: .seconds(1))
                    openMenuPanel(menu)
                }
            }
            #endif
        }
        .task(id: session.detail.drama.id) {
            // Season choices for the episode panel; loaded up front so the
            // season row is already there when the panel opens. A failure
            // just leaves the row out (single-season look).
            guard !session.offlineOnly else { return }
            await loadRelatedWorks(for: session.detail.drama.id, into: $related)
            #if DEBUG
            // Headless verification: HONGSANFANG_TV_BROWSE_SEASON=1 browses
            // the first other season in the panel without playing it.
            if ProcessInfo.processInfo.environment["HONGSANFANG_TV_BROWSE_SEASON"] == "1" {
                let choices = RelatedWorks.seasonChoices(currentID: session.detail.drama.id,
                                                         title: session.detail.drama.title, works: related)
                if let other = choices.compactMap(\.work).first(where: { !$0.upcoming }),
                   let loaded = try? await model.libraryDetail(other.drama), !loaded.episodes.isEmpty {
                    browsingSeason = loaded
                    NSLog("TVPlayer browse-season=%@ episodes=%d", loaded.drama.title, loaded.episodes.count)
                }
            }
            #endif
        }
        .onChange(of: scenePhase) { phase in
            session.setSceneActive(phase == .active)
            if phase == .background { session.suspend() }
        }
        .onDisappear {
            hideTask?.cancel()
            session.stop()
            surface.unbind()
        }
    }

    private var controls: some View {
        VStack {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.detail.drama.title).font(.title2.bold()).lineLimit(1)
                        .truncationMode(.tail)
                    Text("第 \(session.episode.index) 集 / \(session.detail.episodeCountLabel())")
                        .font(.headline).foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                if let notice = session.qualityNotice ?? session.endMessage {
                    Text(notice).font(.headline).foregroundStyle(.white.opacity(0.85))
                }
            }
            Spacer()
            VStack(spacing: 20) {
                HStack(spacing: 20) {
                    Text(clock(session.position)).font(.headline.monospacedDigit())
                    ProgressView(value: session.duration > 0
                                 ? min(max(session.position / session.duration, 0), 1) : 0)
                        .tint(Color(hex: 0xF08058))
                    Text(clock(session.duration)).font(.headline.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                }
                HStack(spacing: 12) {
                    Button { session.previous() } label: {
                        Label("上一集", systemImage: "backward.end.fill")
                    }.disabled(session.index == 0).focused($focus, equals: "ctl-prev")
                    Button { session.toggle() } label: {
                        Label(session.isPlaying ? "暂停" : "播放",
                              systemImage: session.isPlaying ? "pause.fill" : "play.fill")
                    }
                    .focused($focus, equals: "ctl-play")
                    Button { session.next() } label: {
                        Label("下一集", systemImage: "forward.end.fill")
                    }.disabled(session.index + 1 >= session.detail.episodes.count)
                        .focused($focus, equals: "ctl-next")
                    Button { session.seekBy(-10) } label: {
                        Label("快退", systemImage: "gobackward.10")
                    }.focused($focus, equals: "ctl-rewind")
                    Button { session.seekBy(10) } label: {
                        Label("快进", systemImage: "goforward.10")
                    }.focused($focus, equals: "ctl-forward")
                    Button {
                        // Always open on the playing season so focus lands on
                        // the current episode; browsing starts from there.
                        browsingSeason = nil
                        withAnimation(panelAnimation) { episodesVisible = true }
                        focusEpisodePanel()
                    } label: {
                        Label("选集", systemImage: "square.grid.2x2")
                    }.focused($focus, equals: "ctl-episodes")
                    Button { openMenuPanel("danmaku") } label: {
                        Label(model.danmaku.enabled ? "弹幕·\(danmakuFontLabel)" : "弹幕关",
                              systemImage: "text.bubble")
                    }.focused($focus, equals: "ctl-danmaku")
                    Button { openMenuPanel("speed") } label: {
                        Label(PlaybackSpeed.label(model.speed), systemImage: "gauge.with.dots.needle.50percent")
                    }.focused($focus, equals: "ctl-speed")
                    Button { openMenuPanel("quality") } label: {
                        Label(session.qualityLabel, systemImage: "rectangle.on.rectangle")
                    }.focused($focus, equals: "ctl-quality")
                    Button { openMenuPanel("sharpen") } label: {
                        Label(model.sharpenEnabled ? "画质\(Int(model.sharpenAmount))" : "画质关",
                              systemImage: "wand.and.stars")
                    }.focused($focus, equals: "ctl-sharpen")
                    Button { openMenuPanel("ducking") } label: {
                        Label("背景音\(model.backgroundDuckingMode.label)",
                              systemImage: "speaker.wave.2")
                    }.focused($focus, equals: "ctl-ducking")
                }
                .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 11, verticalPadding: 10))
                .font(.system(size: 23, weight: .semibold)).lineLimit(1)
                .frame(maxWidth: .infinity)
                Text(focusMode ? "左右键选择按钮 · 确认执行 · 返回键收起" : "左右快进退 · 上下切集 · 确认键打开菜单 · 播放键暂停")
                    .font(.caption).foregroundStyle(.white.opacity(0.5))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, TVLayout.horizontalMargin).padding(.vertical, 56)
        .background(
            LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.72)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }


    private var danmakuFontLabel: String {
        ["小", "小", "中", "大", "特大"][DanmakuPrefs.font(model.danmaku.font)]
    }

    /// Stable option panel for speed/quality/sharpen. Identity is fixed per
    /// option index, so the 0.5s position republishes re-render in place
    /// without dropping focus or re-presenting anything.
    private func optionPanel(_ kind: String) -> some View {
        let options: [(label: String, selected: Bool, action: () -> Void)] = {
            switch kind {
            case "speed":
                return [Float(0.75), 1, 1.25, 1.5, 2].map { rate in
                    (PlaybackSpeed.label(rate), model.speed == rate, { session.setSpeed(rate) })
                }
            case "quality":
                return PlaybackQuality.options.map { quality in
                    (PlaybackQuality.label(quality),
                     PlaybackQuality.normalize(model.playbackQuality) == quality,
                     { session.setQuality(quality) })
                }
            case "danmaku":
                var list: [(String, Bool, () -> Void)] = [
                    (model.danmaku.enabled ? "关闭弹幕" : "开启弹幕", false,
                     { var next = model.danmaku; next.enabled.toggle(); model.setDanmaku(next) })
                ]
                for (index, name) in [(1, "小"), (2, "中"), (3, "大"), (4, "特大")] {
                    list.append(("字号 · \(name)",
                                 model.danmaku.enabled && max(model.danmaku.font, 1) == index,
                                 { var next = model.danmaku; next.font = index; next.enabled = true; model.setDanmaku(next) }))
                }
                for step in DanmakuPrefs.opacitySteps {
                    list.append(("透明度 · \(step)%",
                                 model.danmaku.enabled && model.danmaku.opacity == step,
                                 { var next = model.danmaku; next.opacity = step; next.enabled = true; model.setDanmaku(next) }))
                }
                for (index, name) in [(1, "顶部 1/4"), (2, "顶部 1/3"), (3, "顶部 1/2"), (4, "全屏")] {
                    list.append(("区域 · \(name)",
                                 model.danmaku.enabled && max(model.danmaku.coverage, 1) == index,
                                 { var next = model.danmaku; next.coverage = index; next.enabled = true; model.setDanmaku(next) }))
                }
                return list
            case "ducking":
                return BackgroundDuckingMode.allCases.map { mode in
                    (mode == .ai ? "AI增强（降级强档）" : "背景音 · \(mode.label)",
                     model.backgroundDuckingMode == mode,
                     { model.backgroundDuckingMode = mode })
                }
            default:
                var list: [(String, Bool, () -> Void)] = [
                    (model.sharpenEnabled ? "关闭画质提升" : "开启画质提升", false,
                     { model.sharpenEnabled.toggle() }),
                    (model.upscaleEnabled ? "关闭超分增强" : "开启超分增强", model.upscaleEnabled,
                     { model.upscaleEnabled.toggle(); if model.upscaleEnabled { model.sharpenEnabled = true } })
                ]
                for (value, name) in [(25.0, "弱"), (45.0, "适中"), (65.0, "强"), (85.0, "很强")] {
                    list.append(("强度 · \(name)",
                                 model.sharpenEnabled && model.sharpenAmount == value,
                                 { model.sharpenAmount = value; model.sharpenEnabled = true }))
                }
                return list
            }
        }()
        return VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        Button {
                            option.action()
                            closeMenuPanel()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: option.selected ? "checkmark" : "circle")
                                    .opacity(option.selected ? 1 : 0.25)
                                Text(option.label)
                                Spacer(minLength: 0)
                            }
                            .frame(width: 340, alignment: .leading)
                        }
                        .buttonStyle(TVFocusButtonStyle(filled: true, horizontalPadding: 18, verticalPadding: 12))
                        .focused($focus, equals: "menu-\(index)")
                    }
                }
                .font(.system(size: 26, weight: .semibold))
                .padding(20)
                .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 24))
            }
            .padding(.horizontal, TVLayout.horizontalMargin)
            .padding(.bottom, 230)
        }
        .foregroundStyle(.white)
    }

    private func openMenuPanel(_ kind: String) {
        hideTask?.cancel() // never auto-hide controls under an open panel
        withAnimation(panelAnimation) { menuPanel = kind }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if menuPanel == kind { focus = "menu-0" }
        }
    }
    private func closeMenuPanel() {
        let kind = menuPanel
        withAnimation(panelAnimation) { menuPanel = nil }
        scheduleHide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if menuPanel == nil, focusMode, !episodesVisible, let kind {
                focus = "ctl-\(kind)"
            }
        }
    }

    private var episodePanel: some View {
        // Season row on top (multi-season only; SeasonSelector renders
        // nothing for a single season, so no placeholder space). Tapping a
        // season only browses its episodes; tapping an episode plays it —
        // another season hands off to a fresh session, like Mac/iOS.
        let shown = browsingSeason ?? session.detail
        let isAnchor = shown.drama.id == session.detail.drama.id
        return HStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("选集").font(.title2.bold())
                    Spacer()
                    Text(shown.episodeCountLabel())
                        .font(.headline).foregroundStyle(.white.opacity(0.6))
                }
                if !session.offlineOnly {
                    SeasonSelector(model: model, detail: session.detail, browsingID: shown.drama.id,
                                   works: related, colors: AppTheme.immersive.colors(dark: true)) { loaded in
                        browsingSeason = loaded.drama.id == session.detail.drama.id ? nil : loaded
                    }
                    .id(session.detail.drama.id)
                    .focusSection()
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 20)], spacing: 20) {
                        ForEach(Array(shown.episodes.enumerated()), id: \.element.id) { offset, episode in
                            let current = isAnchor && offset == session.index
                            let watched = model.progress(for: shown.drama.id)?.isWatched(episode.index) ?? false
                            Button {
                                if isAnchor {
                                    session.go(to: offset)
                                    withAnimation(panelAnimation) { episodesVisible = false }
                                    enterFocusMode()
                                } else {
                                    // Save the playing season against its own
                                    // drama before the new session looks up
                                    // that season's progress.
                                    session.stop()
                                    model.play(shown, index: offset)
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    Text("\(episode.index)")
                                        .font(.title3.bold())
                                    if current {
                                        Text("播放中").font(.caption2)
                                    } else if watched {
                                        Label("已看", systemImage: "checkmark").font(.caption2)
                                    }
                                }
                                .frame(minWidth: 92, minHeight: 72)
                                .background(current ? Color(hex: 0xC94426) : Color.white.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 14))
                                .opacity(watched && !current ? 0.55 : 1)
                            }
                            .buttonStyle(TVFocusButtonStyle(cornerRadius: 14))
                            .focused($focus, equals: "ep-\(offset)")
                            .accessibilityLabel("第 \(episode.index) 集" + (current ? "，播放中" : watched ? "，已看" : ""))
                        }
                    }
                }
                .focusSection()
                Button("关闭选集") { withAnimation(panelAnimation) { episodesVisible = false }; enterFocusMode() }
                    .buttonStyle(TVFocusButtonStyle(filled: true))
                    .focused($focus, equals: "ep-close")
            }
            .padding(48)
            .frame(width: 720)
            .frame(maxHeight: .infinity)
            .background(.black.opacity(0.88))
        }
        .foregroundStyle(.white)
        .ignoresSafeArea()
    }

    private func enterFocusMode() {
        withAnimation(panelAnimation) { controlsVisible = true }
        focusMode = true
        scheduleHide()
        // Assign focus a beat after the stage layer leaves the tree,
        // otherwise the focus engine drops it and no button highlights.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard focusMode && !episodesVisible else { return }
            #if DEBUG
            // Headless focus verification: HONGSANFANG_TV_FOCUS=ctl-next etc.
            if let target = ProcessInfo.processInfo.environment["HONGSANFANG_TV_FOCUS"],
               target.hasPrefix("ctl-") { focus = target; return }
            #endif
            focus = "ctl-play"
        }
    }
    private func focusEpisodePanel() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if episodesVisible { focus = "ep-\(session.index)" }
        }
    }
    private func exitFocusMode() {
        focusMode = false
        withAnimation(panelAnimation) { controlsVisible = false }
        hideTask?.cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            if !focusMode && !episodesVisible { focus = "stage" }
        }
    }
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, session.isPlaying, !episodesVisible, menuPanel == nil else { return }
            exitFocusMode()
        }
    }
    private func showControls() {
        withAnimation(panelAnimation) { controlsVisible = true }
        scheduleHide()
    }

    private func clock(_ seconds: Double) -> String {
        let safe = max(0, Int(min(seconds, 86400)))
        return String(format: "%02d:%02d", safe / 60, safe % 60)
    }
}
#endif
