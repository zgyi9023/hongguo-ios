import SwiftUI
import AVFoundation
import UIKit

struct PlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @ObservedObject private var model: AppModel
    @StateObject private var session: PlayerSession
    @ObservedObject private var sleepTimer: SleepTimerController
    @StateObject private var surface = PlayerSurface()
    @StateObject private var volumeController = SystemVolumeController()
    /// One sheet(item:) for all player panels instead of several .sheet modifiers on one view.
    private enum PlayerSheet: Identifiable { case episodes, danmaku, more, detail; var id: Self { self } }
    @State private var activeSheet: PlayerSheet?
    @State private var pendingSeason: SeasonPlayback?
    @State private var episodeSheetTitle: String?
    @State private var speedsVisible = false
    @State private var commentsVisible = false
    @State private var moreSubview: PlayerMoreSubview = .main
    /// 短剧详情 over the player; the episode waits paused underneath and goes on when the sheet closes.
    @State private var resumeAfterDetail = false
    // Page drag: the current picture follows the finger and the neighbouring episode number slides in.
    @State private var pageHeight: CGFloat = 1
    @State private var playerInsets = EdgeInsets()
    @State private var dragOffset: CGFloat = 0
    @State private var dragging = false
    @State private var sliding = false
    @State private var slideTarget: Int?
    @State private var slideCompletionTask: Task<Void, Never>?
    @State private var slideGeneration = 0
    /// 清屏: only the picture remains until a tap brings the controls back.
    @State private var cleanScreen = false
    /// 竖屏沉浸: hides top status bar in portrait (pinch-out to enter, pinch-in to exit); stays active across episode swipes.
    @State private var portraitImmersive: Bool
    @State private var landscape = false
    @State private var orientationBeforeTouchLock: UIInterfaceOrientationMask?
    @State private var loadingAllowedFor: PlayerLoadingPhase?
    /// Where the progress was when a hold-then-drag began; set while that drag moves the progress.
    @State private var seekDragStart: Double?
    /// Set when the episode changed under a hold-then-drag; the rest of that gesture moves nothing.
    @State private var seekDragAbandoned = false
    /// Active landscape brightness/volume HUD state.
    @State private var gestureHudKind: LandscapeGestureKind?
    @State private var gestureHudLevel: Double = 0
    @State private var verticalGestureActive = false
    @State private var verticalGestureStart: Double = 0
    @State private var gestureHudHideTask: Task<Void, Never>?
    @State private var openLevel: PlayerLevelControl?
    @State private var touchingLevel: PlayerLevelControl?
    @State private var initialFavorite: Bool?
    // Desktop (Mac Catalyst) player chrome state.
    @State private var desktopBelowOpen = ProcessInfo.processInfo.environment["HONGSANFANG_DEBUG_ACTION"] != "desktop-collapsed"
    @State private var desktopFullScreen = false
    @State private var desktopTab: DesktopTab = .episodes
    @State private var desktopControlsVisible = true
    @State private var desktopHideTask: Task<Void, Never>?
    @State private var desktopVolume: Double = 1
    @State private var desktopMuted = false
    @State private var desktopLastVolume: Double = 1
    @State private var desktopPopup: DesktopPopup? =
        ProcessInfo.processInfo.environment["HONGSANFANG_DEBUG_ACTION"] == "desktop-quality" ? .quality : nil
    enum DesktopTab: String, CaseIterable { case episodes = "选集", danmaku = "弹幕", comments = "评论" }
    @AppStorage("desktopMouseGestures") private var desktopMouseGestures = true
    @State private var desktopPanMode = 0 // 0 undecided, 1 seek, 2 episode
    @State private var desktopSeekFraction: CGFloat = 0
    @State private var desktopEpisodeHint: String?
    @State private var desktopPanEpisodeDirection = 0
    enum DesktopPopup { case speed, quality, ducking }
    private var touchLocked: Bool { orientationBeforeTouchLock != nil }
    /// Holding for 2× hides the same elements, for as long as the hold lasts.
    private var chromeHidden: Bool { touchLocked || cleanScreen || session.holding }
    private var playerPanelOpen: Bool { activeSheet != nil || speedsVisible || commentsVisible }
    private var usingLevelControl: Bool { openLevel != nil || touchingLevel != nil }
    private var showLevelControls: Bool {
        landscape && scenePhase == .active && !chromeHidden && !playerPanelOpen && !surface.pipActive && !surface.pipStarting
            && !session.scrubbing && !verticalGestureActive && !dragging && !sliding
    }
    private var canDragEpisode: Bool {
        scenePhase == .active && !touchLocked && !playerPanelOpen && !usingLevelControl && !surface.pipActive && !surface.pipStarting && !session.scrubbing
    }
    private var loadingPhase: PlayerLoadingPhase { PlayerLoadingPhase(ticket: session.playID, rendered: session.rendered) }
    private var showsLoading: Bool { (!session.switchedEpisode && !session.seamlessTransition) || loadingAllowedFor == loadingPhase }
    private var effectiveAspectMode: PlayerAspectMode {
        model.playerAspectMode.effective(commentsVisible: commentsVisible, pictureInPicture: surface.pipStarting || surface.pipActive)
    }
    /// Just under a picture wider than tall, as in the official app.
    private var fullScreenOffered: Bool {
        !landscape && !chromeHidden && session.rendered && session.error == nil && !dragging && !sliding && !surface.pipActive
            && session.videoSize.width > session.videoSize.height
    }

    private let requestID: UUID

    init(request: PlaybackRequest, model: AppModel) {
        requestID = request.id
        self.model = model
        let created = PlayerSession(request: request, app: model)
        _session = StateObject(wrappedValue: created)
        _sleepTimer = ObservedObject(wrappedValue: created.sleepTimer)
        _portraitImmersive = State(initialValue: model.portraitHideStatusBar)
    }

    var body: some View {
        Group {
            #if targetEnvironment(macCatalyst)
            desktopBody
            #else
            phoneBody
            #endif
        }
        .allowsHitTesting(!speedsVisible)
        .accessibilityHidden(speedsVisible)
        .overlay {
            PlaybackSpeedPopup(isPresented: $speedsVisible, style: model.speedPopupStyle, speed: model.speed,
                               preview: session.previewSpeed, cancelPreview: session.cancelSpeedPreview,
                               commit: session.setSpeed)
        }
        .preferredColorScheme(.dark)
            .hgStatusBarHidden(landscape || portraitImmersive)
            .persistentSystemOverlays(landscape && chromeHidden ? .hidden : .automatic)
            .sheet(item: $activeSheet, onDismiss: { startPendingSeason(); detailClosed() }) { sheet in
                switch sheet {
                case .episodes: episodeSheet
                case .danmaku: danmakuSheet
                case .more: moreSheet
                case .detail: detailSheet
                }
            }
            .task {
                session.setSceneActive(scenePhase == .active)
                surface.bind(session)
                surface.closedInBackground = {
                    if !model.backgroundPlayback { session.suspend() }
                }
                session.onSlide = { target in slide(to: target) }; session.start()
            }
            .onDisappear {
                gestureHudHideTask?.cancel()
                slideCompletionTask?.cancel()
                slideCompletionTask = nil
                volumeController.cleanup()
                session.stop()
                surface.unbind()
                orientationBeforeTouchLock = nil
                if model.playback == nil || model.playback?.id == requestID {
                    InterfaceOrientationLock.lock(InterfaceOrientationLock.free, rotate: false)
                }
            }
            .onChange(of: scenePhase) { phase in
                if phase != .active { speedsVisible = false }
                session.setSceneActive(phase == .active)
                if phase == .active {
                    surface.setVideoLayerAttached(true)
                    if !dragging && !sliding { session.releaseGesture() }
                    return
                }
                guard phase == .background, !surface.pipActive, !surface.pipStarting else { return }
                if model.backgroundPlayback {
                    // Keep audio playing in background by detaching the video layer while offscreen.
                    surface.setVideoLayerAttached(false)
                    return
                }
                if !model.automaticPictureInPicture {
                    session.suspend()
                    return
                }
                // Give AVKit time to start automatic PiP before pausing background playback.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    if UIApplication.shared.applicationState == .background, !surface.pipActive, !surface.pipStarting, !model.backgroundPlayback { session.suspend() }
                }
            }
            .onChange(of: landscape) { _ in
                speedsVisible = false
                dragCancelled()
                cleanScreen = false
                clearLandscapeGestureHud()
            }
            .onChange(of: canDragEpisode) { allowed in if !allowed { dragCancelled() } }
            .onChange(of: showLevelControls) { visible in
                guard !visible else { return }
                if touchingLevel == .volume { volumeController.endGesture() }
                openLevel = nil
                touchingLevel = nil
            }
            .onChange(of: touchLocked) { _ in cleanScreen = false; session.endHold(); clearLandscapeGestureHud() }
            .task(id: loadingPhase) { [phase = loadingPhase] in
                guard session.switchedEpisode || session.seamlessTransition else { return }
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { loadingAllowedFor = phase }
            }
            // An episode that changes mid-drag (autoplay at the end of a 2× hold, for example) ends that drag. The
            // gesture view's own cancellation can arrive during a view update, where its state change is dropped.
            .onChange(of: session.index) { _ in
                dragCancelled()
                if seekDragStart != nil { seekDragCancelled(); seekDragAbandoned = true }
            }
            // In full screen the controls step aside after a few seconds of playback.
            .task(id: autoHideKey) {
                guard landscape, !touchLocked, !cleanScreen, !voiceOver, !switchControl, session.isPlaying,
                      !session.scrubbing, !verticalGestureActive, !dragging, !sliding, !playerPanelOpen, !usingLevelControl else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { cleanScreen = true }
            }
            .onChange(of: activeSheet) { shown in if shown != nil { session.endHold(); clearLandscapeGestureHud() } }
            .onChange(of: speedsVisible) { shown in
                if shown { session.endHold(); clearLandscapeGestureHud() }
                else { session.cancelSpeedPreview() }
            }
            .onChange(of: surface.pipActive) { active in if active { clearLandscapeGestureHud() } }
            .onChange(of: session.app.preloadNext) { _ in session.preferencesChanged() }
            .onChange(of: session.app.autoNext) { _ in session.preferencesChanged() }
            .onChange(of: session.app.backgroundPlayback) { _ in session.preferencesChanged() }
            .onChange(of: account.message) { text in
                if let text, !text.isEmpty {
                    session.showNotice(text)
                    account.clearMessage()
                }
            }
            // Anything the viewer has to act on brings the controls back: an error, the end of the last episode, a pause they did not ask for.
            .onChange(of: session.error) { error in if error != nil { cleanScreen = false } }
            .onChange(of: session.endMessage) { message in if message != nil { cleanScreen = false } }
            .onChange(of: session.isPlaying) { playing in
                if !playing, !session.buffering, !session.preparing, session.rendered, !dragging, !sliding { cleanScreen = false }
            }
    }

    private var phoneBody: some View {
        GeometryReader { geometry in
            let layout = EpisodeCommentsLayout(in: geometry, visible: commentsVisible)
            playbackStage(in: geometry)
                .frame(width: layout.stage.width, height: layout.stage.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .bottomTrailing) {
                    if commentsVisible {
                        commentsPanel(side: layout.side)
                            .frame(width: layout.drawer.width, height: layout.drawer.height)
                            .transition(layout.transition)
                    }
                }
                .background {
                    // Keep the same layer centered in the area left by the drawer and keyboard.
                    GeometryReader { full in
                        let beside = commentsVisible && layout.side
                        let videoHeight = commentsVisible
                            ? min(full.size.height, layout.stage.height + geometry.safeAreaInsets.top) : full.size.height
                        pages(height: videoHeight)
                            .frame(width: beside ? layout.stage.width : full.size.width)
                            .padding(.leading, beside ? geometry.safeAreaInsets.leading : 0)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .onAppear { updatePlaybackBounds(full.size) }
                            .onChange(of: full.size, perform: updatePlaybackBounds)
                    }.background(.black).ignoresSafeArea().allowsHitTesting(false)
                }
                .onAppear { playerInsets = geometry.safeAreaInsets }
                .onChange(of: geometry.safeAreaInsets) { insets in playerInsets = insets }
        }
    }

    private func playbackStage(in geometry: GeometryProxy) -> some View {
        ZStack {
            SystemVolumeBridgeView(controller: volumeController)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if commentsVisible {
                Button(action: closeComments) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭评论")
                .accessibilityIdentifier("player.commentVideo")
            } else {
                playbackControls(in: geometry)
            }
        }.foregroundStyle(.white)
    }

    private func playbackControls(in geometry: GeometryProxy) -> some View {
        ZStack {
            VStack(spacing: 0) {
                // The insets keep touches near the controls from reaching the picture; with the controls gone the whole screen responds.
                Color.clear.frame(height: cleanScreen ? 0 : (geometry.size.height < 420 ? 58 : 64)).allowsHitTesting(false)
                videoGestures
                Color.clear.frame(height: cleanScreen ? 0 : (landscape ? 112 : 118)).allowsHitTesting(false)
            }.ignoresSafeArea(edges: cleanScreen ? .all : []).allowsHitTesting(!touchLocked).accessibilityHidden(touchLocked).zIndex(1)
            if let start = seekDragStart, session.duration > 0 {
                SeekDragBadge(target: session.previewPosition, duration: session.duration, delta: session.previewPosition - start)
                    .allowsHitTesting(false).transition(.opacity).zIndex(1.7)
            } else if !landscape, session.scrubbing, session.duration > 0 {
                HStack(spacing: 4) {
                    Text(timeLabel(session.previewPosition)).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                    Text("/ \(timeLabel(session.duration))").font(.subheadline.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 138)
                .allowsHitTesting(false).transition(.opacity).zIndex(1.7)
            } else if let hudKind = gestureHudKind, landscape, !touchLocked, !surface.pipActive, !usingLevelControl {
                PlayerGestureHud(kind: hudKind, level: gestureHudLevel)
                    .allowsHitTesting(false).transition(.opacity).zIndex(1.7)
            }
            // 长按加速：控制栏淡出后，顶部中央提示加速进行中；开始拖动时由 SeekDragBadge 接管。
            if session.holding {
                HoldSpeedBadge(speed: session.holdSpeed)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8)
                    .allowsHitTesting(false).transition(.opacity).zIndex(2.5)
            } else if let notice = session.qualityNotice {
                Text(notice).font(.caption.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.68), in: Capsule())
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 8)
                    .allowsHitTesting(false).transition(.opacity).zIndex(2.5)
                    .accessibilityIdentifier("player.qualityNotice")
            }
            if fullScreenOffered {
                GeometryReader { full in
                    let pictureHeight = min(full.size.height, full.size.width * session.videoSize.height / session.videoSize.width)
                    Button(action: enterFullScreen) {
                        Label("全屏观看", systemImage: "rotate.right").font(.footnote.weight(.medium))
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background(effectiveAspectMode != .fit ? Color.black.opacity(0.55) : Color.white.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityIdentifier("player.fullScreen")
                    .position(x: full.size.width / 2, y: (full.size.height + pictureHeight) / 2 + 30)
                }.ignoresSafeArea().zIndex(1.5).transition(.opacity)
            }
            LinearGradient(colors: [.black.opacity(0.52), .clear], startPoint: .top, endPoint: .bottom).frame(height: 128).frame(maxHeight: .infinity, alignment: .top).ignoresSafeArea().opacity(chromeHidden ? 0 : 1).allowsHitTesting(false)
            LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom).frame(height: landscape ? min(geometry.size.height * 0.45, 280) : 220).frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea().opacity(chromeHidden ? 0 : 1).allowsHitTesting(false)
            VStack(spacing: 0) {
                chrome { topBar }
                    .padding(.horizontal, landscape ? 20 : 14)
                    .padding(.top, 6)
                Spacer(minLength: 10)
                if dragging || sliding { EmptyView() }
                else if let error = session.error { errorPanel(error) }
                else if session.preparing {
                    if showsLoading { preparationPanel.allowsHitTesting(false) }
                }
                else if chromeHidden { EmptyView() }
                else if session.buffering || (!session.rendered && session.player != nil) {
                    if showsLoading { ProgressView().tint(.white).scaleEffect(1.4).allowsHitTesting(false) }
                }
                else if !session.isPlaying && session.player != nil {
                    Button(action: session.toggle) {
                        RoundedPlayIcon(size: 64)
                            .frame(width: 84, height: 84)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("继续播放").accessibilityIdentifier("player.resume")
                }
                Spacer(minLength: 10)
                if let end = session.endMessage { chrome { Text(end).font(.caption).foregroundStyle(.white.opacity(0.82)).padding(.bottom, 10) } }
                chrome {
                    if landscape {
                        landscapeBottomBar(compact: geometry.size.height < 420)
                            .padding(.horizontal, 20)
                    } else {
                        portraitBottomBar
                    }
                }
            }.zIndex(2)
                .allowsHitTesting(!sliding && !touchLocked).accessibilityHidden(touchLocked)
            if !surface.pipActive, touchLocked || (landscape && !chromeHidden && openLevel == nil) {
                PlayerTouchLock(locked: touchLocked, alwaysShow: voiceOver || switchControl, onToggle: toggleTouchLock)
                    .zIndex(3)
            }
            chrome { playerActions }
                .padding(.trailing, landscape && geometry.size.height < 312 ? 68 : 12)
                .padding(.bottom, landscape ? 96 : 114)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .opacity(openLevel == .volume ? 0 : 1)
                .allowsHitTesting(!sliding && !touchLocked && openLevel == nil)
                .accessibilityHidden(touchLocked || openLevel != nil)
                .zIndex(2.2)
            if showLevelControls {
                levelControls(in: geometry.size).zIndex(4)
            }
        }
        .animation(.easeOut(duration: 0.18), value: chromeHidden)
    }

    private func levelControls(in size: CGSize) -> some View {
        // Keep the buttons above the lock and action rail, with room for the slider above the seek bar.
        let top = max(58, min(size.height / 2 - 80, size.height - 255))
        let height = min(164, max(104, size.height - top - 96))
        return ZStack(alignment: .top) {
            if openLevel != nil {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { if touchingLevel == nil { openLevel = nil } }
                    .accessibilityHidden(true)
            }
            HStack(spacing: 0) {
                PlayerLevelButton(kind: .brightness, volume: volumeController, height: height,
                                  selection: $openLevel, touching: $touchingLevel)
                Spacer(minLength: 0)
                PlayerLevelButton(kind: .volume, volume: volumeController, height: height,
                                  selection: $openLevel, touching: $touchingLevel)
            }
            .padding(.horizontal, 12)
            .padding(.top, top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityAction(.escape) { openLevel = nil }
    }

    private func updatePlaybackBounds(_ size: CGSize) {
        pageHeight = max(size.height, 1)
        landscape = size.width > size.height
    }

    private var videoGestures: some View {
        VideoGestureView(
            enabled: !touchLocked && !sliding && !playerPanelOpen && !usingLevelControl && (!session.scrubbing || seekDragStart != nil),
            landscape: landscape,
            canSeek: session.player != nil && session.rendered && session.duration > 0 && session.error == nil,
            gestureSettings: model.playerGestures,
            tap: videoTapped,
            doubleTap: videoDoubleTapped,
            holdBegan: { seekDragAbandoned = false; session.beginHold() },
            holdEnded: session.endHold,
            dragChanged: dragChanged,
            dragEnded: dragEnded,
            dragCancelled: dragCancelled,
            seekBegan: { seekDragAbandoned = false; seekDragChanged(0) },
            seekChanged: seekDragChanged,
            seekEnded: seekDragEnded,
            seekCancelled: seekDragCancelled,
            portraitEpisodeDirection: { direction in
                guard !landscape, !touchLocked, !surface.pipActive else { return }
                if direction > 0 { session.next() } else if direction < 0 { session.previous() }
            },
            landscapeVerticalBegan: landscapeVerticalBegan,
            landscapeVerticalChanged: landscapeVerticalChanged,
            landscapeVerticalEnded: landscapeVerticalEnded,
            landscapeVerticalCancelled: landscapeVerticalCancelled,
            pinched: { expand in
                guard !landscape else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expand {
                        let entering = !portraitImmersive || !cleanScreen
                        portraitImmersive = true
                        cleanScreen = true
                        if entering { session.showNotice("已进入竖屏沉浸，双指捏合退出") }
                    } else {
                        let wasImmersive = portraitImmersive
                        portraitImmersive = false
                        cleanScreen = false
                        if wasImmersive { session.showNotice("已退出竖屏沉浸") }
                    }
                }
            }
        )
        .accessibilityElement().accessibilityLabel("视频画面").accessibilityHint(videoGestureHint).accessibilityAddTraits(.isButton)
        .accessibilityAction { session.toggle() }
        .accessibilityAction(named: cleanScreen ? "退出清屏" : "清屏播放") { cleanScreen.toggle() }
        .accessibilityAction(named: "下一集") { session.next() }
        .accessibilityAction(named: "上一集") { session.previous() }
    }

    /// A tap toggles controls and a double tap anywhere pauses or resumes.
    private func videoTapped(at fraction: CGFloat) { cleanScreen.toggle() }

    private func videoDoubleTapped(at fraction: CGFloat) { if session.player != nil { session.toggle() } }

    // Hold until 2×, then drag sideways to move the progress: the 2× ends, the time shows in the middle and the jump
    // happens on release. Direct landscape seeks share the same preview and commit on release.
    private func seekDragChanged(_ fraction: CGFloat) {
        guard !seekDragAbandoned else { return }
        if seekDragStart == nil {
            let start = session.position
            guard session.beginDragSeek() else { return }
            seekDragStart = start
        }
        guard let start = seekDragStart else { return }
        session.previewPosition = PlayerSession.dragSeekTarget(start: start, duration: session.duration, fraction: Double(fraction))
    }

    private func seekDragEnded(_ fraction: CGFloat) {
        seekDragAbandoned = false
        guard let start = seekDragStart else { return }
        session.previewPosition = PlayerSession.dragSeekTarget(start: start, duration: session.duration, fraction: Double(fraction))
        seekDragStart = nil
        session.endDragSeek(from: start, commit: true)
    }

    private func seekDragCancelled() {
        if seekDragStart == nil, seekDragAbandoned { seekDragAbandoned = false }
        guard let start = seekDragStart else { return }
        seekDragStart = nil
        session.endDragSeek(from: start, commit: false)
    }

    private func landscapeVerticalBegan(_ kind: LandscapeGestureKind) {
        guard landscape, !touchLocked, !surface.pipActive, seekDragStart == nil, !session.holding else { return }
        gestureHudHideTask?.cancel()
        gestureHudHideTask = nil
        let start: Double
        switch kind {
        case .brightness:
            start = SystemBrightnessController.currentLevel()
        case .volume:
            volumeController.beginGesture()
            start = volumeController.currentLevel()
        case .horizontalSeek, .switchEpisode:
            return
        }
        verticalGestureStart = start
        verticalGestureActive = true
        gestureHudKind = kind
        gestureHudLevel = start
    }

    private func landscapeVerticalChanged(_ kind: LandscapeGestureKind, _ totalDy: CGFloat) {
        guard verticalGestureActive, landscape, !touchLocked else { return }
        let next = PlayerGestureRules.adjustedVerticalLevel(
            startLevel: verticalGestureStart,
            totalDy: Double(totalDy),
            containerHeight: Double(max(pageHeight, 1)),
            maxSpan: 360
        )
        let applied: Double
        switch kind {
        case .brightness:
            applied = SystemBrightnessController.setLevel(next)
        case .volume:
            applied = volumeController.setLevel(next)
        case .horizontalSeek, .switchEpisode:
            return
        }
        gestureHudKind = kind
        gestureHudLevel = applied
    }

    private func landscapeVerticalEnded() {
        guard verticalGestureActive else { return }
        let wasVolume = gestureHudKind == .volume
        verticalGestureActive = false
        if wasVolume { volumeController.endGesture() }
        scheduleGestureHudHide()
    }

    private func landscapeVerticalCancelled() {
        let wasVolume = gestureHudKind == .volume
        verticalGestureActive = false
        if wasVolume { volumeController.endGesture() }
        scheduleGestureHudHide()
    }

    private func scheduleGestureHudHide() {
        gestureHudHideTask?.cancel()
        gestureHudHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, !verticalGestureActive else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                gestureHudKind = nil
            }
        }
    }

    private func clearLandscapeGestureHud() {
        gestureHudHideTask?.cancel()
        gestureHudHideTask = nil
        if gestureHudKind == .volume { volumeController.endGesture() }
        verticalGestureActive = false
        gestureHudKind = nil
    }

    private func openDetail() {
        resumeAfterDetail = session.isPlaying
        if session.isPlaying { session.pause() }
        activeSheet = .detail
    }

    private func detailClosed() {
        // Playing an episode from the detail page replaces this player, so nothing resumes behind the new one.
        if resumeAfterDetail, !session.isPlaying, session.app.playback?.id == requestID { session.toggle() }
        resumeAfterDetail = false
    }

    private func openComments() {
        guard !dragging, !sliding, !playerPanelOpen else { return }
        session.endHold()
        clearLandscapeGestureHud()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            commentsVisible = true
        }
    }

    private func closeComments() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            commentsVisible = false
        }
    }

    private var videoGestureHint: String {
        let action = session.isPlaying ? "暂停" : "继续播放"
        return "双击" + action + "，可通过辅助功能操作切换上一集或下一集"
    }

    private var autoHideKey: String { "\(landscape)-\(cleanScreen)-\(session.isPlaying)-\(session.scrubbing)-\(verticalGestureActive)-\(dragging || sliding)-\(playerPanelOpen)-\(usingLevelControl)-\(touchLocked)-\(voiceOver || switchControl)" }

    private func toggleTouchLock() {
        let current = InterfaceOrientationLock.mask
        let target: UIInterfaceOrientationMask
        if let previous = orientationBeforeTouchLock {
            orientationBeforeTouchLock = nil
            target = previous
        } else {
            orientationBeforeTouchLock = current
            target = .landscape
        }
        if target != current {
            InterfaceOrientationLock.lock(target, rotate: false)
        }
    }

    /// 全屏观看 holds landscape; leaving it holds portrait until the player closes, even with the phone held sideways.
    private func enterFullScreen() { InterfaceOrientationLock.lock(.landscape, rotate: true) }
    private var manuallyFullScreen: Bool { landscape && (orientationBeforeTouchLock ?? InterfaceOrientationLock.mask) == .landscape }
    private func exitFullScreen() { InterfaceOrientationLock.lock(.portrait, rotate: true) }

    /// Controls fade out with the screen and stop taking touches and VoiceOver focus.
    private func chrome(@ViewBuilder content: () -> some View) -> some View {
        content().opacity(chromeHidden ? 0 : 1).allowsHitTesting(!chromeHidden).accessibilityHidden(chromeHidden)
    }

    // MARK: Episode paging

    /// The episode whose page fills most of the screen, so labels change half-way through a drag like a pager.
    private var visibleEpisode: Episode {
        let episodes = session.detail.episodes
        if dragOffset <= -pageHeight / 2 { return episodes[min(slideTarget ?? session.index + 1, episodes.count - 1)] }
        if dragOffset >= pageHeight / 2 { return episodes[max(slideTarget ?? session.index - 1, 0)] }
        return session.episode
    }

    private func pages(height: CGFloat) -> some View {
        let count = session.detail.episodes.count
        let above = slideTarget.flatMap { $0 < session.index ? $0 : nil } ?? session.index - 1
        let below = slideTarget.flatMap { $0 > session.index ? $0 : nil } ?? session.index + 1
        return ZStack {
            if above >= 0 { neighbourPage(above).offset(y: dragOffset - height) }
            currentPage(height: height).offset(y: dragOffset)
            if below < count { neighbourPage(below).offset(y: dragOffset + height) }
        }.frame(maxWidth: .infinity).frame(height: height).clipped()
    }

    private func currentPage(height: CGFloat) -> some View {
        ZStack {
            Color.black
            PlayerSurfaceView(surface: surface, aspectMode: effectiveAspectMode,
                              sharpenAmount: model.sharpenAmount, videoSize: session.videoSize)
            if effectiveAspectMode == .fit, !landscape, !commentsVisible, !surface.pipActive, !surface.pipStarting,
               scenePhase == .active, session.rendered, session.error == nil,
               session.videoSize.height > session.videoSize.width,
               let player = session.player, let item = player.currentItem {
                PortraitVideoBackdrop(player: player, item: item, videoSize: session.videoSize,
                                      pausedAt: session.isPlaying ? nil : session.position)
                    .id(ObjectIdentifier(item))
            }
            // 弹幕在画面之上、手势层之下：开关和设置都不影响单击、双击与长按手势。
            // 带子从顶部开始（竖屏让出顶栏和底部控制，横屏保留窄顶距），底部信息区不受影响。
            if model.danmaku.enabled, !surface.pipActive, session.duration > 0 {
                GeometryReader { stage in
                    // Clip danmaku to the picture itself: on a wide desktop window the
                    // portrait video is centered, and text over the black bars read as noise.
                    let aspect = session.videoSize.width > 0 && session.videoSize.height > 0
                        ? session.videoSize.width / session.videoSize.height : 0
                    let pictureWidth = effectiveAspectMode == .fit && aspect > 0
                        ? min(stage.size.width, height * aspect) : stage.size.width
                    let pictureHeight = effectiveAspectMode == .fit && aspect > 0
                        ? min(height, stage.size.width / aspect) : height
                    let headerPad: CGFloat = landscape ? 5 : max(80, playerInsets.top + 48)
                    let footerPad: CGFloat = landscape || commentsVisible ? 0 : max(116, playerInsets.bottom + 98)
                    let usableHeight = max(0, pictureHeight - headerPad - footerPad)
                    let area = DanmakuPrefs.area(model.danmaku.area)
                    let band = area == DanmakuPrefs.areaFull
                        ? usableHeight
                        : usableHeight * CGFloat(DanmakuPrefs.coverageFraction(model.danmaku.coverage))
                    let slack = CGFloat(24 * DanmakuPrefs.fontScale(model.danmaku.font)) * 0.8
                    if band > 0 {
                        DanmakuOverlay(seriesID: session.detail.drama.id, episodeID: session.episode.id,
                            durationSeconds: session.duration, player: session.player,
                            settings: model.danmaku, bandHeight: band, videoHeight: pictureHeight)
                            .frame(width: pictureWidth)
                            .frame(height: min(band + slack, usableHeight))
                            .padding(.top, area == DanmakuPrefs.areaBottom ? 0 : headerPad)
                            .padding(.bottom, area == DanmakuPrefs.areaBottom ? footerPad : 0)
                            .frame(width: stage.size.width, height: height,
                                   alignment: area == DanmakuPrefs.areaBottom ? .bottom : .top)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
            }
            // Fade the picture in once its first frame is on screen; keep the last frame visible during seamless transitions.
            Color.black.opacity((session.rendered || session.seamlessTransition) ? 0 : 1)
                .animation(session.rendered ? Animation.easeOut(duration: 0.24) : nil, value: session.rendered)
            if !session.rendered && !session.seamlessTransition && (dragging || sliding) { EpisodePlaceholder(number: session.episode.index, title: session.detail.drama.title) }
            if surface.pipActive {
                VStack(spacing: 10) { Image(systemName: "pip").font(.system(size: 34)); Text("正在小窗播放").font(.subheadline) }.foregroundStyle(.white.opacity(0.6))
            }
        }
    }

    private func neighbourPage(_ index: Int) -> some View {
        #if targetEnvironment(macCatalyst)
        // The incoming episode slides in as its cover; the first frame replaces it
        // in place, so only one video ever decodes during the animation.
        ZStack {
            Color.black
            if let url = URL(string: session.detail.drama.coverURL), !session.detail.drama.coverURL.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFit()
                    }
                }
            }
            EpisodePlaceholder(number: session.detail.episodes[index].index, title: session.detail.drama.title)
        }
        #else
        ZStack { Color.black; EpisodePlaceholder(number: session.detail.episodes[index].index, title: session.detail.drama.title) }
        #endif
    }

    private func dragChanged(_ translation: CGFloat, _ inLandscape: Bool) {
        guard inLandscape == landscape, !sliding, canDragEpisode else { return }
        if !dragging { dragging = true; session.holdForGesture() }
        let atFirst = session.index == 0 && translation > 0
        let atLast = session.index + 1 >= session.detail.episodes.count && translation < 0
        dragOffset = atFirst || atLast ? translation * 0.28 : translation
    }

    private func dragEnded(_ dx: CGFloat, _ dy: CGFloat, _ velocity: CGFloat, _ inLandscape: Bool) {
        guard dragging else { return }
        guard inLandscape == landscape, canDragEpisode else { dragCancelled(); return }
        let direction = inLandscape
            ? PlayerGestureRules.episodeDirection(translation: dy, velocity: velocity, height: pageHeight)
            : PlayerGestureRules.portraitEpisodeDirection(dx: dx, dy: dy, velocity: velocity, height: pageHeight)
        let target = session.index + direction
        if direction != 0, session.detail.episodes.indices.contains(target) {
            dragging = false
            commitSlide(to: target)
            return
        }
        dragCancelled()
        if direction == 1 { session.next() } else if direction == -1 { session.previous() }
    }

    private func dragCancelled() {
        guard dragging else { return }
        dragging = false
        withAnimation(.spring(response: 0.3, dampingFraction: 0.9)) { dragOffset = 0 }
        if scenePhase == .active || surface.pipActive || model.backgroundPlayback { session.releaseGesture() }
    }

    /// Programmatic changes slide in portrait and switch in place in landscape, comments, and PiP.
    private func slide(to target: Int) {
        guard !dragging, target != session.index, session.detail.episodes.indices.contains(target) else { return }
        #if targetEnvironment(macCatalyst)
        // Desktop episode switch slides the picture (next: up, previous: down; grid
        // jumps follow the same direction rule). Rapid switches interrupt the running
        // animation and land on the last target instead of queueing.
        if reduceMotion || surface.pipActive {
            slideGeneration += 1
            slideCompletionTask?.cancel()
            sliding = false; slideTarget = nil; dragOffset = 0
            session.load(index: target, startAt: 0)
            return
        }
        if sliding {
            slideGeneration += 1
            slideCompletionTask?.cancel()
            finishSlide(to: target)
            return
        }
        session.holdForGesture()
        commitSlide(to: target)
        return
        #else
        guard !sliding else { return }
        // Keep playback in the same region while comments are open or the video is in full screen or PiP.
        if landscape || surface.pipActive || commentsVisible { session.load(index: target, startAt: 0); return }
        session.holdForGesture()
        commitSlide(to: target)
        #endif
    }

    private func commitSlide(to target: Int) {
        let destination = target > session.index ? -pageHeight : pageHeight
        let duration = 0.32
        let animation = Animation.easeInOut(duration: duration)
        sliding = true
        slideTarget = target
        slideGeneration += 1
        let generation = slideGeneration
        if #available(iOS 17, *) {
            withAnimation(animation) { dragOffset = destination } completion: {
                guard generation == slideGeneration else { return }
                finishSlide(to: target)
            }
        } else {
            withAnimation(animation) { dragOffset = destination }
            // The animation completion overload starts with iOS 17. Keep the same slide duration on iOS 16.
            slideCompletionTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, generation == slideGeneration else { return }
                slideCompletionTask = nil
                finishSlide(to: target)
            }
        }
    }

    private func finishSlide(to target: Int) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            session.load(index: target, startAt: 0)
            dragOffset = 0
            slideTarget = nil
            sliding = false
        }
        if (scenePhase != .active || UIApplication.shared.applicationState == .background) && !model.backgroundPlayback {
            session.suspend()
        }
    }

    @ViewBuilder
    private var topBar: some View {
        if landscape {
            landscapeTopBar
        } else {
            portraitTopBar
        }
    }

    private var portraitTopBar: some View {
        HStack(spacing: 6) {
            Button { session.stop(); dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.headline.weight(.semibold)).frame(width: 36, height: 36)
                    .playerCapsule().frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("关闭播放器")

            Button(action: openDetail) {
                HStack(spacing: 5) {
                    Text(session.detail.drama.title).font(.headline).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                }
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(session.detail.drama.title)，第 \(visibleEpisode.index) 集")
            .accessibilityHint("打开短剧详情")
            .accessibilityIdentifier("player.dramaTitle")

            if let sleepBadge = sleepTimer.badgeText {
                Button {
                    moreSubview = .timer
                    activeSheet = .more
                } label: {
                    Label(sleepBadge, systemImage: "moon.zzz.fill")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color(hex: 0xF08058))
                        .padding(.horizontal, 9).frame(height: 34)
                        .playerCapsule().frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("定时关闭，\(sleepBadge)")
                .accessibilityIdentifier("player.sleepTimerBadge")
            }

            Button {
                moreSubview = .main
                activeSheet = .more
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .playerCapsule()
                    .overlay(alignment: .topTrailing) {
                        if model.backgroundPlayback {
                            Circle().fill(Color(hex: 0xF08058)).frame(width: 8, height: 8)
                                .accessibilityIdentifier("player.backgroundBadge")
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多设置")
            .accessibilityValue(model.backgroundPlayback ? "后台播放已开启" : "")
            .accessibilityIdentifier("player.more")
        }
        .buttonStyle(.plain)
    }

    private var landscapeTopBar: some View {
        HStack(alignment: .center, spacing: 13) {
            Button { if manuallyFullScreen { exitFullScreen() } else { session.stop(); dismiss() } } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 40, height: 44).background(.black.opacity(0.18), in: Circle()) }.accessibilityLabel(manuallyFullScreen ? "退出全屏" : "关闭播放器")
            Button(action: openDetail) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 3) { Text(session.detail.drama.title).font(.subheadline.weight(.semibold)).lineLimit(1); Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.white.opacity(0.6)) }
                    Text("第 \(visibleEpisode.index) 集 / \(session.detail.episodeCountLabel())").font(.caption).foregroundStyle(.white.opacity(0.7))
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.accessibilityLabel("\(session.detail.drama.title)，第 \(visibleEpisode.index) 集").accessibilityHint("打开短剧详情").accessibilityIdentifier("player.dramaTitle")
            PlayerSystemStatusView()
            landscapeQuality
            if surface.pipPossible {
                Button { if surface.pipActive { surface.stopPictureInPicture() } else { surface.startPictureInPicture() } } label: { Image(systemName: surface.pipActive ? "pip.exit" : "pip.enter").font(.title3).frame(width: 40, height: 44) }.accessibilityLabel(surface.pipActive ? "退出小窗" : "小窗播放").accessibilityIdentifier("player.pip")
            }
            Button {
                moreSubview = .main
                activeSheet = .more
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("更多设置")
            .accessibilityIdentifier("player.more")
        }.buttonStyle(.plain)
    }

    private var landscapeQuality: some View {
        let label = Text(session.qualityLabel)
            .font(.footnote.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 10).frame(minHeight: 32)
            .background(.black.opacity(0.24), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        return Group {
            if session.offlineOnly {
                label
            } else {
                Menu {
                    if session.downloadedDefinition != nil {
                        Section("切换到在线播放") {
                            ForEach(PlaybackQuality.options, id: \.self) { quality in
                                Button(PlaybackQuality.label(quality)) { session.setQuality(quality) }
                            }
                        }
                    } else {
                        Picker("清晰度", selection: Binding(get: { model.playbackQuality }, set: { session.setQuality($0) })) {
                            ForEach(PlaybackQuality.options, id: \.self) { quality in
                                Text(PlaybackQuality.label(quality)).tag(quality)
                            }
                        }
                    }
                } label: { label }
            }
        }
        .accessibilityLabel("清晰度")
        .accessibilityValue(session.qualityLabel)
        .accessibilityIdentifier("player.quality")
    }

    private var playerActions: some View {
        let favorited = model.isFavorite(session.detail.drama)
        let favoriteBusy = model.isFavoriteBusy(session.detail.drama)
        let initial = initialFavorite ?? favorited
        let favoriteDelta: Int64 = (favorited && !initial) ? 1 : ((!favorited && initial) ? -1 : 0)
        let baseFavorites = session.detail.favorites
        let displayFavorites = baseFavorites > 0 ? max(0, baseFavorites + favoriteDelta) : 0
        let favoriteText = SeriesMetricFormat.railCount(displayFavorites, fallback: favorited ? "已收藏" : "收藏")
        let currentEpisodeCommentCount = session.detail.episodes.indices.contains(session.index)
            ? session.detail.episodes[session.index].commentCount
            : 0
        let commentText = SeriesMetricFormat.railCount(currentEpisodeCommentCount, fallback: "评论")
        return VStack(spacing: 7) {
            Button { model.toggleFavorite(session.detail.drama) } label: {
                VStack(spacing: 3) {
                    if favoriteBusy {
                        ProgressView().tint(.white).frame(height: 28)
                    } else {
                        Image(systemName: favorited ? "star.fill" : "star")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(favorited ? .yellow : .white)
                            .frame(height: 28)
                    }
                    Text(favoriteText)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }.frame(minHeight: 48).frame(width: 52).contentShape(Rectangle())
            }
            .disabled(favoriteBusy)
            .accessibilityLabel(favorited ? "取消收藏" : "收藏")
            .accessibilityIdentifier("player.favorite")

            Button(action: openComments) {
                VStack(spacing: 3) {
                    Image(systemName: "bubble.left").font(.system(size: 24, weight: .semibold)).frame(height: 28)
                    Text(commentText)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }.frame(minHeight: 48).frame(width: 52).contentShape(Rectangle())
            }
            .accessibilityLabel("本集评论")
            .accessibilityIdentifier("player.episodeComments")
        }
        .shadow(color: .black.opacity(0.65), radius: 4, y: 1)
        .buttonStyle(.plain)
        .onAppear { initialFavorite = model.isFavorite(session.detail.drama) }
        .onChange(of: session.detail.drama.id) { _ in initialFavorite = model.isFavorite(session.detail.drama) }
    }

    private var preparationPanel: some View {
        VStack(spacing: 15) { ProgressView().tint(.white).scaleEffect(1.2); Text(session.stage).font(.subheadline); Text("正在准备首帧，无需等待整集下载").font(.caption2).foregroundStyle(.white.opacity(0.5)) }.padding(25).background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 20))
    }

    private func errorPanel(_ message: String) -> some View {
        VStack(spacing: 16) { Image(systemName: "exclamationmark.circle").font(.largeTitle); Text(message).font(.subheadline).multilineTextAlignment(.center).lineLimit(5); HStack(spacing: 15) { Button("重试", action: session.retry).buttonStyle(.borderedProminent).tint(Color(hex: 0xC94426)); Button("选择其他集") {
                #if targetEnvironment(macCatalyst)
                desktopTab = .episodes
                withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen = true }
                #else
                activeSheet = .episodes
                #endif
            }.buttonStyle(.bordered) } }.padding(25).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
    }

    private var portraitBottomBar: some View {
        let detail = session.detail
        let count = detail.serializing == true ? detail.latestEpisodeIndex : max(detail.latestEpisodeIndex, detail.episodes.count)
        let current = visibleEpisode.index
        let enabled = model.danmaku.enabled
        let accent = Color(hex: 0xF08058)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { activeSheet = .episodes } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            Image(systemName: "list.bullet.rectangle.fill").foregroundStyle(accent)
                            Text("选集").fontWeight(.semibold)
                            Text("\(current) / \(count)").foregroundStyle(.white.opacity(0.85))
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.up").font(.caption.weight(.semibold))
                        }
                        Text("选集 \(current) / \(count)")
                        Text("选集 \(current)").minimumScaleFactor(0.75)
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 13)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .playerCapsule().contentShape(Capsule())
                }
                .accessibilityLabel("选集，第 \(current) 集，\(detail.episodeCountLabel())")
                .accessibilityIdentifier("player.episodes")

                HStack(spacing: 0) {
                    Button {
                        var next = model.danmaku
                        next.enabled.toggle()
                        session.app.setDanmaku(next)
                    } label: {
                        DanmakuGlyph(enabled: enabled, tint: enabled ? accent : .white)
                            .frame(width: 24, height: 24)
                            .frame(width: 56, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(enabled ? "关闭弹幕" : "开启弹幕")
                    .accessibilityIdentifier("player.danmaku")

                    Rectangle().fill(.white.opacity(0.24)).frame(width: 1, height: 18)
                    Button { speedsVisible = true } label: {
                        Text(PlaybackSpeed.label(model.speed))
                            .fontWeight(.semibold).monospacedDigit()
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(minWidth: 58, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("播放倍速")
                    .accessibilityValue(PlaybackSpeed.label(model.speed))
                    .accessibilityIdentifier("player.speed")
                }
                .fixedSize(horizontal: true, vertical: false)
                .playerCapsule()
            }
            .buttonStyle(.plain)
            .font(.subheadline)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            ThinPortraitSeekBar(
                value: session.scrubbing ? session.previewPosition : session.position,
                duration: session.duration,
                enabled: session.duration > 0 && session.error == nil,
                onScrubChanged: { next in
                    if !session.scrubbing { session.setSeeking(true) }
                    session.previewPosition = next
                },
                onScrubEnded: { next in
                    session.previewPosition = next
                    if session.scrubbing { session.setSeeking(false) }
                }
            )
        }
        .padding(.horizontal, 16)
    }

    private func landscapeBottomBar(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 13) {
            HStack(spacing: 10) {
                Text(timeLabel(session.scrubbing ? session.previewPosition : session.position)).font(.caption.monospacedDigit()).frame(minWidth: 36)
                #if os(tvOS)
                ProgressView(value: session.duration > 0 ? min(max((session.scrubbing ? session.previewPosition : session.position) / session.duration, 0), 1) : 0)
                    .tint(Color(hex: 0xF08058)).accessibilityLabel("播放进度")
                #else
                Slider(value: Binding(get: { session.scrubbing ? session.previewPosition : session.position }, set: { session.previewPosition = $0 }), in: 0...max(session.duration, 1), onEditingChanged: session.setSeeking).tint(Color(hex: 0xF08058)).disabled(session.duration <= 0).accessibilityLabel("播放进度")
                #endif
                Text(timeLabel(session.duration)).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6)).frame(minWidth: 36)
            }
            HStack(spacing: 8) {
                Button(action: session.previous) { Image(systemName: "backward.end.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.index == 0).accessibilityLabel("上一集")
                Button(action: session.toggle) { Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.player == nil).accessibilityLabel(session.isPlaying ? "暂停" : "播放")
                Button(action: session.next) { Image(systemName: "forward.end.fill").frame(width: 38, height: 44).contentShape(Rectangle()) }.disabled(session.index + 1 >= session.detail.episodes.count).accessibilityLabel("下一集")
                Spacer(minLength: 0)
                DanmakuControl(enabled: model.danmaku.enabled,
                    onToggle: { var next = model.danmaku; next.enabled.toggle(); session.app.setDanmaku(next) },
                    onSettings: { activeSheet = .danmaku })
                Button { speedsVisible = true } label: { Text(PlaybackSpeed.label(model.speed)).font(.subheadline.weight(.semibold)).frame(minWidth: 52, minHeight: 44).contentShape(Rectangle()) }.accessibilityLabel("播放倍速").accessibilityValue(PlaybackSpeed.label(model.speed)).accessibilityIdentifier("player.speed")
                Button { activeSheet = .episodes } label: { Label("选集", systemImage: "square.grid.2x2").font(.subheadline.weight(.semibold)).frame(minHeight: 44).contentShape(Rectangle()) }.accessibilityIdentifier("player.episodes")
                Button(action: exitFullScreen) { Image(systemName: "arrow.down.right.and.arrow.up.left").frame(width: 40, height: 44).contentShape(Rectangle()) }.accessibilityLabel("退出全屏").accessibilityIdentifier("player.exitFullScreen")
            }.buttonStyle(.plain)
        }
    }

    private func startPendingSeason() {
        guard let pendingSeason else { return }
        self.pendingSeason = nil
        guard model.playback?.id == requestID, pendingSeason.owner == account.playbackToken,
              !session.offlineOnly, !surface.pipActive, !surface.pipStarting else { return }
        // Save this season against its own drama before looking up the new season's progress.
        session.stop()
        model.play(pendingSeason.detail, index: pendingSeason.index)
    }

    private var episodeSheet: some View {
        NavigationStack {
            EpisodeSelectionGrid(model: model, detail: session.detail, selected: session.index,
                                 inPlayer: true, offlineOnly: session.offlineOnly, selectSeasonEpisode: { detail, index in
                pendingSeason = SeasonPlayback(detail: detail, index: index, owner: account.playbackToken)
                activeSheet = nil
            }, shownCountLabel: { episodeSheetTitle = $0 }) { index in
                activeSheet = nil
                if index != session.index { session.go(to: index) }
                else if session.error != nil { session.retry() }
            }
            .navigationTitle(episodeSheetTitle ?? session.detail.episodeCountLabel("全部"))
            .hgInlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { activeSheet = nil } } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }

    private func commentsPanel(side: Bool) -> some View {
        let episode = session.episode
        return EpisodeCommentsPanel(seriesID: session.detail.drama.id, episodeID: episode.id,
                                    episodeNumber: episode.index, side: side, onClose: closeComments)
            .id(episode.id)
            .environmentObject(model)
            .environmentObject(library)
    }

    /// The same page the library and home open, themed like them rather than like the dark player.
    private var detailSheet: some View {
        NavigationStack {
            DetailView(drama: session.detail.drama)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { activeSheet = nil } } }
        }.environment(\.colorScheme, session.app.isDark ? .dark : .light).preferredColorScheme(session.app.isDark ? .dark : .light)
        .presentationDragIndicator(.visible)
    }

    private var moreSheet: some View {
        PlayerMoreSheet(
            model: model,
            session: session,
            sleepTimer: sleepTimer,
            pipPossible: surface.pipPossible,
            pipActive: surface.pipActive,
            portraitImmersive: !landscape && portraitImmersive,
            isPortrait: !landscape,
            subview: $moreSubview,
            onTogglePiP: {
                if surface.pipActive { surface.stopPictureInPicture() }
                else { surface.startPictureInPicture() }
            },
            onCleanScreen: {
                if landscape {
                    cleanScreen = true
                } else {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if portraitImmersive {
                            portraitImmersive = false
                            cleanScreen = false
                            session.showNotice("已退出竖屏沉浸")
                        } else {
                            portraitImmersive = true
                            cleanScreen = true
                            session.showNotice("已进入竖屏沉浸，双指捏合退出")
                        }
                    }
                }
            },
            onDismiss: { activeSheet = nil }
        )
        .presentationDetents([.height(moreSubview == .main || moreSubview == .timer ? 500 : 410), .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private var danmakuSheet: some View {
        NavigationStack { DanmakuSettingsPanel(model: session.app)
            .navigationTitle("弹幕设置").hgInlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { activeSheet = nil } } }
        }.presentationDetents([.height(415), .large]).presentationDragIndicator(.visible).preferredColorScheme(.dark)
    }
}

