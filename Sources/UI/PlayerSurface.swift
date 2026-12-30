import AVKit
import Combine
import SwiftUI
import UIKit

/// One picture layer for the whole player screen. Episodes share the queue player and its layer,
/// so 小窗播放 (picture in picture) keeps running when autoplay moves to the next episode.
@MainActor
final class PlayerSurface: NSObject, ObservableObject, AVPictureInPictureControllerDelegate {
    let view = PlayerLayerHost()
    @Published private(set) var pipPossible = false
    @Published private(set) var pipActive = false
    /// Keep playback running while a manual or system request is opening the small window.
    @Published private(set) var pipStarting = false
    /// Pause playback if PiP stops or fails to open while the app is in the background.
    var closedInBackground: (() -> Void)?
    private var pip: AVPictureInPictureController?
    private var layerObservation: NSKeyValueObservation?
    private var pipObservation: NSKeyValueObservation?
    private var automaticPiPSubscription: AnyCancellable?
    private var backgroundPlaybackSubscription: AnyCancellable?
    private var playerSubscription: AnyCancellable?
    private var automaticPiPEnabled = false
    private var videoLayerAttached = true
    private var manualPiPWaitingForAvailability = false
    private var manualPiPStartTimeout: Task<Void, Never>?
    private weak var session: PlayerSession?
    #if targetEnvironment(macCatalyst) || os(tvOS)
    private var sharpenAmount: Double = 0
    private var upscaleEnabled = false
    private var sharpenAspectMode: PlayerAspectMode = .fit
    private var sharpenVideoSize: CGSize = .zero
    private var sharpenView: SharpenMetalView?
    private var sharpenOutput: AVPlayerItemVideoOutput?
    private weak var sharpenItem: AVPlayerItem?
    private var sharpenItemObservation: NSKeyValueObservation?
    private var sharpenUnavailable = false
    #endif

    override init() {
        super.init()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.playerLayer.videoGravity = .resizeAspect
    }

    private let pipSupported = AVPictureInPictureController.isPictureInPictureSupported()

