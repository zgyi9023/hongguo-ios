// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import Foundation

/// 背景音压低档位。`ai` 为预留的神经增强档：DeepFilterNet3 spike 结论是
/// 压制过强（停顿段 BGM 近乎抹除、对白电平约 -3dB、单声道化），未达可发
/// 质量，本版模型未并入，选 AI 时降级为 DSP 强档并在设置里明示。
enum BackgroundDuckingMode: String, CaseIterable, Identifiable {
    case auto, off, weak, strong, ai
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "自动"
        case .off: return "关"
        case .weak: return "弱"
        case .strong: return "强"
        case .ai: return "AI增强"
        }
    }
    /// 播放菜单里的短标签。
    var shortLabel: String {
        switch self {
        case .auto: return "背景音·自动"
        case .off: return "背景音·关"
        case .weak: return "背景音·弱"
        case .strong: return "背景音·强"
        case .ai: return "背景音·AI"
        }
    }
}

/// 实际生效档位（自动/AI 已解析）。关 = tap 内完全跳过，零开销。
enum BackgroundDuckingEffective: Int {
    case off = 0, weak = 1, strong = 2
}

enum BackgroundDuckingResolver {
    /// AI 模型未就绪时的降级提示（设置页与菜单共用）。
    static let aiFallbackNotice = "AI增强模型未就绪，已降级为强档（DSP）"

    /// 按设备性能解析自动档：Apple TV 4K / Mac 等高性能设备用强档，
    /// 低性能设备用弱档 DSP。AI 档当前一律降级强档并给出提示。
    static func resolve(mode: BackgroundDuckingMode,
                        processorCount: Int = ProcessInfo.processInfo.processorCount,
                        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory)
        -> (effective: BackgroundDuckingEffective, notice: String?) {
        switch mode {
        case .off: return (.off, nil)
        case .weak: return (.weak, nil)
        case .strong: return (.strong, nil)
        case .ai: return (.strong, aiFallbackNotice)
        case .auto:
            let highPerformance = processorCount >= 6 || physicalMemory >= 8 << 30
            return highPerformance ? (.strong, aiFallbackNotice) : (.weak, nil)
        }
    }
}

/// UI 线程写、音频 tap 实时回调读的共享生效档位。锁只护一个整数，
/// 回调每 buffer 读一次，争用可忽略。
final class BackgroundDuckingState {
    static let shared = BackgroundDuckingState()
    private let lock = NSLock()
    private var effective: BackgroundDuckingEffective = .off

    func set(_ next: BackgroundDuckingEffective) {
        lock.lock(); effective = next; lock.unlock()
    }
    func current() -> BackgroundDuckingEffective {
        lock.lock(); defer { lock.unlock() }
        return effective
    }
}

/// Mid/Side + 谱中心掩膜背景音压低（STFT 1024 / hop 256，48kHz 时帧长
/// 约 21ms、算法延迟 768 采样约 16ms）。对白多在声像中心、BGM 多为宽
/// 立体声：按每频点中心能量占比生成掩膜同时作用于 Mid/Side，Side 再
/// 额外收窄；80–100Hz 高通压中心低音，300–3400Hz 对白频段轻提。
/// 合成对白+BGM 实测（48kHz）：弱档 BGM 约 -6.5dB、强档约 -8.5dB，
/// 之后接已有响度限幅补电平。所有缓冲预分配，回调内不分配内存。
final class BackgroundDuckingProcessor {
    static let fftSize = 1024
    static let hop = 256
    /// 算法延迟（采样）：输出比输入晚 fftSize-hop。
    static let latencySamples = fftSize - hop

    private struct Params {
        let floor: Float      // 中心掩膜下限
        let power: Float      // 中心占比指数
        let sideFactor: Float // Side 额外收窄
        let presence: Float   // 对白频段增益
        let lowDuck: Float    // 180Hz 以下额外压低
        static let weak = Params(floor: 0.22, power: 2.5, sideFactor: 0.58, presence: 1.14, lowDuck: 0.68)
        static let strong = Params(floor: 0.12, power: 3.0, sideFactor: 0.42, presence: 1.22, lowDuck: 0.52)
    }

    private let sampleRate: Double
    private let mono: Bool
    private let fftSetup: FFTSetup?
    private let window: [Float]
    private let highPass: [Float]   // 513 bins
    private let presenceBand: [Float]
    private let lowBand: [Float]    // 0...1 形状，乘 lowDuck 插值

    private var inL = [Float](repeating: 0, count: fftSize)
    private var inR = [Float](repeating: 0, count: fftSize)
    private var olaL = [Float](repeating: 0, count: fftSize)
    private var olaR = [Float](repeating: 0, count: fftSize)
    private var olaNorm = [Float](repeating: 0, count: fftSize)
    private var midRe = [Float](repeating: 0, count: fftSize)
    private var midIm = [Float](repeating: 0, count: fftSize)
    private var sideRe = [Float](repeating: 0, count: fftSize)
    private var sideIm = [Float](repeating: 0, count: fftSize)
    private var gainMid = [Float](repeating: 1, count: fftSize / 2 + 1)
    private var gainSide = [Float](repeating: 1, count: fftSize / 2 + 1)
    private var activity: Float = 0