private struct SeasonPlayback {
    let detail: DramaDetail
    let index: Int
    let owner: UUID
}

/// Both library channels can open a picker without starting the player or touching watch progress.
struct LibraryEpisodeSheet: View {
    let drama: Drama
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var account = AccountService.shared
    @State private var detail: DramaDetail?
    @State private var error: String?
    @State private var attempt = 0
    @State private var pendingIndex: Int?
    @State private var pendingSeason: SeasonPlayback?
    @State private var sheetTitle: String?

    var body: some View {
        NavigationStack {
            Group {
                if let detail {
                    let selected = model.visibleHistory.first { $0.id == drama.id }?.resumeIndex(in: detail.episodes) ?? 0
                    EpisodeSelectionGrid(model: model, detail: detail, selected: selected, inPlayer: false, selectSeasonEpisode: { season, index in
                        pendingSeason = SeasonPlayback(detail: season, index: index, owner: account.playbackToken)
                        dismiss()
                    }, shownCountLabel: { sheetTitle = $0 }) { index in
                        pendingIndex = index
                        dismiss()
                    }
                } else if let error {
                    FailureView(message: error) { attempt += 1 }.padding(20)
                } else {
                    ProgressView("正在获取选集…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .appBackground(model.appearance)
            .navigationTitle(sheetTitle ?? detail?.episodeCountLabel("全部") ?? "选集")
            .hgInlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task(id: attempt) {
            error = nil
            let owner = account.historyOwner
            do {
                let loaded = try await model.libraryDetail(drama)
                guard !Task.isCancelled, owner == account.historyOwner else { return }
                model.updateFollowingDetail(loaded)
                detail = loaded
            } catch {
                if !Task.isCancelled { self.error = friendlyError(error) }
            }
        }
        .onChange(of: account.historyOwner) { _ in pendingIndex = nil; pendingSeason = nil; dismiss() }
        .onDisappear {
            // Wait for the sheet to close before the root presents its full-screen player.
            if let pendingSeason {
                self.pendingSeason = nil
                if account.playbackToken == pendingSeason.owner { model.playFromLibrary(pendingSeason.detail, index: pendingSeason.index) }
                return
            }
            guard let detail, let index = pendingIndex else { return }
            pendingIndex = nil
            model.playFromLibrary(detail, index: index)
        }
    }
}

struct EpisodeSelectionGrid: View {
    @ObservedObject var model: AppModel
    /// Anchor season: the one playing (player sheet) or opened from the library.
    let detail: DramaDetail
    let selected: Int
    let inPlayer: Bool
    var offlineOnly = false
    /// Seeds the browsed season; used by DEBUG snapshot verification.
    var initialBrowsing: DramaDetail? = nil
    /// Play a specific episode of another season. Browsing seasons never calls this.
    let selectSeasonEpisode: (DramaDetail, Int) -> Void
    /// Shown season's count label, for the sheet navigation title.
    var shownCountLabel: ((String) -> Void)? = nil
    let select: (Int) -> Void
    @ObservedObject private var account = AccountService.shared
    @State private var related: [RelatedWork] = []
    /// Season whose episodes are shown; nil shows the anchor. Switching it never
    /// interrupts playback or closes the sheet.
    @State private var browsing: DramaDetail?

    init(model: AppModel, detail: DramaDetail, selected: Int, inPlayer: Bool, offlineOnly: Bool = false,
         initialBrowsing: DramaDetail? = nil,
         selectSeasonEpisode: @escaping (DramaDetail, Int) -> Void,
         shownCountLabel: ((String) -> Void)? = nil, select: @escaping (Int) -> Void) {
        self.model = model
        self.detail = detail
        self.selected = selected
        self.inPlayer = inPlayer
        self.offlineOnly = offlineOnly
        self.initialBrowsing = initialBrowsing
        self.selectSeasonEpisode = selectSeasonEpisode
        self.shownCountLabel = shownCountLabel
        self.select = select
        _browsing = State(initialValue: initialBrowsing)
    }

    var body: some View {
        let colors = inPlayer ? AppTheme.immersive.colors(dark: true) : model.appearance
        let unselectedBackground = inPlayer ? Color.white.opacity(0.08) : colors.surface
        let shown = browsing ?? detail
        let isAnchor = shown.drama.id == detail.drama.id
        let baseline = model.followingEntry(for: shown.drama.id)?.baseline
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(shown.drama.title).font(.headline).foregroundStyle(colors.ink).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isAnchor, detail.episodes.indices.contains(selected) {
                        Text("第 \(detail.episodes[selected].index) 集").font(.caption)
                            .foregroundStyle(colors.muted).fixedSize()
                    } else if !isAnchor {
                        Text(shown.episodeCountLabel("全部")).font(.caption)
                            .foregroundStyle(colors.muted).fixedSize()
                    }
                }
                if !offlineOnly {
                    SeasonSelector(model: model, detail: detail, browsingID: shown.drama.id,
                                   works: related, colors: colors) { loaded in
                        browsing = loaded.drama.id == detail.drama.id ? nil : loaded
                    }
                    .id(detail.drama.id)
                    FollowSeriesRow(model: model, detail: shown, colors: colors)
                        .id(shown.drama.id)
                        .id(account.historyOwner)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 49), spacing: 10)], spacing: 12) {
                    ForEach(Array(shown.episodes.enumerated()), id: \.element.id) { index, episode in
                        let current = isAnchor && index == selected
                        let watched = !current && (model.progress(for: shown.drama.id)?.isWatched(episode.index) ?? false)
                        Button {
                            if isAnchor { select(index) } else { selectSeasonEpisode(shown, index) }
                        } label: {
                            Text("\(episode.index)").font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity).frame(height: 48)
                                .foregroundStyle(current ? Color.white : colors.ink.opacity(watched ? 0.45 : 1))
                                .background(current ? Color(hex: 0xC94426) : unselectedBackground, in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .episodeMarker(episode, newAfter: baseline, color: current ? .white : colors.accent, watched: watched)
                    }
                }
            }
            .padding(20)
        }
        .background(inPlayer ? Color(hex: 0x171719) : colors.background)
        .task(id: detail.drama.id) {
            if !offlineOnly { await loadRelatedWorks(for: detail.drama.id, into: $related) }
        }
        .onChange(of: detail.drama.id) { _ in browsing = nil }
        .onAppear { shownCountLabel?((browsing ?? detail).episodeCountLabel("全部")) }
        .onChange(of: browsing?.drama.id) { _ in
            shownCountLabel?((browsing ?? detail).episodeCountLabel("全部"))
        }
    }
}