    func bind(_ session: PlayerSession) {
        guard self.session !== session else { return }
        if playerSubscription != nil { unbind() }
        self.session = session
        playerSubscription = session.$player.sink { [weak self] player in
            guard let self else { return }
            self.view.playerLayer.player = self.videoLayerAttached ? player : nil
            self.updatePiPAvailability()
            #if targetEnvironment(macCatalyst) || os(tvOS)
            self.observeSharpenItem(of: player)
            self.updateSharpen()
            #endif
        }
        layerObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, let session = self.session else { return }
                let ready = self.view.playerLayer.isReadyForDisplay && session.player === self.view.playerLayer.player
                session.surfaceDisplayChanged(ready)
                self.updatePiPAvailability()
            }
        }
        automaticPiPSubscription = session.app.$automaticPictureInPicture.sink { [weak self] _ in
            self?.refreshAutomaticPiP()
        }
        backgroundPlaybackSubscription = session.app.$backgroundPlayback.sink { [weak self] _ in
            self?.refreshAutomaticPiP()
        }
    }

    func unbind() {
        #if targetEnvironment(macCatalyst) || os(tvOS)
        sharpenItemObservation = nil
        teardownSharpen()
        #endif
        clearManualPiPRequest()
        pip?.stopPictureInPicture()
        releasePiPController()
        layerObservation = nil
        playerSubscription = nil
        automaticPiPSubscription = nil
        backgroundPlaybackSubscription = nil
        view.playerLayer.player = nil
        videoLayerAttached = true
        automaticPiPEnabled = false
        pipActive = false; pipStarting = false; pipPossible = false; session = nil
        closedInBackground = nil
    }

    /// Detaches AVPlayerLayer in background audio mode so iOS keeps AVPlayer audio running when locked or backgrounded.
    func setVideoLayerAttached(_ attached: Bool) {
        guard videoLayerAttached != attached else { return }
        videoLayerAttached = attached
        view.playerLayer.player = attached ? session?.player : nil
        if attached, let session {
            let ready = view.playerLayer.isReadyForDisplay && session.player === view.playerLayer.player
            session.surfaceDisplayChanged(ready)
        }
        updatePiPAvailability()
        #if targetEnvironment(macCatalyst) || os(tvOS)
        updateSharpen()
        #endif
    }

    #if targetEnvironment(macCatalyst) || os(tvOS)
    /// Mac/tvOS sharpening overlay state, driven from PlayerSurfaceView. Amount 0 (or
    /// PiP / background-audio detach) removes the video output entirely, so the
    /// native AVPlayerLayer path carries zero extra cost.
    func setSharpen(amount: Double, aspectMode: PlayerAspectMode, videoSize: CGSize, upscale: Bool = false) {
        sharpenAmount = amount
        upscaleEnabled = upscale
        sharpenAspectMode = aspectMode
        sharpenVideoSize = videoSize
        updateSharpen()
    }

    private func observeSharpenItem(of player: AVPlayer?) {
        sharpenItemObservation = player?.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateSharpen() }
        }
    }

    private func updateSharpen() {
        let player = session?.player
        let item = player?.currentItem
        let active = sharpenAmount > 0 && !sharpenUnavailable && videoLayerAttached
            && !pipActive && !pipStarting && player != nil && item != nil
        guard active, let player, let item else {
            teardownSharpen()
            return
        }
        if sharpenView == nil {
            let overlay = SharpenMetalView()
            guard overlay.isUsable else {
                sharpenUnavailable = true
                return
            }
            overlay.onFailure = { [weak self] in
                guard let self else { return }
                self.sharpenUnavailable = true
                self.teardownSharpen()
            }
            #if os(tvOS)
            overlay.enhanceColor = true
            #endif
            overlay.frame = view.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(overlay)
            sharpenView = overlay
        }
        guard let overlay = sharpenView else { return }
        if sharpenItem !== item || sharpenOutput == nil {
            if let sharpenOutput, let sharpenItem { sharpenItem.remove(sharpenOutput) }
            let output = AVPlayerItemVideoOutput(outputSettings: [
                // NV12 as decoded; the sharpen shader converts BT.709 to RGB,
                // avoiding a full-frame BGRA conversion every frame.
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
            item.add(output)
            sharpenOutput = output
            sharpenItem = item
            loadSharpenRotation(for: item)
        }
        overlay.player = player
        overlay.output = sharpenOutput
        overlay.amount = sharpenAmount
        overlay.upscaleEnabled = upscaleEnabled
        overlay.aspectMode = sharpenAspectMode
        overlay.videoSize = sharpenVideoSize
        overlay.start()
    }

    private func teardownSharpen() {
        sharpenView?.stop()
        sharpenView?.removeFromSuperview()
        sharpenView = nil
        if let sharpenOutput, let sharpenItem { sharpenItem.remove(sharpenOutput) }
        sharpenOutput = nil
        sharpenItem = nil
    }

    private func loadSharpenRotation(for item: AVPlayerItem) {
        Task { @MainActor [weak self, weak item] in
            guard let item,
                  let track = try? await item.asset.loadTracks(withMediaType: .video).first,
                  let transform = try? await track.load(.preferredTransform),
                  let self, self.sharpenItem === item, let overlay = self.sharpenView else { return }
            let degrees = atan2(transform.b, transform.a) * 180 / .pi
            let steps = Int((degrees / 90).rounded())
            overlay.rotationSteps = ((steps % 4) + 4) % 4
        }
    }
    #endif

    private func refreshAutomaticPiP() {
        guard let app = session?.app else { return }
        setAutomaticPiP(app.automaticPictureInPicture && !app.backgroundPlayback)
    }

    private func setAutomaticPiP(_ enabled: Bool) {
        automaticPiPEnabled = enabled
        #if !os(tvOS)
        pip?.canStartPictureInPictureAutomaticallyFromInline = enabled
        #endif
        if enabled {
            _ = preparePiPController()
        } else if !pipStarting && !pipActive {
            // AVKit's inline flag alone does not veto automatic entry for all layouts.
            releasePiPController()
        }
        updatePiPAvailability()
    }

    private func preparePiPController() -> AVPictureInPictureController? {
        if let pip { return pip }
        guard pipSupported, let controller = AVPictureInPictureController(playerLayer: view.playerLayer) else { return nil }
        controller.delegate = self
        #if !os(tvOS)
        controller.canStartPictureInPictureAutomaticallyFromInline = automaticPiPEnabled
        #endif
        pip = controller
        pipObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] controller, _ in
            Task { @MainActor [weak controller] in
                guard let self, let controller, self.pip === controller else { return }
                self.updatePiPAvailability()
                self.startManualPiPIfPossible(controller)
            }
        }
        return controller
    }

    private func releasePiPController() {
        pipObservation = nil
        pip?.delegate = nil
        pip?.contentSource = nil
        pip = nil
    }

    private func updatePiPAvailability() {
        // In manual mode the button must be usable before a controller is registered with AVKit.
        let layer = view.playerLayer
        let possible = pipActive || (pip?.isPictureInPicturePossible ?? (pipSupported && layer.player != nil && layer.isReadyForDisplay))
        if pipPossible != possible { pipPossible = possible }
    }

    func startPictureInPicture() {
        guard pipPossible, !pipStarting, !pipActive, let controller = preparePiPController() else { return }
        pipStarting = true
        #if targetEnvironment(macCatalyst) || os(tvOS)
        updateSharpen() // PiP renders from the native layer; drop the overlay first
        #endif
        manualPiPWaitingForAvailability = true
        // A new controller may report readiness later. Release it if AVKit never starts the transition.
        manualPiPStartTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.finishPictureInPicture()
        }
        startManualPiPIfPossible(controller)
    }

    func stopPictureInPicture() { pip?.stopPictureInPicture() }

    private func startManualPiPIfPossible(_ controller: AVPictureInPictureController) {
        guard manualPiPWaitingForAvailability, controller.isPictureInPicturePossible else { return }
        manualPiPWaitingForAvailability = false
        controller.startPictureInPicture()
    }

    private func clearManualPiPRequest() {
        manualPiPWaitingForAvailability = false
        manualPiPStartTimeout?.cancel()
        manualPiPStartTimeout = nil
    }

    private func finishPictureInPicture() {
        clearManualPiPRequest()
        pipStarting = false
        if pipActive {
            pipActive = false
            session?.setPictureInPicture(false)
        }
        if !automaticPiPEnabled { releasePiPController() }
        updatePiPAvailability()
        #if targetEnvironment(macCatalyst) || os(tvOS)
        updateSharpen()
        #endif
        if UIApplication.shared.applicationState == .background { closedInBackground?() }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller, self.pip === controller else { return }
            self.clearManualPiPRequest()
            self.pipStarting = true
            #if targetEnvironment(macCatalyst) || os(tvOS)
            self.updateSharpen()
            #endif
        }
    }
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller, self.pip === controller else { return }
            self.clearManualPiPRequest()
            self.pipStarting = false; self.pipActive = true
            self.session?.setPictureInPicture(true)
            self.updatePiPAvailability()
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller, self.pip === controller else { return }
            self.finishPictureInPicture()
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor [weak self, weak controller] in
            guard let self, let controller, self.pip === controller else { return }
            self.finishPictureInPicture()
        }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        // The player screen stays presented underneath, so there is nothing to rebuild.
        completionHandler(true)
    }
}