    // 输入/输出环形队列（交织立体声），容量 16384 帧。
    private var inRing = [Float](repeating: 0, count: 16384 * 2)
    private var outRing = [Float](repeating: 0, count: 16384 * 2)
    private var inHead = 0, inCount = 0
    private var outHead = 0, outCount = 0

    private var dryScratch = [Float](repeating: 0, count: 2048 * 2)
    private var wetScratch = [Float](repeating: 0, count: 2048 * 2)
    /// 干/湿混合 0...1，档位切换时 10ms 斜坡，避免咔哒声。
    private var mix: Float = 0
    private var lastEffective: BackgroundDuckingEffective = .off

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        mono = channels == 1
        fftSetup = (sampleRate >= 8000 && sampleRate <= 192_000)
            ? vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2)) : nil
        let n = Self.fftSize
        window = (0..<n).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(n)) }
        var hp = [Float](repeating: 0, count: n / 2 + 1)
        var band = [Float](repeating: 0, count: n / 2 + 1)
        var low = [Float](repeating: 0, count: n / 2 + 1)
        for bin in 0...n / 2 {
            let f = Float(bin) * Float(sampleRate) / Float(n)
            hp[bin] = bin == 0 ? 0 : 1 / sqrt(1 + pow(90 / max(f, 1), 4))
            if f < 200 { band[bin] = 0 }
            else if f < 400 { band[bin] = 0.5 - 0.5 * cos(.pi * (f - 200) / 200) }
            else if f <= 3000 { band[bin] = 1 }
            else if f < 4500 { band[bin] = 0.5 + 0.5 * cos(.pi * (f - 3000) / 1500) }
            if f < 180 { low[bin] = 1 }
            else if f < 320 { low[bin] = 1 - (f - 180) / 140 }
        }
        highPass = hp; presenceBand = band; lowBand = low
    }

    deinit { if let fftSetup { vDSP_destroy_fftsetup(fftSetup) } }

    var isIdle: Bool { mix == 0 && lastEffective == .off }

    func reset() {
        for i in inL.indices { inL[i] = 0; inR[i] = 0; olaL[i] = 0; olaR[i] = 0; olaNorm[i] = 0 }
        for i in gainMid.indices { gainMid[i] = 1; gainSide[i] = 1 }
        inHead = 0; inCount = 0; outHead = 0; outCount = 0
        activity = 0
    }

    /// 就地处理交织（或 planar，right 非空时）Float PCM。
    func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int,
                 right: UnsafeMutablePointer<Float>?, effective: BackgroundDuckingEffective) {
        guard fftSetup != nil, frames > 0 else { return }
        if effective != lastEffective {
            if lastEffective == .off { reset() }
            lastEffective = effective
        }
        if effective == .off && mix == 0 { return }
        let params = effective == .weak ? Params.weak : Params.strong
        let stride = right == nil ? channels : 1
        let other = right ?? samples.advanced(by: channels - 1)
        var offset = 0
        while offset < frames {
            let chunk = min(2048, frames - offset)
            for i in 0..<chunk {
                let l = samples[(offset + i) * stride]
                let r = channels == 2 ? other[(offset + i) * stride] : l
                dryScratch[i * 2] = l; dryScratch[i * 2 + 1] = r
                pushIn(l, r)
            }
            while inCount >= Self.hop { runFrame(params: params) }
            for i in 0..<chunk {
                let (l, r) = popOut()
                wetScratch[i * 2] = l; wetScratch[i * 2 + 1] = r
            }
            let target: Float = effective == .off ? 0 : 1
            let rampStep = Float(1.0 / max(1.0, sampleRate * 0.010))
            for i in 0..<chunk {
                if mix < target { mix = min(target, mix + rampStep) }
                else if mix > target { mix = max(target, mix - rampStep) }
                let l = dryScratch[i * 2] * (1 - mix) + wetScratch[i * 2] * mix
                let r = dryScratch[i * 2 + 1] * (1 - mix) + wetScratch[i * 2 + 1] * mix
                samples[(offset + i) * stride] = l
                if channels == 2 { other[(offset + i) * stride] = r }
            }
            offset += chunk
        }
    }

    private func pushIn(_ l: Float, _ r: Float) {
        guard inCount < 16384 else { return }
        let idx = ((inHead + inCount) % 16384) * 2
        inRing[idx] = l; inRing[idx + 1] = r
        inCount += 1
    }
    private func popIn() -> (Float, Float) {
        let idx = inHead * 2
        let pair = (inRing[idx], inRing[idx + 1])
        inHead = (inHead + 1) % 16384; inCount -= 1
        return pair
    }
    private func pushOut(_ l: Float, _ r: Float) {
        guard outCount < 16384 else { return }
        let idx = ((outHead + outCount) % 16384) * 2
        outRing[idx] = l; outRing[idx + 1] = r
        outCount += 1
    }
    private func popOut() -> (Float, Float) {
        guard outCount > 0 else { return (0, 0) }
        let idx = outHead * 2
        let pair = (outRing[idx], outRing[idx + 1])
        outHead = (outHead + 1) % 16384; outCount -= 1
        return pair
    }

    private func runFrame(params: Params) {
        let n = Self.fftSize, hop = Self.hop
        inL.withUnsafeMutableBufferPointer { memmove($0.baseAddress!, $0.baseAddress! + hop, (n - hop) * 4) }
        inR.withUnsafeMutableBufferPointer { memmove($0.baseAddress!, $0.baseAddress! + hop, (n - hop) * 4) }
        for i in 0..<hop {
            let (l, r) = popIn()
            inL[n - hop + i] = l; inR[n - hop + i] = r
        }
        for i in 0..<n {
            midRe[i] = (inL[i] + inR[i]) * 0.5 * window[i]; midIm[i] = 0
            sideRe[i] = (inL[i] - inR[i]) * 0.5 * window[i]; sideIm[i] = 0
        }
        fft(&midRe, &midIm, forward: true)
        fft(&sideRe, &sideIm, forward: true)

        // 对白活动度：300–3400Hz 能量加权中心占比。音乐段少压，保氛围。
        var weightedCenter: Float = 0, weightedTotal: Float = 0
        let binHz = Float(sampleRate) / Float(n)
        for bin in 0...n / 2 {
            let pM = midRe[bin] * midRe[bin] + midIm[bin] * midIm[bin]
            let pS = sideRe[bin] * sideRe[bin] + sideIm[bin] * sideIm[bin]
            let f = Float(bin) * binHz
            if f >= 300 && f <= 3400 {
                weightedCenter += pM
                weightedTotal += pM + pS
            }
            let center = pM / (pM + pS + 1e-12)
            // 活动度在整帧算完才更新，这里先用上一帧的 duck 系数缩放掩膜。
            let duck = 0.5 + 0.5 * activity
            let scaledMid: Float, scaledSide: Float
            if mono {
                // 单声道无法分离中心/两侧，只做高通+对白频段轻提。
                scaledMid = (1 + (params.presence - 1) * presenceBand[bin]) * highPass[bin]
                scaledSide = 0
            } else {
                let mask = params.floor + (1 - params.floor) * pow(center, params.power)
                let duckedMask = 1 - (1 - mask) * duck
                scaledMid = duckedMask * (1 + (params.presence - 1) * presenceBand[bin])
                    * (1 - (1 - params.lowDuck) * lowBand[bin]) * highPass[bin]
                scaledSide = duckedMask * (1 - (1 - params.sideFactor) * duck) * highPass[bin]
            }
            gainMid[bin] += (scaledMid - gainMid[bin]) * (scaledMid < gainMid[bin] ? 0.5 : 0.10)
            gainSide[bin] += (scaledSide - gainSide[bin]) * (scaledSide < gainSide[bin] ? 0.5 : 0.10)
        }
        if weightedTotal > 1e-9 {
            let ratio = weightedCenter / weightedTotal
            let target = min(1, max(0, (ratio - 0.45) / 0.35))
            activity += (target - activity) * (target > activity ? 0.3 : 0.05)
        }

        for bin in 0..<n {
            let g = bin <= n / 2 ? bin : n - bin
            midRe[bin] *= gainMid[g]; midIm[bin] *= gainMid[g]
            sideRe[bin] *= gainSide[g]; sideIm[bin] *= gainSide[g]
        }
        fft(&midRe, &midIm, forward: false)
        fft(&sideRe, &sideIm, forward: false)
        let scale = Float(1) / Float(n)
        for i in 0..<n {
            let m = midRe[i] * scale, s = sideRe[i] * scale
            olaL[i] += (m + s) * window[i]
            olaR[i] += (m - s) * window[i]
            olaNorm[i] += window[i] * window[i]
        }
        for i in 0..<hop {
            let norm = max(olaNorm[i], 1e-6)
            pushOut(olaL[i] / norm, olaR[i] / norm)
        }
        olaL.withUnsafeMutableBufferPointer { memmove($0.baseAddress!, $0.baseAddress! + hop, (n - hop) * 4) }
        olaR.withUnsafeMutableBufferPointer { memmove($0.baseAddress!, $0.baseAddress! + hop, (n - hop) * 4) }
        olaNorm.withUnsafeMutableBufferPointer { memmove($0.baseAddress!, $0.baseAddress! + hop, (n - hop) * 4) }
        for i in (n - hop)..<n { olaL[i] = 0; olaR[i] = 0; olaNorm[i] = 0 }
    }

    private func fft(_ re: inout [Float], _ im: inout [Float], forward: Bool) {
        guard let fftSetup else { return }
        re.withUnsafeMutableBufferPointer { reBuf in
            im.withUnsafeMutableBufferPointer { imBuf in
                var split = DSPSplitComplex(realp: reBuf.baseAddress!, imagp: imBuf.baseAddress!)
                vDSP_fft_zip(fftSetup, &split, 1, 10,
                             FFTDirection(forward ? kFFTDirection_Forward : kFFTDirection_Inverse))
            }
        }
    }
}