private struct SeekDragBadge: View {
    let target: Double
    let duration: Double
    let delta: Double
    var body: some View {
        VStack(spacing: 4) {
            Text("\(timeLabel(target)) / \(timeLabel(duration))").font(.title3.weight(.semibold).monospacedDigit())
            Text("\(delta >= 0 ? "快进" : "快退") \(Int(abs(delta))) 秒").font(.caption).foregroundStyle(.white.opacity(0.75))
        }.padding(.horizontal, 20).padding(.vertical, 12).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine).accessibilityIdentifier("player.dragSeek")
    }
}

private struct EpisodePlaceholder: View {
    let number: Int
    let title: String
    var body: some View {
        VStack(spacing: 6) {
            Text("第 \(number) 集").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white.opacity(0.78))
            Text(title).font(.system(size: 13)).foregroundStyle(.white.opacity(0.45)).lineLimit(1)
        }.padding(.horizontal, 40).accessibilityHidden(true)
    }
}

private struct VideoGestureView: UIViewRepresentable {
    let enabled: Bool
    let landscape: Bool
    let canSeek: Bool
    let gestureSettings: PlayerGestureSettings
    /// Where the tap landed across the picture, 0 at the left edge and 1 at the right.
    let tap: (CGFloat) -> Void
    let doubleTap: (CGFloat) -> Void
    let holdBegan: () -> Void
    let holdEnded: () -> Void
    let dragChanged: (CGFloat, Bool) -> Void
    let dragEnded: (CGFloat, CGFloat, CGFloat, Bool) -> Void
    let dragCancelled: () -> Void
    /// A sideways drag as a fraction of the width, negative to the left.
    let seekBegan: () -> Void
    let seekChanged: (CGFloat) -> Void
    let seekEnded: (CGFloat) -> Void
    let seekCancelled: () -> Void
    let portraitEpisodeDirection: (Int) -> Void
    /// Landscape vertical swipe for brightness or volume.
    let landscapeVerticalBegan: (LandscapeGestureKind) -> Void
    let landscapeVerticalChanged: (LandscapeGestureKind, CGFloat) -> Void
    let landscapeVerticalEnded: () -> Void
    let landscapeVerticalCancelled: () -> Void
    /// true for fingers moving apart, false for fingers moving together. Fires once per gesture.
    let pinched: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .clear
        let hold = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hold(_:))); hold.minimumPressDuration = 0.35; hold.allowableMovement = 18; hold.delegate = context.coordinator
        // A single tap waits for the double tap to fail (about a quarter second), so a double tap does not also toggle the controls.
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:))); doubleTap.numberOfTapsRequired = 2; doubleTap.require(toFail: hold)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:))); tap.require(toFail: hold); tap.require(toFail: doubleTap)
        // Portrait vertical pan drives episode paging; landscape pan follows the configured action.
        // Hold and pan are mutually exclusive via delegate checks so 2× acceleration and drag gestures never overlap.
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        #if !os(tvOS)
        pan.maximumNumberOfTouches = 1
        #endif
        pan.delegate = context.coordinator
        context.coordinator.holdRecognizer = hold
        context.coordinator.panRecognizer = pan
        #if os(tvOS)
        let recognizers: [UIGestureRecognizer] = [hold, doubleTap, tap, pan]
        #else
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinchChanged(_:)))
        let recognizers: [UIGestureRecognizer] = [hold, doubleTap, tap, pan, pinch]
        #endif
        recognizers.forEach { $0.isEnabled = enabled; view.addGestureRecognizer($0) }
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        uiView.gestureRecognizers?.forEach { if $0.isEnabled != enabled { $0.isEnabled = enabled } }
    }
    /// Only the session is told: this runs while SwiftUI tears the player screen down, and writing the screen's
    /// `@State` from here aborts on iOS 18 as an exclusive-access conflict (issue #6). The session's stop covers the rest.
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) { coordinator.parent.holdEnded() }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: VideoGestureView
        weak var holdRecognizer: UILongPressGestureRecognizer?
        weak var panRecognizer: UIPanGestureRecognizer?
        private var pinchDecided = false
        /// Where the finger was when the hold began, then where the seek began once it moved past the threshold.
        private var holdAnchorX: CGFloat?
        private var holdSeeking = false
        private var portraitSeeking = false
        private var activeLandscapeKind: LandscapeGestureKind?
        init(_ parent: VideoGestureView) { self.parent = parent }
        #if !os(tvOS)
        @objc func pinchChanged(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began { pinchDecided = false }
            guard gesture.state == .changed, !pinchDecided, gesture.scale >= 1.18 || gesture.scale <= 0.85 else { return }
            pinchDecided = true
            parent.pinched(gesture.scale > 1)
        }
        #endif
        @objc func tapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.tap(x) } }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) { if let x = fraction(gesture) { parent.doubleTap(x) } }
        private func fraction(_ gesture: UIGestureRecognizer) -> CGFloat? {
            guard let view = gesture.view, view.bounds.width > 0 else { return nil }
            return gesture.location(in: view).x / view.bounds.width
        }
        /// Holding plays at 2×; moving sideways past a small threshold while still holding ends the 2× and moves the progress.
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let x = gesture.location(in: view).x
            switch gesture.state {
            case .began:
                holdAnchorX = x; holdSeeking = false
                parent.holdBegan()
            case .changed:
                guard let anchor = holdAnchorX else { return }
                if !holdSeeking {
                    guard abs(x - anchor) > Self.seekThreshold else { return }
                    holdSeeking = true; holdAnchorX = x
                    parent.holdEnded()
                    hgSelectionFeedback()
                }
                parent.seekChanged((x - (holdAnchorX ?? x)) / view.bounds.width)
            case .ended:
                if holdSeeking { parent.seekEnded((x - (holdAnchorX ?? x)) / view.bounds.width) } else { parent.holdEnded() }
                holdAnchorX = nil; holdSeeking = false
            case .cancelled, .failed:
                if holdSeeking { parent.seekCancelled() }
                parent.holdEnded()
                holdAnchorX = nil; holdSeeking = false
            default: break
            }
        }
        static let seekThreshold: CGFloat = 10
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            if let kind = activeLandscapeKind {
                switch kind {
                case .horizontalSeek:
                    let width = max(view.bounds.width, 1)
                    switch gesture.state {
                    case .began:
                        gesture.setTranslation(.zero, in: view)
                        hgSelectionFeedback()
                        parent.seekBegan()
                    case .changed:
                        parent.seekChanged(gesture.translation(in: view).x / width)
                    case .ended:
                        parent.seekEnded(gesture.translation(in: view).x / width)
                        activeLandscapeKind = nil
                    case .cancelled, .failed:
                        parent.seekCancelled()
                        activeLandscapeKind = nil
                    default: break
                    }
                case .switchEpisode:
                    pageDrag(gesture, in: view, landscape: true)
                    if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
                        activeLandscapeKind = nil
                    }
                case .brightness, .volume:
                    switch gesture.state {
                    case .began:
                        gesture.setTranslation(.zero, in: view)
                        parent.landscapeVerticalBegan(kind)
                    case .changed:
                        parent.landscapeVerticalChanged(kind, gesture.translation(in: view).y)
                    case .ended:
                        parent.landscapeVerticalEnded()
                        activeLandscapeKind = nil
                    case .cancelled, .failed:
                        parent.landscapeVerticalCancelled()
                        activeLandscapeKind = nil
                    default: break
                    }
                }
                return
            }
            if portraitSeeking {
                let width = max(view.bounds.width, 1)
                let height = max(view.bounds.height, 1)
                let translation = gesture.translation(in: view)
                switch gesture.state {
                case .began:
                    gesture.setTranslation(.zero, in: view)
                    hgSelectionFeedback()
                    parent.seekBegan()
                case .changed:
                    parent.seekChanged(translation.x / width)
                case .ended:
                    portraitSeeking = false
                    switch PlayerGestureRules.portraitSeekOutcome(dx: Double(translation.x), dy: Double(translation.y), height: Double(height)) {
                    case .commitSeek:
                        parent.seekEnded(translation.x / width)
                    case .cancelSeek:
                        parent.seekCancelled()
                    case .switchEpisode(let direction):
                        parent.seekCancelled()
                        parent.portraitEpisodeDirection(direction)
                    }
                case .cancelled, .failed:
                    portraitSeeking = false
                    parent.seekCancelled()
                default: break
                }
                return
            }
            pageDrag(gesture, in: view, landscape: false)
        }

        private func pageDrag(_ gesture: UIPanGestureRecognizer, in view: UIView, landscape: Bool) {
            switch gesture.state {
            case .began, .changed: parent.dragChanged(gesture.translation(in: view).y, landscape)
            case .ended:
                let translation = gesture.translation(in: view)
                parent.dragEnded(translation.x, translation.y, gesture.velocity(in: view).y, landscape)
            case .cancelled, .failed: parent.dragCancelled()
            default: break
            }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === holdRecognizer {
                return (panRecognizer?.state ?? .possible) == .possible
            }
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let holdState = holdRecognizer?.state ?? .possible
            guard holdState == .possible || holdState == .failed else { return false }
            // A second finger makes this a pinch rather than a page drag or a landscape adjustment.
            guard pan.numberOfTouches <= 1 else { return false }
            let translation = pan.translation(in: view)
            if !parent.landscape {
                activeLandscapeKind = nil
                let velocity = pan.velocity(in: view)
                let motion = max(abs(translation.x), abs(translation.y)) > 1 ? translation : velocity
                if abs(motion.y) > abs(motion.x) {
                    portraitSeeking = false
                    return true
                }
                // Deliberate sideways swipe in portrait enters seek preview (avoiding top/bottom system edge zones).
                guard holdState == .possible, parent.canSeek, abs(velocity.x) >= abs(velocity.y) * 1.5 else {
                    portraitSeeking = false
                    return false
                }
                let boundsView = view.window ?? view
                let loc = view.convert(pan.location(in: view), to: boundsView)
                let safe = boundsView.safeAreaInsets
                let allowedY = loc.y >= max(safe.top + 12, 44) && loc.y <= boundsView.bounds.height - max(safe.bottom + 8, 32)
                portraitSeeking = allowedY
                return allowedY
            }
            portraitSeeking = false
            let location = pan.location(in: view)
            let startInView = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            let boundsView = view.window ?? view
            let startInBounds = view.convert(startInView, to: boundsView)
            let safe = boundsView.safeAreaInsets
            guard PlayerGestureRules.mayStartLandscapeDrag(
                downX: Double(startInBounds.x),
                downY: Double(startInBounds.y),
                width: Double(boundsView.bounds.width),
                height: Double(boundsView.bounds.height),
                leftEdge: Double(max(safe.left, 20)),
                rightEdge: Double(max(safe.right, 20)),
                topEdge: Double(max(safe.top + 12, 44)),
                bottomEdge: Double(max(safe.bottom + 8, 32))
            ) else {
                activeLandscapeKind = nil
                return false
            }
            let velocity = pan.velocity(in: view)
            let useTranslation = abs(translation.x) > 1 || abs(translation.y) > 1
            let dx = useTranslation ? Double(translation.x) : Double(velocity.x)
            let dy = useTranslation ? Double(translation.y) : Double(velocity.y)
            guard let kind = PlayerGestureRules.resolveLandscapeGestureKind(
                downX: Double(startInBounds.x),
                width: Double(boundsView.bounds.width),
                dx: dx,
                dy: dy,
                settings: parent.gestureSettings
            ), holdState == .possible || kind == .switchEpisode else {
                activeLandscapeKind = nil
                return false
            }
            if kind == .horizontalSeek && !parent.canSeek {
                activeLandscapeKind = nil
                return false
            }
            activeLandscapeKind = kind
            return true
        }
    }
}