final class PlayerLayerHost: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

private extension PlayerAspectMode {
    var videoGravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .zoom: return .resizeAspectFill
        case .fill: return .resize
        }
    }
}

/// A layer of its own per player, for the home feed's previews.
struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let aspectMode: PlayerAspectMode
    let onFirstFrame: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onFirstFrame) }
    private var gravity: AVLayerVideoGravity { aspectMode.videoGravity }
    func makeUIView(context: Context) -> PlayerLayerHost {
        let view = PlayerLayerHost()
        view.clipsToBounds = true
        view.playerLayer.videoGravity = gravity
        view.playerLayer.player = player
        context.coordinator.observation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak coordinator = context.coordinator] layer, _ in if layer.isReadyForDisplay { DispatchQueue.main.async { coordinator?.ready() } } }
        return view
    }
    func updateUIView(_ uiView: PlayerLayerHost, context: Context) {
        if uiView.playerLayer.videoGravity != gravity { uiView.playerLayer.videoGravity = gravity }
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }
    static func dismantleUIView(_ uiView: PlayerLayerHost, coordinator: Coordinator) {
        coordinator.observation = nil
        uiView.playerLayer.player = nil
    }
    final class Coordinator { var observation: NSKeyValueObservation?; private var sent = false; let callback: () -> Void; init(_ callback: @escaping () -> Void) { self.callback = callback }; func ready() { guard !sent else { return }; sent = true; callback() } }
}

