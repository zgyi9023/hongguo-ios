// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// A late release date updates the existing button without replacing the episode grid.
@MainActor
func loadRelatedWorks(for id: String, into works: Binding<[RelatedWork]>) async {
    works.wrappedValue = []
    guard let rows = try? await DramaAPI.shared.related(id: id), !Task.isCancelled else { return }
    works.wrappedValue = rows
    for work in rows.filter(\.upcoming).prefix(3) {
        guard !Task.isCancelled else { return }
        guard let text = try? await DramaAPI.shared.upcomingRelease(id: work.id, title: work.drama.title),
              !text.isEmpty, !Task.isCancelled,
              let index = works.wrappedValue.firstIndex(where: { $0.id == work.id }) else { continue }
        works.wrappedValue[index].releaseText = text
    }
}

/// Season buttons only browse: tapping a season loads it and hands the detail to `onBrowse`
/// so the caller can swap its episode grid. Playback starts only when an episode is tapped.
/// `detail` is the anchor (playing/current) season; `browsingID` is the season whose
/// episodes are currently shown, which may differ from the anchor.
struct SeasonSelector: View {
    let model: AppModel
    let detail: DramaDetail
    let browsingID: String
    let works: [RelatedWork]
    let colors: ThemeColors
    let onBrowse: (DramaDetail) -> Void

    @ObservedObject private var account = AccountService.shared
    @ObservedObject private var localReservations = LocalReservations.shared
    @State private var reservationChange: ReservationChange?
    @State private var selected: String?
    @State private var error: String?
    // Season strip scrolling: arrows + mouse drag for many-season series on desktop.
    @State private var stripOffset: CGFloat = 0
    @State private var stripContentWidth: CGFloat = 0
    @State private var stripContainerWidth: CGFloat = 0
    @State private var stripScrollBox: Any? // ScrollPosition, iOS 18+
    @State private var stripDragStartOffset: CGFloat?
    @State private var stripDragEndedAt = Date.distantPast