private struct PlayerLoadingPhase: Equatable {
    let ticket: UUID
    let rendered: Bool
}

private struct PlayerTouchLock: View {
    let locked: Bool
    let alwaysShow: Bool
    let onToggle: () -> Void
    @State private var reveal = 0
    @State private var showUnlock = true

    var body: some View {
        ZStack(alignment: .leading) {
            if locked {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { reveal += 1; showUnlock = true }
                    .accessibilityHidden(true)
            }
            if !locked || showUnlock || alwaysShow {
                Button {
                    onToggle()
                    showUnlock = true
                } label: {
                    Image(systemName: locked ? "lock.open.fill" : "lock.fill")
                        .frame(width: 48, height: 48).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain).padding(.leading, 12)
                .accessibilityLabel(locked ? "解锁播放器" : "锁定播放器")
                .accessibilityIdentifier(locked ? "player.touchUnlock" : "player.touchLock")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .task(id: "\(locked)-\(reveal)-\(alwaysShow)") {
            guard locked, !alwaysShow else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { showUnlock = false }
        }
    }
}

private extension View {
    func playerCapsule() -> some View {
        background(Color(hex: 0x25292E).opacity(0.66), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.19), lineWidth: 1))
    }
}

// MARK: - Desktop player (Mac Catalyst)
//
// Phase 1 of the desktop rework: the stage is a desktop video area (picture centered,
// danmaku clipped to the picture), a fixed right panel hosts 选集/弹幕/评论 tabs, and a
// bottom control bar carries seek/volume/speed/quality/fullscreen. Phone layout above is
// untouched; this whole section only renders under Mac Catalyst.