struct PlayerSurfaceView: UIViewRepresentable {
    let surface: PlayerSurface
    let aspectMode: PlayerAspectMode
    var sharpenAmount: Double = 0
    var upscaleEnabled = false
    var videoSize: CGSize = .zero
    func makeUIView(context: Context) -> PlayerLayerHost {
        #if targetEnvironment(macCatalyst) || os(tvOS)
        surface.setSharpen(amount: sharpenAmount, aspectMode: aspectMode, videoSize: videoSize, upscale: upscaleEnabled)
        #endif
        return surface.view
    }
    func updateUIView(_ uiView: PlayerLayerHost, context: Context) {
        let gravity = aspectMode.videoGravity
        if uiView.playerLayer.videoGravity != gravity { uiView.playerLayer.videoGravity = gravity }
        #if targetEnvironment(macCatalyst) || os(tvOS)
        surface.setSharpen(amount: sharpenAmount, aspectMode: aspectMode, videoSize: videoSize, upscale: upscaleEnabled)
        #endif
    }
}

#if os(tvOS)
/// tvOS 固定横屏，无方向锁定；保留同名 API 让播放页代码不分叉。
struct UIInterfaceOrientationMask: OptionSet, Equatable {
    let rawValue: Int
    static let portrait = UIInterfaceOrientationMask(rawValue: 1)
    static let landscape = UIInterfaceOrientationMask(rawValue: 2)
    static let allButUpsideDown = UIInterfaceOrientationMask(rawValue: 3)
}
@MainActor
enum InterfaceOrientationLock {
    static let free: UIInterfaceOrientationMask = .allButUpsideDown
    private(set) static var mask: UIInterfaceOrientationMask = free
    static func lock(_ mask: UIInterfaceOrientationMask, rotate: Bool) { self.mask = mask }
}
final class HongguoAppDelegate: NSObject, UIApplicationDelegate {}
#else
/// The app follows the phone's rotation except while the player locks it: 全屏观看 holds landscape, and leaving
/// full screen holds portrait until the player closes.
@MainActor
enum InterfaceOrientationLock {
    static let free: UIInterfaceOrientationMask = .allButUpsideDown
    private(set) static var mask: UIInterfaceOrientationMask = free

    static func lock(_ mask: UIInterfaceOrientationMask, rotate: Bool) {
        self.mask = mask
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller { current.setNeedsUpdateOfSupportedInterfaceOrientations(); controller = current.presentedViewController }
        }
        if rotate { scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in } }
    }
}

final class HongguoAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { InterfaceOrientationLock.mask }
    }
}
#endif
