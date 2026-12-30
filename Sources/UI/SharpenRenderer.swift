// SPDX-License-Identifier: GPL-3.0-only
#if targetEnvironment(macCatalyst) || os(tvOS)
import AVFoundation
import CoreImage
import Metal
#if os(tvOS) && !targetEnvironment(simulator)
import MetalFX
#endif
import QuartzCore
import UIKit

/// Mac/tvOS sharpening overlay: AVPlayerItemVideoOutput frames rendered through a
/// luma unsharp-mask Metal shader, sitting above AVPlayerLayer (which stays in
/// place for PiP and first-frame detection) and below the danmaku overlay.
/// Created only while sharpening is on; amount 0 never attaches a video output.
@MainActor
final class SharpenMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    /// Slider value 0...100. Shader amount is derived from it.
    var amount: Double = 0 { didSet { if amount != oldValue { needsRedraw = true } } }
    var aspectMode: PlayerAspectMode = .fit { didSet { if aspectMode != oldValue { needsRedraw = true } } }
    /// Display size of the video (presentationSize, rotation applied); drives aspect math.
    var videoSize: CGSize = .zero { didSet { if videoSize != oldValue { needsRedraw = true } } }
    /// Clockwise rotation steps (0...3) the coded frame needs for display.
    var rotationSteps: Int = 0 { didSet { if rotationSteps != oldValue { needsRedraw = true } } }
    /// Called once if Metal setup or frame delivery fails, so the surface can
    /// detach the output and fall back to the native layer for good.
    var onFailure: (() -> Void)?
    /// tvOS extra: soft-threshold detail (avoid amplifying low-bitrate block
    /// noise). No saturation tweak: sharpening must not shift color. Off on Mac.
    var enhanceColor = false { didSet { if enhanceColor != oldValue { needsRedraw = true } } }
    /// tvOS MetalFX spatial upscale to the display video rect. Falls back to
    /// plain sharpening when unsupported or when the rect is not larger than
    /// the source. Only the fit aspect mode takes this path.
    var upscaleEnabled = false { didSet { if upscaleEnabled != oldValue { needsRedraw = true } } }

    weak var player: AVPlayer?
    weak var output: AVPlayerItemVideoOutput?

    private let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private var textureCache: CVMetalTextureCache?
    private var displayLink: CADisplayLink?
    private var lastBuffer: CVPixelBuffer?
    private var lastRenderedTime: CMTime = .invalid
    private var needsRedraw = true
    private var hasPresented = false
    private var emptyFramesWhilePlaying = 0
    private var tickCount = 0
    private var failed = false
    #if os(tvOS) && !targetEnvironment(simulator)
    private var upscaleFailed = false
    private var upscaleKey = ""
    private var upscaleSourceTex: MTLTexture?
    private var upscaleDestTex: MTLTexture?
    // MetalFX reached tvOS only in 27.2; older systems fall back to sharpening.
    // Boxed as AnyObject: stored properties cannot carry @available.
    private var spatialScalerBox: AnyObject?
    #endif
    #if DEBUG
    private var abExported = false
    #endif

    private struct Uniforms {
        var uvScaleOffset: SIMD4<Float>   // scale.x, scale.y, offset.x, offset.y
        var texelAmountRadius: SIMD4<Float> // texel.x, texel.y, amount, radiusTexels
        var rotation: SIMD4<Float>        // cos, sin, formatMode (0 BGRA, 1 NV12 limited, 2 NV12 full), enhance
        var colorMatrix: SIMD4<Float>     // Kr, Kb, unused, unused (from YCbCr matrix attachment)
    }

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        queue = device?.makeCommandQueue()
        pipeline = device.flatMap { Self.makePipeline(device: $0) }
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = true
        backgroundColor = .black
        isHidden = true // until the first sharpened frame is on screen
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        if let device {
            var cache: CVMetalTextureCache?
            CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
            textureCache = cache
        }
        if device == nil || queue == nil || pipeline == nil || textureCache == nil {
            failed = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var isUsable: Bool { !failed }

    func start() {
        guard !failed, displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(view: self), selector: #selector(DisplayLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var scale = window?.screen.scale ?? traitCollection.displayScale
        #if os(tvOS)
        // Render at native output scale (3840 wide on 4K). The old 1920 cap
        // downsampled vertical video to ~608px wide before the compositor
        // upscaled it back, throwing away source detail; the sharpen shader
        // costs ~0.2ms/frame at full size on M1-class GPUs.
        if bounds.width > 0 { scale = min(scale, 3840 / bounds.width) }
        #endif
        let size = CGSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            metalLayer.contentsScale = scale
            needsRedraw = true
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { setNeedsLayout(); needsRedraw = true }
    }

    private func tick() {
        guard !failed, bounds.width > 1, bounds.height > 1, let output, let player else { return }
        tickCount += 1
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        var buffer: CVPixelBuffer?
        if output.hasNewPixelBuffer(forItemTime: itemTime) {
            buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        } else if player.rate == 0, tickCount % 15 == 0,
                  !lastRenderedTime.isValid || abs(CMTimeGetSeconds(itemTime - lastRenderedTime)) > 0.04 {
            // Paused seek: the output may not flag the new frame as "new".
            buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        }
        if let buffer {
            lastBuffer = buffer
            lastRenderedTime = itemTime
            emptyFramesWhilePlaying = 0
            render(buffer, amount: shaderAmount)
            #if DEBUG
            exportABIfRequested(buffer, at: itemTime)
            #endif
        } else {
            if player.rate != 0, hasPresented {
                emptyFramesWhilePlaying += 1
                if emptyFramesWhilePlaying > 240 { // ~4s of no frames while playing: give up to native layer
                    failed = true
                    stop()
                    isHidden = true
                    onFailure?()
                    return
                }
            }
            if needsRedraw, let lastBuffer {
                render(lastBuffer, amount: shaderAmount)
            }
        }
        needsRedraw = false
    }

    private var shaderAmount: Float {
        Float(min(max(amount, 0), 100) / 100) * 1.1
    }

    private func uniforms(sourceWidth: Int, sourceHeight: Int, amount: Float, formatMode: Float, kr: Float, kb: Float, targetAspect: CGFloat? = nil) -> Uniforms {
        let viewAspect = targetAspect ?? (bounds.height > 0 ? bounds.width / bounds.height : 1)
        var videoAspect: CGFloat
        if videoSize.width > 0, videoSize.height > 0 {
            videoAspect = videoSize.width / videoSize.height
        } else if sourceHeight > 0 {
            videoAspect = rotationSteps % 2 == 1
                ? CGFloat(sourceHeight) / CGFloat(sourceWidth)
                : CGFloat(sourceWidth) / CGFloat(sourceHeight)
        } else {
            videoAspect = viewAspect
        }
        var scale = SIMD2<Float>(1, 1)
        var offset = SIMD2<Float>(0, 0)
        if aspectMode != .fill, viewAspect > 0, videoAspect > 0 {
            // fit: sample window larger than the frame on one axis (shader paints
            // black outside); zoom: sample window smaller (crop). They are inverses.
            let ratio = Float(viewAspect / videoAspect)
            let fitScale = ratio > 1 ? SIMD2<Float>(ratio, 1) : SIMD2<Float>(1, 1 / ratio)
            scale = aspectMode == .fit ? fitScale : SIMD2<Float>(1 / fitScale.x, 1 / fitScale.y)
            offset = SIMD2<Float>((1 - scale.x) / 2, (1 - scale.y) / 2)
        }
        // Sampling must undo the display rotation: rotate UVs by -steps * 90°.
        let angle = -Double(rotationSteps) * Double.pi / 2
        return Uniforms(
            uvScaleOffset: SIMD4(scale.x, scale.y, offset.x, offset.y),
            texelAmountRadius: SIMD4(1 / Float(max(sourceWidth, 1)), 1 / Float(max(sourceHeight, 1)), amount, 1.4),
            rotation: SIMD4(Float(cos(angle)), Float(sin(angle)), formatMode, enhanceColor ? 1 : 0),
            colorMatrix: SIMD4(kr, kb, 0, 0))
    }

    private func render(_ buffer: CVPixelBuffer, amount: Float) {
        guard let drawable = metalLayer.nextDrawable() else { return }
        #if os(tvOS) && !targetEnvironment(simulator)
        if upscaleEnabled, aspectMode == .fit, !upscaleFailed,
           renderUpscaled(buffer, amount: amount, into: drawable) {
            if !hasPresented { hasPresented = true; isHidden = false }
            return
        }
        #endif
        guard let commandBuffer = render(buffer, amount: amount, into: drawable.texture) else { return }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        if !hasPresented {
            hasPresented = true
            isHidden = false
        }
    }

    /// Renders one frame into an existing texture; returns the command buffer so
    /// offscreen callers can wait for completion.
    @discardableResult
    private func render(_ buffer: CVPixelBuffer, amount: Float, into target: MTLTexture, targetAspect: CGFloat? = nil) -> MTLCommandBuffer? {
        guard let queue, let pipeline, let textureCache else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        // NV12 straight from the decoder avoids a full-frame BGRA conversion;
        // the shader does YUV->RGB per the buffer's matrix attachment. BGRA stays as a fallback format.
        let format = CVPixelBufferGetPixelFormatType(buffer)
        // Honor the stream's YCbCr matrix instead of assuming BT.709.
        var kr: Float = 0.2126, kb: Float = 0.0722 // BT.709 default
        if let matrix = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String {
            if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) { kr = 0.299; kb = 0.114 }
            else if matrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String) { kr = 0.2627; kb = 0.0593 }
        }
        let formatMode: Float
        var planeTextures: [MTLTexture] = []
        var cvTextures: [CVMetalTexture] = []
        if format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
            formatMode = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? 2 : 1
            for (plane, pixelFormat) in [(0, MTLPixelFormat.r8Unorm), (1, MTLPixelFormat.rg8Unorm)] {
                var cvTexture: CVMetalTexture?
                let status = CVMetalTextureCacheCreateTextureFromImage(
                    nil, textureCache, buffer, nil, pixelFormat,
                    CVPixelBufferGetWidthOfPlane(buffer, plane),
                    CVPixelBufferGetHeightOfPlane(buffer, plane), plane, &cvTexture)
                guard status == kCVReturnSuccess, let cvTexture,
                      let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
                cvTextures.append(cvTexture)
                planeTextures.append(texture)
            }
        } else {
            formatMode = 0
            var cvTexture: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil, textureCache, buffer, nil, .bgra8Unorm, width, height, 0, &cvTexture)
            guard status == kCVReturnSuccess, let cvTexture,
                  let texture = CVMetalTextureGetTexture(cvTexture) else { return nil }
            cvTextures.append(cvTexture)
            planeTextures.append(texture)
        }
        _ = cvTextures // keep CV wrappers alive until encoding is done
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        descriptor.colorAttachments[0].storeAction = .store
        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else { return nil }
        var uniforms = uniforms(sourceWidth: width, sourceHeight: height, amount: amount, formatMode: formatMode, kr: kr, kb: kb, targetAspect: targetAspect)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(planeTextures[0], index: 0)
        encoder.setFragmentTexture(planeTextures.count > 1 ? planeTextures[1] : planeTextures[0], index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return commandBuffer
    }


    #if os(tvOS) && !targetEnvironment(simulator)
    /// MetalFX path: sharpen at source size into an intermediate, spatial-
    /// upscale to the on-screen video rect, blit into the drawable. Returns
    /// false (caller falls back to plain sharpening) when unsupported, when
    /// the rect is not larger than the source, or on any setup failure.
    private func renderUpscaled(_ buffer: CVPixelBuffer, amount: Float, into drawable: CAMetalDrawable) -> Bool {
        guard #available(tvOS 27.2, *), let device, let queue else { return false }
        let codedW = CVPixelBufferGetWidth(buffer), codedH = CVPixelBufferGetHeight(buffer)
        let srcW = rotationSteps % 2 == 1 ? codedH : codedW
        let srcH = rotationSteps % 2 == 1 ? codedW : codedH
        let dw = drawable.texture.width, dh = drawable.texture.height
        guard srcW > 0, srcH > 0, dw > 0, dh > 0 else { return false }
        let videoAspect = CGFloat(srcW) / CGFloat(srcH)
        var rectW = dw, rectH = Int((CGFloat(dw) / videoAspect).rounded())
        if rectH > dh { rectH = dh; rectW = Int((CGFloat(dh) * videoAspect).rounded()) }
        // No upscale benefit when the rect is not meaningfully larger.
        guard CGFloat(rectW) > CGFloat(srcW) * 1.02 else { return false }
        let key = "\(srcW)x\(srcH)->\(rectW)x\(rectH)"
        if key != upscaleKey || spatialScalerBox == nil {
            guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { upscaleFailed = true; return false }
            func tex(_ w: Int, _ h: Int) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
                d.usage = [.shaderRead, .shaderWrite, .renderTarget]
                d.storageMode = .private
                return device.makeTexture(descriptor: d)
            }
            let desc = MTLFXSpatialScalerDescriptor()
            desc.inputWidth = srcW; desc.inputHeight = srcH
            desc.outputWidth = rectW; desc.outputHeight = rectH
            desc.colorTextureFormat = .bgra8Unorm
            desc.outputTextureFormat = .bgra8Unorm
            desc.colorProcessingMode = .perceptual
            guard let a = tex(srcW, srcH), let b = tex(rectW, rectH),
                  let scaler = desc.makeSpatialScaler(device: device) else { upscaleFailed = true; return false }
            upscaleSourceTex = a; upscaleDestTex = b; spatialScalerBox = scaler; upscaleKey = key
        }
        guard let a = upscaleSourceTex, let b = upscaleDestTex, let scaler = spatialScalerBox as? MTLFXSpatialScaler,
              // MetalFX already crisps edges; halve sharpening to avoid ringing.
              let pass1 = render(buffer, amount: amount * 0.5, into: a, targetAspect: videoAspect)
        else { upscaleFailed = true; return false }
        pass1.commit()
        scaler.colorTexture = a
        scaler.outputTexture = b
        guard let cb2 = queue.makeCommandBuffer() else { return false }
        scaler.encode(commandBuffer: cb2)
        cb2.commit()
        // Clear drawable to black, then blit the upscaled rect centered.
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        rp.colorAttachments[0].storeAction = .store
        guard let cb3 = queue.makeCommandBuffer(),
              let enc = cb3.makeRenderCommandEncoder(descriptor: rp) else { return false }
        enc.endEncoding()
        guard let blit = cb3.makeBlitCommandEncoder() else { return false }
        blit.copy(from: b, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: rectW, height: rectH, depth: 1),
                  to: drawable.texture, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: (dw - rectW) / 2, y: (dh - rectH) / 2, z: 0))
        blit.endEncoding()
        cb3.present(drawable)
        cb3.commit()
        return true
    }
    #endif

    #if DEBUG
    /// HONGSANFANG_DEBUG_SHARPEN_AB=/path/prefix writes prefix-0.png / prefix-<amount>.png /
    /// prefix-80.png from one identical frame at source resolution for A/B comparison.
    private func exportABIfRequested(_ buffer: CVPixelBuffer, at time: CMTime) {
        guard !abExported, let prefix = ProcessInfo.processInfo.environment["HONGSANFANG_DEBUG_SHARPEN_AB"],
              time.seconds > 2.5, let device else { return }
        abExported = true
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let savedBounds = bounds
        // Render at source aspect so the export is the picture itself, no letterbox.
        bounds = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        defer { bounds = savedBounds; needsRedraw = true }
        for value in [0.0, amount, 80.0] {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor),
                  let commandBuffer = render(buffer, amount: Float(value / 100) * 1.1, into: texture) else { continue }
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            texture.getBytes(&bytes, bytesPerRow: width * 4,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                               | CGBitmapInfo.byteOrder32Little.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: false,
                                      intent: .defaultIntent),
                  let destination = CGImageDestinationCreateWithURL(
                      URL(fileURLWithPath: "\(prefix)-\(Int(value)).png") as CFURL, "public.png" as CFString, 1, nil)
            else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
        }
    }
    #endif

    private static func makePipeline(device: MTLDevice) -> MTLRenderPipelineState? {
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Uniforms { float4 uvScaleOffset; float4 texelAmountRadius; float4 rotation; float4 colorMatrix; };
        struct VertexOut { float4 position [[position]]; float2 uv; };
        vertex VertexOut sharpenVertex(uint id [[vertex_id]]) {
            float2 pos = float2((id << 1) & 2, id & 2);
            VertexOut out;
            out.position = float4(pos * 2.0 - 1.0, 0.0, 1.0);
            out.uv = float2(pos.x, 1.0 - pos.y);
            return out;
        }
        float3 sampleFrame(texture2d<float> plane0, texture2d<float> plane1,
                           sampler linearSampler, float2 uv, float formatMode,
                           float kr, float kb) {
            if (formatMode < 0.5) { return plane0.sample(linearSampler, uv).rgb; }
            float y = plane0.sample(linearSampler, uv).r;
            float2 rg = plane1.sample(linearSampler, uv).rg;
            float luma;
            float2 cbcr;
            if (formatMode > 1.5) { // full range
                luma = y;
                cbcr = rg - 128.0 / 255.0;
            } else { // limited (video) range: expand luma AND chroma
                luma = (y - 16.0 / 255.0) * (255.0 / 219.0);
                cbcr = (rg - 128.0 / 255.0) * (255.0 / 224.0);
            }
            float kg = 1.0 - kr - kb;
            float r = luma + 2.0 * (1.0 - kr) * cbcr.y;
            float g = luma - 2.0 * (1.0 - kb) * kb / kg * cbcr.x
                           - 2.0 * (1.0 - kr) * kr / kg * cbcr.y;
            float b = luma + 2.0 * (1.0 - kb) * cbcr.x;
            return float3(r, g, b);
        }
        fragment float4 sharpenFragment(VertexOut in [[stage_in]],
                                        texture2d<float> frame [[texture(0)]],
                                        texture2d<float> chroma [[texture(1)]],
                                        constant Uniforms &u [[buffer(0)]]) {
            constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 uv = in.uv * u.uvScaleOffset.xy + u.uvScaleOffset.zw;
            if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
                return float4(0.0, 0.0, 0.0, 1.0);
            }
            float2 centered = uv - 0.5;
            float2 rotated = float2(centered.x * u.rotation.x - centered.y * u.rotation.y,
                                    centered.x * u.rotation.y + centered.y * u.rotation.x) + 0.5;
            float3 center = sampleFrame(frame, chroma, linearSampler, rotated, u.rotation.z, u.colorMatrix.x, u.colorMatrix.y);
            float amount = u.texelAmountRadius.z;
            if (amount <= 0.001) { return float4(center, 1.0); }
            float2 t = u.texelAmountRadius.xy * u.texelAmountRadius.w;
            float2 d = t * 0.75;
            float3 blur = sampleFrame(frame, chroma, linearSampler, rotated + float2(t.x, 0), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated - float2(t.x, 0), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated + float2(0, t.y), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated - float2(0, t.y), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated + d, u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated - d, u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated + float2(d.x, -d.y), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y)
                        + sampleFrame(frame, chroma, linearSampler, rotated + float2(-d.x, d.y), u.rotation.z, u.colorMatrix.x, u.colorMatrix.y);
            blur /= 8.0;
            float3 weights = float3(u.colorMatrix.x, 1.0 - u.colorMatrix.x - u.colorMatrix.y, u.colorMatrix.y);
            float detail = dot(center, weights) - dot(blur, weights);
            float3 rgb = center + amount * detail;
            if (u.rotation.w > 0.5) {
                // Recompute with soft-thresholded detail so flat-area block
                // noise is not amplified. No saturation tweak: on/off must
                // match in color, only edges get crisper.
                float soft = sign(detail) * max(abs(detail) - 0.004, 0.0);
                rgb = center + amount * soft;
            }
            return float4(clamp(rgb, 0.0, 1.0), 1.0);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil),
              let vertex = library.makeFunction(name: "sharpenVertex"),
              let fragment = library.makeFunction(name: "sharpenFragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var view: SharpenMetalView?
    init(view: SharpenMetalView) { self.view = view }
    @MainActor @objc func tick() { view?.tickFromDisplayLink() }
}

private extension SharpenMetalView {
    func tickFromDisplayLink() { tick() }
}
#endif