#if targetEnvironment(macCatalyst)
extension PlayerScreen {
    var desktopBody: some View {
        GeometryReader { geometry in
            // Video centered on top, season/episode picker below it (user layout):
            // expanding the drawer shrinks the stage instead of covering the picture,
            // so danmaku and controls are never hidden behind the grid.
            VStack(spacing: 0) {
                desktopStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !desktopFullScreen {
                    if desktopBelowOpen {
                        desktopBelowPanel
                            .frame(height: 320)
                            .transition(.move(edge: .bottom))
                    } else {
                        desktopBelowBar
                    }
                }
            }
            .background(Color.black)
            .onAppear { updatePlaybackBounds(geometry.size); syncDesktopVolume() }
            .onChange(of: geometry.size) { size in updatePlaybackBounds(size) }
        }
        .foregroundStyle(.white)
    }

    private var desktopBelowBar: some View {
        HStack(spacing: 10) {
            Text(session.detail.drama.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text("第 \(visibleEpisode.index) 集 / \(session.detail.episodeCountLabel())")
                .font(.caption).foregroundStyle(.white.opacity(0.6))
            Spacer()
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen = true }
            } label: {
                Label("选集", systemImage: "chevron.up").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开选集")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(Color(hex: 0x171719))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.10)).frame(height: 1) }
    }

    private var desktopChromeVisible: Bool {
        desktopControlsVisible || !session.isPlaying || session.scrubbing || desktopPopup != nil
            || session.error != nil
    }

    private var desktopStage: some View {
        GeometryReader { stage in
            ZStack {
                pages(height: stage.size.height)
                    .frame(width: stage.size.width, height: stage.size.height)
                    .clipped()
                DesktopInteractionView(
                    gesturesEnabled: desktopMouseGestures,
                    onSingleTap: { session.toggle() },
                    onDoubleTap: { toggleDesktopFullScreen() },
                    onScrollEpisode: { direction in
                        showDesktopControls()
                        if direction > 0 { session.next() } else { session.previous() }
                    },
                    onHoldBegan: { session.beginHold() },
                    onHoldEnded: { session.endHold() },
                    onPanChanged: { dx, dy, width in desktopPanChanged(dx: dx, dy: dy, width: width) },
                    onPanEnded: { desktopPanEnded(cancelled: false) },
                    onPanCancelled: { desktopPanEnded(cancelled: true) },
                    onKey: { key in handleDesktopKey(key) }
                )
                desktopCenterState
                VStack(spacing: 0) {
                    desktopTopBar
                    Spacer(minLength: 0)
                    desktopControlBar
                }
                .opacity(desktopChromeVisible ? 1 : 0)
                .allowsHitTesting(desktopChromeVisible)
                .animation(.easeOut(duration: 0.18), value: desktopChromeVisible)
                if let popup = desktopPopup {
                    desktopPopupView(popup)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 16)
                        .padding(.bottom, 92)
                }
            }
            .onAppear { pageHeight = max(stage.size.height, 1) }
            .onChange(of: stage.size.height) { height in pageHeight = max(height, 1) }
            .onContinuousHover { phase in
                switch phase {
                case .active: showDesktopControls()
                case .ended:
                    if session.isPlaying, desktopPopup == nil,
                       ProcessInfo.processInfo.environment["HONGSANFANG_DEBUG_SNAPSHOT"] == nil {
                        desktopControlsVisible = false
                    }
                }
            }
        }
        .background(Color.black)
    }