    var body: some View {
        let choices = RelatedWorks.seasonChoices(currentID: detail.drama.id, title: detail.drama.title, works: works)
        if let current = choices.first(where: { $0.work == nil }) {
            let browsing = choices.first { ($0.work?.id ?? detail.drama.id) == browsingID }
            VStack(alignment: .leading, spacing: 8) {
                Text(browsingID == detail.drama.id || browsing == nil
                     ? "共 \(choices.count) 季 · 当前第 \(current.number) 季"
                     : "共 \(choices.count) 季 · 当前第 \(current.number) 季 · 浏览第 \(browsing!.number) 季")
                    .font(.caption.weight(.medium)).foregroundStyle(colors.muted)
                ScrollViewReader { proxy in
                    HStack(spacing: 4) {
                        if stripOverflows {
                            stripArrow("chevron.left", enabled: stripOffset > 4, label: "向左滚动季列表") {
                                scrollStrip(by: -stripContainerWidth * 0.8)
                            }
                        }
                        stripScrollView(choices: choices, initial: browsing ?? current, proxy: proxy)
                        if stripOverflows {
                            stripArrow("chevron.right",
                                       enabled: stripOffset < stripContentWidth - stripContainerWidth - 4,
                                       label: "向右滚动季列表") {
                                scrollStrip(by: stripContainerWidth * 0.8)
                            }
                        }
                    }
                    .onChange(of: browsingID) { _ in
                        if let browsing { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(browsing.number, anchor: .center) } }
                    }
                }
                if let error { Text(error).font(.caption).foregroundStyle(colors.muted) }
            }
            .accessibilityIdentifier("season.selector")
            .reservationConfirmation($reservationChange, account: account)
            .task(id: selected) {
                guard let selected, let work = choices.compactMap(\.work).first(where: { $0.id == selected && !$0.upcoming }) else { return }
                let owner = account.playbackToken
                defer { if self.selected == selected { self.selected = nil } }
                do {
                    let loaded = try await model.libraryDetail(work.drama)
                    guard !Task.isCancelled, owner == account.playbackToken, self.selected == selected,
                          loaded.drama.id == selected else { return }
                    guard !loaded.episodes.isEmpty else { error = "这一季暂时没有可播放的剧集"; return }
                    onBrowse(loaded)
                } catch {
                    if !Task.isCancelled, owner == account.playbackToken { self.error = friendlyError(error) }
                }
            }
            .onChange(of: account.playbackToken) { _ in selected = nil; error = nil }
        }
    }

    private var stripOverflows: Bool {
        stripContentWidth > stripContainerWidth + 4 && stripContainerWidth > 0
    }

    @available(iOS 18, tvOS 18, *)
    private var stripScrollBinding: Binding<ScrollPosition> {
        Binding(get: { (stripScrollBox as? ScrollPosition) ?? ScrollPosition() },
                set: { stripScrollBox = $0 })
    }

    private func scrollStrip(by delta: CGFloat) {
        guard #available(iOS 18, tvOS 18, *) else { return }
        let maxOffset = max(0, stripContentWidth - stripContainerWidth)
        let target = min(max(stripOffset + delta, 0), maxOffset)
        withAnimation(.easeOut(duration: 0.3)) {
            var position = (stripScrollBox as? ScrollPosition) ?? ScrollPosition()
            position.scrollTo(x: target)
            stripScrollBox = position
        }
    }

    private func stripArrow(_ symbol: String, enabled: Bool, label: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.ink.opacity(enabled ? 0.85 : 0.25))
                .frame(width: 26, height: 44)
                .background(colors.surface, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }
        .hgPlainButton()
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func stripScrollView(choices: [SeasonChoice], initial: SeasonChoice,
                                 proxy: ScrollViewProxy) -> some View {
        let strip = ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(choices) { choice in
                    seasonButton(choice).id(choice.number)
                }
            }
        }
        .onAppear { proxy.scrollTo(initial.number, anchor: .center) }
        #if os(tvOS)
        strip
        #elseif true
        if #available(iOS 18, *) {
            strip
                .scrollPosition(stripScrollBinding)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, value in
                    stripOffset = value
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width } action: { _, value in
                    stripContentWidth = value
                }
                .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { _, value in
                    stripContainerWidth = value
                }
                // Mouse press-drag scrolls the strip on desktop; trackpad/shift-wheel
                // keep the native scroll. A drag past the threshold suppresses the
                // season tap on release.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { drag in
                            if stripDragStartOffset == nil { stripDragStartOffset = stripOffset }
                            let maxOffset = max(0, stripContentWidth - stripContainerWidth)
                            let target = min(max((stripDragStartOffset ?? 0) - drag.translation.width, 0), maxOffset)
                            var position = (stripScrollBox as? ScrollPosition) ?? ScrollPosition()
                            position.scrollTo(x: target)
                            stripScrollBox = position
                        }
                        .onEnded { _ in
                            stripDragStartOffset = nil
                            stripDragEndedAt = Date()
                        }
                )
        } else {
            strip
        }
        #endif
    }

    private func seasonButton(_ choice: SeasonChoice) -> some View {
        let current = choice.work == nil
        let browsing = (choice.work?.id ?? detail.drama.id) == browsingID
        let upcoming = choice.work?.upcoming == true
        let reserved = choice.work.map { account.authenticated ? account.isReserved($0.id) : localReservations.contains($0.id) } ?? false
        let action = reserved ? "取消预约" : (account.authenticated ? "预约" : "本机预约")
        return Button {
            guard Date().timeIntervalSince(stripDragEndedAt) > 0.3 else { return }
            error = nil
            guard let work = choice.work else {
                // Anchor season: browse back to it instantly, no reload, no playback change.
                selected = nil
                if !browsing { onBrowse(detail) }
                return
            }
            if !work.upcoming {
                if !browsing { selected = work.id }
            } else if account.authenticated {
                let owner = account.playbackToken
                reservationChange = reserved ? .cancel(work.drama, owner: owner) : .reserve(work, owner: owner)
            } else {
                reservationChange = reserved ? .removeLocal(work.drama) : .local(work)
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("第 \(choice.number) 季").font(.subheadline.weight(.semibold))
                        .foregroundStyle(current ? Color.white : colors.ink)
                    if let work = choice.work, upcoming {
                        Text(work.releaseText.isEmpty ? "待上线" : work.releaseText)
                            .font(.caption2).foregroundStyle(colors.muted)
                    }
                }
                if upcoming {
                    Text(action).font(.caption.weight(.semibold)).foregroundStyle(colors.accent)
                } else if let selected, choice.work?.id == selected {
                    ProgressView().controlSize(.small)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .frame(minHeight: 44)
            .background(current ? Color(hex: 0xC94426) : (browsing ? colors.soft : colors.surface),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(browsing && !current ? colors.accent : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .hgPlainButton()
        .disabled(upcoming && account.authenticated && account.busy)
        .accessibilityAddTraits(browsing ? .isSelected : [])
        .accessibilityLabel("第 \(choice.number) 季" + (current ? "，当前播放" : "") + (browsing && !current ? "，正在浏览" : ""))
        .accessibilityIdentifier("season.\(choice.number)")
    }
}
