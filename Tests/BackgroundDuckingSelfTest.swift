// SPDX-License-Identifier: GPL-3.0-only
// 背景音压低离线自测：合成中心对白 + 宽立体声 BGM，测弱/强档 BGM 压低量、
// 对白电平变化、关档零改动、自动/AI 解析规则。无音频设备参与。
import Foundation

@main struct BackgroundDuckingSelfTest {
    static let sr = 48000

    static func synth(seconds: Int = 6) -> (voice: [Float], bgmL: [Float], bgmR: [Float], env: [Float]) {
        var rng: UInt64 = 7
        func rand(_ lo: Double, _ hi: Double) -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return lo + (hi - lo) * Double(rng >> 11) / Double(1 << 53)
        }
        let count = seconds * sr
        var env = [Float](repeating: 0, count: count)
        var pos = 0.3
        while pos < Double(seconds) - 0.4 {
            let dur = rand(0.25, 0.7)
            let i0 = Int(pos * Double(sr)), i1 = Int((pos + dur) * Double(sr))
            for i in i0..<min(i1, count) {
                let phase = Float(i - i0) / Float(max(1, i1 - i0))
                env[i] = max(env[i], 0.5 - 0.5 * cos(2 * .pi * phase))
            }
            pos += dur + rand(0.15, 0.5)
        }
        var voice = [Float](repeating: 0, count: count)
        var phase = 0.0
        let phases = (1...11).map { _ in rand(0, 6) }
        for i in 0..<count {
            let t = Double(i) / Double(sr)
            let f0 = 140 + 30 * sin(2 * .pi * 0.7 * t)
            phase += 2 * .pi * f0 / Double(sr)
            var v = 0.0
            for k in 1...11 { v += sin(Double(k) * phase + phases[k - 1]) / Double(k) }
            voice[i] = Float(v) * 0.28 * env[i]
        }
        var bgmL = [Float](repeating: 0, count: count)
        var bgmR = [Float](repeating: 0, count: count)
        let chords: [(Double, Double, Double)] = [(220, 261.6, 329.6), (174.6, 220, 261.6),
                                                  (196, 246.9, 293.7), (164.8, 196, 246.9)]
        for ci in 0..<8 {
            let ch = chords[ci % 4]
            let i0 = Int(Double(ci) * 0.75 * Double(sr))
            let i1 = min(count, Int(Double(ci + 1) * 0.75 * Double(sr)))
            let pL = [rand(0, 6), rand(0, 6), rand(0, 6)], pR = [rand(0, 6), rand(0, 6), rand(0, 6)]
            for i in i0..<i1 {
                let t = Double(i) / Double(sr)
                for (j, f) in [ch.0, ch.1, ch.2].enumerated() {
                    bgmL[i] += Float(0.10 * sin(2 * .pi * f * t + pL[j]))
                    bgmR[i] += Float(0.10 * sin(2 * .pi * f * 1.003 * t + pR[j]))
                }
                bgmL[i] += Float(0.16 * sin(2 * .pi * ch.0 / 2 * t))
                bgmR[i] += Float(0.16 * sin(2 * .pi * ch.0 / 2 * t))
            }
        }
        for k in 0..<48 {
            let i0 = Int(Double(k) * 0.125 * Double(sr))
            let f = [523.0, 659, 784, 1046][k % 4]
            let len = Int(0.12 * Double(sr))
            for i in 0..<len where i0 + i < count {
                let seg = Float(exp(-Double(i) / (0.03 * Double(sr))) * 0.08
                                * sin(2 * .pi * f * Double(i) / Double(sr)))
                if k % 2 == 0 { bgmL[i0 + i] += seg } else { bgmR[i0 + i] += seg }
            }
        }
        return (voice, bgmL, bgmR, env)
    }

    static func run(_ l: [Float], _ r: [Float], _ effective: BackgroundDuckingEffective) -> ([Float], [Float]) {
        var interleaved = [Float](repeating: 0, count: l.count * 2)
        for i in l.indices { interleaved[i * 2] = l[i]; interleaved[i * 2 + 1] = r[i] }
        let processor = BackgroundDuckingProcessor(sampleRate: Double(sr), channels: 2)
        // 分块喂入模拟 tap 回调（1024 帧/块）。
        var offset = 0
        interleaved.withUnsafeMutableBufferPointer { buf in
            while offset < l.count {
                let chunk = min(1024, l.count - offset)
                processor.process(buf.baseAddress! + offset * 2, frames: chunk, channels: 2,
                                  right: nil, effective: effective)
                offset += chunk
            }
        }
        // 对齐算法延迟。
        let lat = BackgroundDuckingProcessor.latencySamples
        var outL = [Float](repeating: 0, count: l.count)
        var outR = [Float](repeating: 0, count: l.count)
        for i in 0..<(l.count - lat) {
            outL[i] = interleaved[(i + lat) * 2]
            outR[i] = interleaved[(i + lat) * 2 + 1]
        }
        return (outL, outR)
    }

    static func db(_ x: [Float], _ mask: [Bool]) -> Double {
        var sum = 0.0, n = 0
        for i in x.indices where mask[i] { sum += Double(x[i]) * Double(x[i]); n += 1 }
        return 10 * log10(sum / Double(max(1, n)) + 1e-12)
    }

    static func main() {
        // 解析规则
        precondition(BackgroundDuckingResolver.resolve(mode: .off).effective == .off)
        precondition(BackgroundDuckingResolver.resolve(mode: .weak).effective == .weak)
        precondition(BackgroundDuckingResolver.resolve(mode: .strong).effective == .strong)
        let ai = BackgroundDuckingResolver.resolve(mode: .ai)
        precondition(ai.effective == .strong && ai.notice != nil, "AI 应降级强档并提示")
        precondition(BackgroundDuckingResolver.resolve(mode: .auto, processorCount: 8,
                                                       physicalMemory: 16 << 30).effective == .strong)
        precondition(BackgroundDuckingResolver.resolve(mode: .auto, processorCount: 2,
                                                       physicalMemory: 2 << 30).effective == .weak)

        let (voice, bgmL, bgmR, env) = synth()
        let active = env.map { $0 > 0.3 }
        let pause = env.map { $0 < 0.02 }
        let bgmMid = zip(bgmL, bgmR).map { ($0 + $1) / 2 }

        // 关档零改动
        let (offL, _) = run(bgmL, bgmR, .off)
        let lat = BackgroundDuckingProcessor.latencySamples
        for i in 0..<(bgmL.count - lat) {
            precondition(offL[i] == bgmL[i + lat], "关档不应改动采样")
        }

        for (name, effective, minDuck, maxDuck) in [("weak", BackgroundDuckingEffective.weak, 4.5, 9.0),
                                                    ("strong", .strong, 6.5, 11.5)] {
            let (bL, bR) = run(bgmL, bgmR, effective)
            let (vL, _) = run(voice, voice, effective)
            let bMid = zip(bL, bR).map { ($0 + $1) / 2 }
            let duckActive = db(bMid, active) - db(bgmMid, active)
            let duckPause = db(bMid, pause) - db(bgmMid, pause)
            let voiceChange = db(vL, active) - db(voice, active)
            print("\(name): BGMactive=\(String(format: "%.2f", duckActive))dB "
                  + "BGMpause=\(String(format: "%.2f", duckPause))dB "
                  + "voice=\(String(format: "%.2f", voiceChange))dB")
            precondition(duckActive < -minDuck && duckActive > -maxDuck,
                         "\(name) BGM 压低量超出预期: \(duckActive)")
            precondition(voiceChange > -3.5, "\(name) 对白损伤过大: \(voiceChange)")
        }
        print("BackgroundDuckingSelfTest OK")
    }
}