    @ViewBuilder private var desktopCenterState: some View {
        if let error = session.error {
            errorPanel(error)
        } else if session.preparing {
            if showsLoading { preparationPanel.allowsHitTesting(false) }
        } else if session.buffering || (!session.rendered && session.player != nil) {
            if showsLoading { ProgressView().tint(.white).scaleEffect(1.4).allowsHitTesting(false) }
        } else if !session.isPlaying && session.player != nil && session.rendered {
            Button(action: session.toggle) {
                RoundedPlayIcon(size: 64).frame(width: 84, height: 84).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("继续播放")
        }
        if let notice = session.qualityNotice {
            Text(notice).font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.68), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 56)
                .allowsHitTesting(false)
        }
        if let end = session.endMessage {
            Text(end).font(.caption).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.68), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.bottom, 104)
                .allowsHitTesting(false)
        }
        if session.holding {
            HoldSpeedBadge(speed: session.holdSpeed)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 56)
                .allowsHitTesting(false)
        } else if let start = seekDragStart, session.duration > 0 {
            SeekDragBadge(target: session.previewPosition, duration: session.duration,
                          delta: session.previewPosition - start)
                .allowsHitTesting(false)
        } else if let hint = desktopEpisodeHint {
            Text(hint).font(.headline.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
        }
    }

    // Mouse pan on the picture: horizontal drag previews a seek (committed on release,
    // same path as the phone drag), vertical drag arms one episode switch on release.
    private func desktopPanChanged(dx: CGFloat, dy: CGFloat, width: CGFloat) {
        if desktopPanMode == 0 {
            guard max(abs(dx), abs(dy)) > 12 else { return }
            desktopPanMode = abs(dx) >= abs(dy) ? 1 : 2
            session.endHold()
        }
        if desktopPanMode == 1 {
            desktopSeekFraction = dx / max(width, 1)
            seekDragAbandoned = false
            seekDragChanged(desktopSeekFraction)
        } else {
            desktopPanEpisodeDirection = dy < -50 ? 1 : (dy > 50 ? -1 : 0)
            desktopEpisodeHint = desktopPanEpisodeDirection > 0 ? "下一集"
                : (desktopPanEpisodeDirection < 0 ? "上一集" : nil)
        }
    }

    private func desktopPanEnded(cancelled: Bool) {
        defer {
            desktopPanMode = 0
            desktopEpisodeHint = nil
            desktopPanEpisodeDirection = 0
        }
        if desktopPanMode == 1 {
            if cancelled { seekDragCancelled() } else { seekDragEnded(desktopSeekFraction) }
        } else if desktopPanMode == 2, !cancelled, desktopPanEpisodeDirection != 0 {
            if desktopPanEpisodeDirection > 0 { session.next() } else { session.previous() }
        }
    }

    private var desktopTopBar: some View {
        HStack(spacing: 10) {
            desktopIconButton("chevron.left", label: "关闭播放器") { session.stop(); dismiss() }
            Button(action: openDetail) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.detail.drama.title).font(.headline).lineLimit(1)
                    Text("第 \(visibleEpisode.index) 集 / \(session.detail.episodeCountLabel())")
                        .font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(session.detail.drama.title)，第 \(visibleEpisode.index) 集")
            Spacer(minLength: 0)
            let favorited = model.isFavorite(session.detail.drama)
            desktopIconButton(favorited ? "star.fill" : "star", label: favorited ? "取消收藏" : "收藏") {
                model.toggleFavorite(session.detail.drama)
            }
            if surface.pipPossible {
                desktopIconButton(surface.pipActive ? "pip.exit" : "pip.enter", label: "小窗播放") {
                    if surface.pipActive { surface.stopPictureInPicture() } else { surface.startPictureInPicture() }
                }
            }
            desktopIconButton("ellipsis", label: "更多设置") {
                moreSubview = .main
                activeSheet = .more
            }
            if !desktopBelowOpen {
                desktopIconButton("rectangle.bottomthird.inset.filled", label: "展开选集") {
                    withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen = true }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))
    }

    private var desktopControlBar: some View {
        VStack(spacing: 2) {
            DesktopSeekBar(session: session)
                .frame(height: 26)
                .padding(.horizontal, 14)
            HStack(spacing: 4) {
                desktopIconButton("backward.end.fill", label: "上一集", disabled: session.index == 0) { session.previous() }
                desktopIconButton(session.isPlaying ? "pause.fill" : "play.fill",
                                  label: session.isPlaying ? "暂停" : "播放",
                                  disabled: session.player == nil) { session.toggle() }
                desktopIconButton("forward.end.fill", label: "下一集",
                                  disabled: session.index + 1 >= session.detail.episodes.count) { session.next() }
                Text("\(timeLabel(session.scrubbing ? session.previewPosition : session.position)) / \(timeLabel(session.duration))")
                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 6)
                desktopIconButton(desktopMuted || desktopVolume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                  label: desktopMuted ? "取消静音" : "静音") { toggleDesktopMute() }
                Slider(value: Binding(get: { desktopMuted ? 0 : desktopVolume },
                                      set: { setDesktopVolume($0) }), in: 0...1)
                    .frame(width: 84)
                    .tint(.white)
                    .accessibilityLabel("音量")
                Spacer(minLength: 0)
                Button {
                    var next = model.danmaku
                    next.enabled.toggle()
                    session.app.setDanmaku(next)
                } label: {
                    DanmakuGlyph(enabled: model.danmaku.enabled,
                                 tint: model.danmaku.enabled ? Color(hex: 0xF08058) : .white.opacity(0.75))
                        .frame(width: 34, height: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.danmaku.enabled ? "关闭弹幕" : "开启弹幕")
                desktopTextButton(PlaybackSpeed.label(model.speed), label: "播放倍速") {
                    desktopPopup = desktopPopup == .speed ? nil : .speed
                }
                desktopTextButton(session.qualityLabel, label: "清晰度") {
                    desktopPopup = desktopPopup == .quality ? nil : .quality
                }
                desktopTextButton(model.backgroundDuckingMode.shortLabel, label: "背景音压低") {
                    desktopPopup = desktopPopup == .ducking ? nil : .ducking
                }
                desktopIconButton("rectangle.bottomthird.inset.filled",
                                  label: desktopBelowOpen ? "折叠选集" : "展开选集") {
                    withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen.toggle() }
                }
                desktopIconButton("arrow.up.left.and.arrow.down.right", label: "全屏") {
                    toggleDesktopFullScreen()
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
    }

    private func desktopPopupView(_ popup: DesktopPopup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            switch popup {
            case .speed:
                ForEach(PlaybackSpeed.presets, id: \.self) { speed in
                    desktopPopupRow(PlaybackSpeed.label(speed), selected: model.speed == speed) {
                        session.setSpeed(speed)
                        desktopPopup = nil
                    }
                }
            case .quality:
                if session.offlineOnly {
                    Text("离线播放使用已下载的清晰度").font(.caption).foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                } else {
                    ForEach(PlaybackQuality.options, id: \.self) { quality in
                        let label = quality.isEmpty && PlaybackQuality.pixels(of: session.actualDefinition) > 0
                            ? "自动 · \(PlaybackQuality.pixels(of: session.actualDefinition))p"
                            : PlaybackQuality.label(quality)
                        desktopPopupRow(label, selected: model.playbackQuality == quality) {
                            session.setQuality(quality)
                            desktopPopup = nil
                        }
                    }
                }
                Divider().overlay(.white.opacity(0.12)).padding(.vertical, 4)
                HStack(spacing: 8) {
                    Text("锐化").font(.subheadline)
                    Slider(value: $model.sharpenAmount, in: 0...100, step: 1)
                        .tint(Color(hex: 0xF08058))
                        .accessibilityLabel("画面锐化强度")
                        .accessibilityIdentifier("player.sharpen")
                    Text(model.sharpenAmount < 1 ? "关" : "\(Int(model.sharpenAmount))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.75))
                        .frame(width: 26, alignment: .trailing)
                }
                .padding(.horizontal, 10).frame(height: 36)
            case .ducking:
                ForEach(BackgroundDuckingMode.allCases) { mode in
                    desktopPopupRow(mode == .ai ? "AI增强（降级强档）" : "背景音 · \(mode.label)",
                                    selected: model.backgroundDuckingMode == mode) {
                        model.backgroundDuckingMode = mode
                        desktopPopup = nil
                    }
                }
                if let notice = model.backgroundDuckingNotice {
                    Text(notice).font(.caption).foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }
        .padding(6)
        .frame(width: popup == .speed ? 190 : 240)
        .background(Color(hex: 0x1C1E22).opacity(0.96), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
    }

    private func desktopPopupRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.caption.weight(.bold))
                    .foregroundStyle(Color(hex: 0xF08058)).opacity(selected ? 1 : 0)
                Text(title).font(.subheadline)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? .white : .white.opacity(0.8))
            .padding(.horizontal, 10).frame(height: 34)
            .background(selected ? .white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var desktopBelowPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(DesktopTab.allCases, id: \.self) { tab in
                    Button {
                        desktopTab = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.subheadline.weight(desktopTab == tab ? .semibold : .regular))
                            .foregroundStyle(desktopTab == tab ? .white : .white.opacity(0.55))
                            .padding(.horizontal, 14).frame(height: 34)
                            .background(desktopTab == tab ? .white.opacity(0.10) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(desktopTab == tab ? .isSelected : [])
                }
                Spacer(minLength: 0)
                desktopIconButton("chevron.down", label: "折叠选集") {
                    withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen = false }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider().overlay(.white.opacity(0.10))
            Group {
                switch desktopTab {
                case .episodes:
                    VStack(spacing: 0) {
                    EpisodeSelectionGrid(model: model, detail: session.detail, selected: session.index,
                                         inPlayer: true, offlineOnly: session.offlineOnly,
                                         selectSeasonEpisode: { detail, index in
                        pendingSeason = SeasonPlayback(detail: detail, index: index, owner: account.playbackToken)
                        startPendingSeason()
                    }) { index in
                        if index != session.index { session.go(to: index) }
                        else if session.error != nil { session.retry() }
                    }
                    Divider().overlay(.white.opacity(0.10))
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("鼠标手势").font(.subheadline)
                            Text("长按2倍速 · 左右拖进度 · 上下滑/滚轮切集")
                                .font(.caption2).foregroundStyle(.white.opacity(0.5))
                        }
                        Spacer()
                        Toggle("", isOn: $desktopMouseGestures).labelsHidden().tint(Color(hex: 0xF08058))
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                case .danmaku:
                    DanmakuSettingsPanel(model: model)
                        .background(Color(hex: 0x171719))
                case .comments:
                    EpisodeCommentsPanel(seriesID: session.detail.drama.id, episodeID: session.episode.id,
                                         episodeNumber: session.episode.index, side: true,
                                         onClose: { withAnimation(.easeInOut(duration: 0.2)) { desktopBelowOpen = false } })
                        .id(session.episode.id)
                        .environmentObject(model)
                        .environmentObject(library)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(hex: 0x171719))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.10)).frame(height: 1) }
    }

    private func desktopIconButton(_ symbol: String, label: String, disabled: Bool = false,
                                   action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 38, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
    }

    private func desktopTextButton(_ title: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 10).frame(height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }

    // MARK: Desktop interaction state

    private func showDesktopControls() {
        if !desktopControlsVisible { desktopControlsVisible = true }
        desktopHideTask?.cancel()
        guard ProcessInfo.processInfo.environment["HONGSANFANG_DEBUG_SNAPSHOT"] == nil else { return }
        desktopHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled, session.isPlaying, !session.scrubbing, desktopPopup == nil {
                desktopControlsVisible = false
            }
        }
    }

    private func syncDesktopVolume() {
        if let player = session.player {
            desktopVolume = Double(player.volume)
            desktopMuted = player.isMuted
        }
    }

    private func setDesktopVolume(_ value: Double) {
        desktopVolume = min(max(value, 0), 1)
        if desktopVolume > 0 { desktopMuted = false; desktopLastVolume = desktopVolume }
        session.player?.volume = Float(desktopVolume)
        session.player?.isMuted = desktopMuted
    }

    private func toggleDesktopMute() {
        if desktopMuted {
            desktopMuted = false
            setDesktopVolume(desktopLastVolume > 0 ? desktopLastVolume : 0.6)
        } else {
            desktopLastVolume = desktopVolume
            desktopMuted = true
            session.player?.isMuted = true
        }
    }

    private func handleDesktopKey(_ key: DesktopKey) {
        showDesktopControls()
        switch key {
        case .space: session.toggle()
        case .left: session.seekBy(-10)
        case .right: session.seekBy(10)
        case .up: session.previous()
        case .down: session.next()
        case .fullscreen: toggleDesktopFullScreen()
        case .mute: toggleDesktopMute()
        case .speedDown:
            if let prev = PlaybackSpeed.presets.last(where: { $0 < model.speed - 0.001 }) { session.setSpeed(prev) }
        case .speedUp:
            if let next = PlaybackSpeed.presets.first(where: { $0 > model.speed + 0.001 }) { session.setSpeed(next) }
        case .escape:
            if desktopPopup != nil { desktopPopup = nil }
            desktopFullScreen = false
        }
    }

    /// Catalyst has no public fullscreen API; ask AppKit's NSWindow through the runtime.
    /// No-ops quietly if the class or selector is unavailable.
    private func toggleDesktopFullScreen() {
        guard let appClass = NSClassFromString("NSApplication") as? NSObject.Type,
              let app = appClass.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject,
              let window = app.perform(NSSelectorFromString("keyWindow"))?.takeUnretainedValue() as? NSObject,
              window.responds(to: NSSelectorFromString("toggleFullScreen:")) else { return }
        window.perform(NSSelectorFromString("toggleFullScreen:"), with: nil)
        desktopFullScreen.toggle()
    }
}

