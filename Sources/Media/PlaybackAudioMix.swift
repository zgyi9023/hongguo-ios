// SPDX-License-Identifier: GPL-3.0-only
import AVFoundation
import CoreAudio
import MediaToolbox

/// Install once before queueing. The tap travels with the item across preview, full screen and PiP.
enum PlaybackAudioMix {
    @MainActor static func install(on item: AVPlayerItem) async {
        guard item.audioMix == nil, !Task.isCancelled,
              let tracks = try? await item.asset.loadTracks(withMediaType: .audio),
              !tracks.isEmpty, !Task.isCancelled, item.audioMix == nil else { return }

        var inputs = [AVMutableAudioMixInputParameters]()
        for track in tracks {
            guard let tap = makeTap() else { return }
            let input = AVMutableAudioMixInputParameters(track: track)
            input.audioTapProcessor = tap
            inputs.append(input)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = inputs
        item.audioMix = mix
    }

    private static func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: nil,
            init: { _, _, storage in
                let state = UnsafeMutablePointer<TapState>.allocate(capacity: 1)
                state.initialize(to: TapState())
                storage.pointee = UnsafeMutableRawPointer(state)
            },
            finalize: { tap in
                let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: TapState.self)
                state.deinitialize(count: 1)
                state.deallocate()
            },
            prepare: { tap, _, format in
                let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: TapState.self)
                state.pointee = TapState(format: format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, flags, buffers, framesOut, flagsOut in
                framesOut.pointee = 0
                flagsOut.pointee = 0
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut)
                guard status == noErr else { framesOut.pointee = 0; return }
                let state = MTAudioProcessingTapGetStorage(tap).assumingMemoryBound(to: TapState.self)
                if (flags | flagsOut.pointee) & kMTAudioProcessingTapFlag_StartOfStream != 0 {
                    state.pointee.loudness.reset()
                    state.pointee.ducking?.reset()
                }
                state.pointee.process(buffers, frames: framesOut.pointee)
            }
        )
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) == noErr
        else { return nil }
        return tap
    }
}

// The tap owns all state. Its real-time callback processes the supplied memory in place.
private struct TapState {
    var loudness: PlaybackLoudness
    var ducking: BackgroundDuckingProcessor?
    private var int16Scratch = [Float](repeating: 0, count: 2048 * 2)
    private let channels: Int
    private let planar: Bool
    private let bytesPerFrame: Int
    private let floatingPoint: Bool

    init(format: AudioStreamBasicDescription = AudioStreamBasicDescription()) {
        let flags = format.mFormatFlags
        let isFloat = flags & kAudioFormatFlagIsFloat != 0
        floatingPoint = isFloat
        channels = Int(format.mChannelsPerFrame)
        planar = flags & kAudioFormatFlagIsNonInterleaved != 0 && channels == 2
        loudness = PlaybackLoudness(sampleRate: format.mSampleRate)
        ducking = (channels == 1 || channels == 2)
            ? BackgroundDuckingProcessor(sampleRate: format.mSampleRate, channels: channels) : nil
        let sampleBytes = isFloat ? 4 : 2
        let stride = sampleBytes * (planar ? 1 : channels)
        guard format.mFormatID == kAudioFormatLinearPCM, channels == 1 || channels == 2,
              flags & kAudioFormatFlagIsBigEndian == 0,
              isFloat || flags & kAudioFormatFlagIsSignedInteger != 0,
              format.mBitsPerChannel == sampleBytes * 8, format.mBytesPerFrame == stride else {
            bytesPerFrame = 0
            return
        }
        bytesPerFrame = stride
    }

    mutating func process(_ buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        guard frames > 0, bytesPerFrame > 0 else { return }
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        guard list.count == (planar ? 2 : 1) else { return }
        for index in 0..<list.count {
            let buffer = list[index]
            guard buffer.mNumberChannels == (planar ? 1 : channels),
                  frames <= Int(buffer.mDataByteSize) / bytesPerFrame, buffer.mData != nil else { return }
        }
        guard let samples = list[0].mData else { return }
        let right = planar ? list[1].mData : nil
        // 背景音压低在响度限幅之前；关档完全跳过（零开销、与旧行为一致）。
        let effective = BackgroundDuckingState.shared.current()
        if floatingPoint {
            let ptr = samples.assumingMemoryBound(to: Float.self)
            let rightPtr = right?.assumingMemoryBound(to: Float.self)
            if effective != .off || !(ducking?.isIdle ?? true) {
                ducking?.process(ptr, frames: frames, channels: channels, right: rightPtr, effective: effective)
            }
            loudness.process(ptr, frames: frames, channels: channels, right: rightPtr)
        } else if effective == .off && (ducking?.isIdle ?? true) {
            loudness.process(samples.assumingMemoryBound(to: Int16.self), frames: frames, channels: channels,
                             right: right?.assumingMemoryBound(to: Int16.self))
        } else {
            processInt16WithDucking(samples.assumingMemoryBound(to: Int16.self),
                                    right: right?.assumingMemoryBound(to: Int16.self),
                                    frames: frames, effective: effective)
        }
    }

    private mutating func processInt16WithDucking(_ samples: UnsafeMutablePointer<Int16>,
                                                  right: UnsafeMutablePointer<Int16>?,
                                                  frames: Int, effective: BackgroundDuckingEffective) {
        let stride = right == nil ? channels : 1
        let other = right ?? samples.advanced(by: channels - 1)
        var offset = 0
        while offset < frames {
            let chunk = min(2048, frames - offset)
            int16Scratch.withUnsafeMutableBufferPointer { buf in
                for i in 0..<chunk {
                    buf[i * 2] = Float(samples[(offset + i) * stride]) / 32768
                    buf[i * 2 + 1] = channels == 2 ? Float(other[(offset + i) * stride]) / 32768 : buf[i * 2]
                }
                ducking?.process(buf.baseAddress!, frames: chunk, channels: 2, right: nil, effective: effective)
                loudness.process(buf.baseAddress!, frames: chunk, channels: 2, right: nil)
                for i in 0..<chunk {
                    samples[(offset + i) * stride] = Int16(max(-32768, min(32767, floor(buf[i * 2] * 32768 + 0.5))))
                    if channels == 2 {
                        other[(offset + i) * stride] = Int16(max(-32768, min(32767, floor(buf[i * 2 + 1] * 32768 + 0.5))))
                    }
                }
            }
            offset += chunk
        }
    }
}