/// Desktop seek bar: drag to scrub (same session preview path as the phone slider),
/// hover shows the target time.
private struct DesktopSeekBar: View {
    @ObservedObject var session: PlayerSession
    @State private var hoverFraction: Double?

    var body: some View {
        GeometryReader { geo in
            let duration = max(session.duration, 0)
            let value = session.scrubbing ? session.previewPosition : session.position
            let fraction = duration > 0 ? min(max(value / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: 4)
                Capsule().fill(Color(hex: 0xF08058)).frame(width: geo.size.width * fraction, height: 4)
                Circle().fill(.white).frame(width: 12, height: 12)
                    .offset(x: geo.size.width * fraction - 6)
                    .opacity(hoverFraction != nil || session.scrubbing ? 1 : 0)
                if let hoverFraction, duration > 0 {
                    Text(timeLabel(duration * hoverFraction))
                        .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: min(max(geo.size.width * hoverFraction - 22, 0), max(geo.size.width - 44, 0)), y: -24)
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    hoverFraction = geo.size.width > 0 ? min(max(location.x / geo.size.width, 0), 1) : nil
                case .ended:
                    hoverFraction = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard duration > 0 else { return }
                        if !session.scrubbing { session.setSeeking(true) }
                        session.previewPosition = duration * min(max(drag.location.x / geo.size.width, 0), 1)
                    }
                    .onEnded { drag in
                        guard duration > 0 else { return }
                        session.previewPosition = duration * min(max(drag.location.x / geo.size.width, 0), 1)
                        if session.scrubbing { session.setSeeking(false) }
                    }
            )
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(timeLabel(value)) / \(timeLabel(duration))")
        }
    }
}

enum DesktopKey { case space, left, right, up, down, fullscreen, mute, speedDown, speedUp, escape }

/// Mouse + keyboard capture for the desktop stage.
/// - Single click: play/pause (waits out the double-click window, ~0.25s).
/// - Double click: fullscreen.
/// - Press and hold still ≥0.3s: 2× hold speed until release; the release does not
///   also toggle pause.
/// - Press and drag horizontally: seek preview, committed on release.
/// - Press and drag vertically: 上滑下一集 / 下滑上一集, one episode per gesture, on release.
/// - Scroll wheel: 下滚下一集 / 上滚上一集, accumulated with a cooldown so trackpad
///   inertia cannot skip several episodes. Panel scrolling is untouched (separate view).
/// Sits under the control bars so buttons and the seek bar keep their own events.
private struct DesktopInteractionView: UIViewRepresentable {
    let gesturesEnabled: Bool
    let onSingleTap: () -> Void
    let onDoubleTap: () -> Void
    let onScrollEpisode: (Int) -> Void
    let onHoldBegan: () -> Void
    let onHoldEnded: () -> Void
    let onPanChanged: (CGFloat, CGFloat, CGFloat) -> Void
    let onPanEnded: () -> Void
    let onPanCancelled: () -> Void
    let onKey: (DesktopKey) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator
        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.singleTapped))
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped))
        double.numberOfTapsRequired = 2
        single.require(toFail: double)
        view.addGestureRecognizer(single)
        view.addGestureRecognizer(double)
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.holdChanged(_:)))
        hold.minimumPressDuration = 0.3
        hold.allowableMovement = 10
        hold.delegate = coordinator
        view.addGestureRecognizer(hold)
        coordinator.holdRecognizer = hold
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        view.addGestureRecognizer(pan)
        coordinator.panRecognizer = pan
        let scroll = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.scrolled(_:)))
        scroll.allowedScrollTypesMask = .continuous
        scroll.maximumNumberOfTouches = 0
        view.addGestureRecognizer(scroll)
        coordinator.scrollRecognizer = scroll
        coordinator.applyEnabled(gesturesEnabled)
        view.onKey = { [weak coordinator] key in coordinator?.parent.onKey(key) }
        return view
    }

    func updateUIView(_ uiView: KeyCaptureView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.applyEnabled(gesturesEnabled)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: DesktopInteractionView
        weak var holdRecognizer: UILongPressGestureRecognizer?
        weak var panRecognizer: UIPanGestureRecognizer?
        weak var scrollRecognizer: UIPanGestureRecognizer?
        private var holdActive = false
        private var suppressTapUntil: TimeInterval = 0
        private var scrollAccumulated: CGFloat = 0
        private var lastScrollSwitchAt: TimeInterval = 0

        init(parent: DesktopInteractionView) { self.parent = parent }

        func applyEnabled(_ enabled: Bool) {
            holdRecognizer?.isEnabled = enabled
            panRecognizer?.isEnabled = enabled
            scrollRecognizer?.isEnabled = enabled
            if !enabled, holdActive {
                holdActive = false
                parent.onHoldEnded()
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            // Hold and pan race: whichever the mouse does first wins; pan movement
            // ends the hold in PlayerScreen, hold stillness never starts a pan.
            (gestureRecognizer === holdRecognizer && other === panRecognizer)
                || (gestureRecognizer === panRecognizer && other === holdRecognizer)
        }

        @objc func singleTapped() {
            guard ProcessInfo.processInfo.systemUptime > suppressTapUntil else { return }
            parent.onSingleTap()
        }

        @objc func doubleTapped() { parent.onDoubleTap() }

        @objc func holdChanged(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                holdActive = true
                suppressTapUntil = .infinity
                parent.onHoldBegan()
            case .ended, .cancelled, .failed:
                if holdActive {
                    holdActive = false
                    parent.onHoldEnded()
                }
                suppressTapUntil = ProcessInfo.processInfo.systemUptime + 0.4
            default:
                break
            }
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: gesture.view)
            let width = gesture.view?.bounds.width ?? 1
            switch gesture.state {
            case .changed:
                if holdActive, max(abs(translation.x), abs(translation.y)) > 12 {
                    holdActive = false
                    parent.onHoldEnded()
                    suppressTapUntil = ProcessInfo.processInfo.systemUptime + 0.4
                }
                parent.onPanChanged(translation.x, translation.y, width)
            case .ended:
                parent.onPanEnded()
            case .cancelled, .failed:
                parent.onPanCancelled()
            default:
                break
            }
        }

        @objc func scrolled(_ gesture: UIPanGestureRecognizer) {
            // Wheel/trackpad only (maximumNumberOfTouches = 0). Scrolling down moves
            // the translation negative (like a finger swipe up): 下滚下一集.
            let dy = gesture.translation(in: gesture.view).y
            gesture.setTranslation(.zero, in: gesture.view)
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastScrollSwitchAt > 0.8 else {
                scrollAccumulated = 0
                return
            }
            scrollAccumulated += dy
            if scrollAccumulated <= -40 {
                scrollAccumulated = 0
                lastScrollSwitchAt = now
                parent.onScrollEpisode(1)
            } else if scrollAccumulated >= 40 {
                scrollAccumulated = 0
                lastScrollSwitchAt = now
                parent.onScrollEpisode(-1)
            }
        }
    }

    final class KeyCaptureView: UIView {
        var onKey: ((DesktopKey) -> Void)?
        override var canBecomeFirstResponder: Bool { true }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { becomeFirstResponder() }
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesBegan(touches, with: event)
            if !isFirstResponder { becomeFirstResponder() }
        }
        override var keyCommands: [UIKeyCommand]? {
            [
                UIKeyCommand(input: " ", modifierFlags: [], action: #selector(keySpace)),
                UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(keyLeft)),
                UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(keyRight)),
                UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(keyUp)),
                UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(keyDown)),
                UIKeyCommand(input: "f", modifierFlags: [], action: #selector(keyFullscreen)),
                UIKeyCommand(input: "m", modifierFlags: [], action: #selector(keyMute)),
                UIKeyCommand(input: "[", modifierFlags: [], action: #selector(keySpeedDown)),
                UIKeyCommand(input: "]", modifierFlags: [], action: #selector(keySpeedUp)),
                UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(keyEscape)),
            ]
        }
        @objc private func keySpace() { onKey?(.space) }
        @objc private func keyLeft() { onKey?(.left) }
        @objc private func keyRight() { onKey?(.right) }
        @objc private func keyUp() { onKey?(.up) }
        @objc private func keyDown() { onKey?(.down) }
        @objc private func keyFullscreen() { onKey?(.fullscreen) }
        @objc private func keyMute() { onKey?(.mute) }
        @objc private func keySpeedDown() { onKey?(.speedDown) }
        @objc private func keySpeedUp() { onKey?(.speedUp) }
        @objc private func keyEscape() { onKey?(.escape) }
    }
}
#endif

/// tvOS 无触觉反馈。
@MainActor func hgSelectionFeedback() {
    #if !os(tvOS)
    UISelectionFeedbackGenerator().selectionChanged()
    #endif
}
