@preconcurrency import AVFoundation
import AudioToolbox
import CoreMedia
@preconcurrency import MediaToolbox

enum MovieAudioProfile: String, CaseIterable, Equatable {
    case off
    case dialogue
    case night

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .dialogue: String(localized: "Dialogue Clarity")
        case .night: String(localized: "Night Mode")
        }
    }

    var symbol: String {
        switch self {
        case .off: "waveform"
        case .dialogue: "waveform.badge.mic"
        case .night: "moon.zzz"
        }
    }
}

private struct AudioBiquad {
    let b0: Float
    let b1: Float
    let b2: Float
    let a1: Float
    let a2: Float
    private(set) var z1: Float = 0
    private(set) var z2: Float = 0

    mutating func process(_ input: Float) -> Float {
        let output = b0 * input + z1
        z1 = b1 * input - a1 * output + z2
        z2 = b2 * input - a2 * output
        return output
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    static func highPass(sampleRate: Double, frequency: Double, q: Double) -> Self {
        let omega = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(omega)
        let alpha = sin(omega) / (2 * q)
        let a0 = 1 + alpha
        return Self(b0: Float((1 + cosine) / 2 / a0), b1: Float(-(1 + cosine) / a0),
                    b2: Float((1 + cosine) / 2 / a0), a1: Float(-2 * cosine / a0),
                    a2: Float((1 - alpha) / a0))
    }

    static func peak(sampleRate: Double, frequency: Double, q: Double, gainDB: Double) -> Self {
        let omega = 2 * Double.pi * frequency / sampleRate
        let cosine = cos(omega)
        let alpha = sin(omega) / (2 * q)
        let amplitude = pow(10, gainDB / 40)
        let a0 = 1 + alpha / amplitude
        return Self(b0: Float((1 + alpha * amplitude) / a0),
                    b1: Float((-2 * cosine) / a0),
                    b2: Float((1 - alpha * amplitude) / a0),
                    a1: Float((-2 * cosine) / a0),
                    a2: Float((1 - alpha / amplitude) / a0))
    }
}

final class MovieAudioDSP {
    private let profile: MovieAudioProfile
    private let channels: Int
    private let attack: Float
    private let release: Float
    private var filters: [[AudioBiquad]]
    private var envelopes: [Float]

    init(profile: MovieAudioProfile, sampleRate: Double, channels: Int) {
        self.profile = profile
        self.channels = max(1, channels)
        attack = Float(exp(-1 / (sampleRate * 0.012)))
        release = Float(exp(-1 / (sampleRate * 0.24)))
        if profile == .dialogue {
            filters = (0..<max(1, channels)).map { _ in
                [AudioBiquad.highPass(sampleRate: sampleRate, frequency: 85, q: 0.707),
                 AudioBiquad.peak(sampleRate: sampleRate, frequency: 2_800, q: 0.9, gainDB: 2.5)]
            }
        } else {
            filters = Array(repeating: [], count: max(1, channels))
        }
        envelopes = Array(repeating: 0, count: max(1, channels))
    }

    func reset() {
        for channel in filters.indices {
            for index in filters[channel].indices { filters[channel][index].reset() }
            envelopes[channel] = 0
        }
    }

    func process(interleaved samples: UnsafeMutableBufferPointer<Float>, frames: Int) {
        guard channels > 0 else { return }
        for frame in 0..<frames {
            for channel in 0..<channels {
                let index = frame * channels + channel
                guard index < samples.count else { break }
                samples[index] = process(samples[index], channel: channel)
            }
        }
    }

    func process(planar samples: UnsafeMutableBufferPointer<Float>, frames: Int, channel: Int) {
        guard channel < channels else { return }
        for index in 0..<min(frames, samples.count) {
            samples[index] = process(samples[index], channel: channel)
        }
    }

    private func process(_ sample: Float, channel: Int) -> Float {
        switch profile {
        case .off:
            return sample
        case .dialogue:
            var value = sample
            for index in filters[channel].indices {
                value = filters[channel][index].process(value)
            }
            if channels >= 6, channel == 2 { value *= 1.35 }
            return max(-1, min(1, value))
        case .night:
            let magnitude = abs(sample)
            let coefficient = magnitude > envelopes[channel] ? attack : release
            envelopes[channel] = coefficient * envelopes[channel] + (1 - coefficient) * magnitude
            let threshold: Float = 0.18
            let ratio: Float = 4
            let gain: Float = envelopes[channel] > threshold
                ? (threshold + (envelopes[channel] - threshold) / ratio) / max(envelopes[channel], 0.0001)
                : 1
            return max(-0.98, min(0.98, sample * gain * 1.15))
        }
    }
}

private final class MovieAudioTapContext {
    let profile: MovieAudioProfile
    var format: AudioStreamBasicDescription?
    var dsp: MovieAudioDSP?

    init(profile: MovieAudioProfile) {
        self.profile = profile
    }
}

enum MovieAudioTap {
    static func create(profile: MovieAudioProfile) -> MTAudioProcessingTap? {
        let context = MovieAudioTapContext(profile: profile)
        let retained = Unmanaged.passRetained(context)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: retained.toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<MovieAudioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let context = Self.context(for: tap)
                let description = format.pointee
                context.format = description
                context.dsp = MovieAudioDSP(profile: context.profile, sampleRate: description.mSampleRate,
                                            channels: Int(description.mChannelsPerFrame))
            },
            unprepare: { tap in Self.context(for: tap).dsp = nil },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut)
                guard status == noErr else { return }
                let context = Self.context(for: tap)
                guard let format = context.format, let dsp = context.dsp else { return }
                if flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0 { dsp.reset() }
                Self.process(buffers: buffers, frames: Int(framesOut.pointee), format: format, dsp: dsp)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            retained.release()
            return nil
        }
        return tap
    }

    private static func context(for tap: MTAudioProcessingTap) -> MovieAudioTapContext {
        Unmanaged<MovieAudioTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private static func process(buffers: UnsafeMutablePointer<AudioBufferList>, frames: Int,
                                format: AudioStreamBasicDescription, dsp: MovieAudioDSP) {
        guard frames > 0 else { return }
        let list = UnsafeMutableAudioBufferListPointer(buffers)
        let nonInterleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let channels = Int(format.mChannelsPerFrame)
        for (index, buffer) in list.enumerated() {
            guard let data = buffer.mData else { continue }
            let channel = nonInterleaved ? index : 0
            let count = nonInterleaved ? frames : frames * channels
            if format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 {
                let samples = data.bindMemory(to: Float.self, capacity: count)
                let view = UnsafeMutableBufferPointer(start: samples, count: count)
                if nonInterleaved { dsp.process(planar: view, frames: frames, channel: channel) }
                else { dsp.process(interleaved: view, frames: frames) }
            } else if format.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0, format.mBitsPerChannel == 16 {
                let samples = data.bindMemory(to: Int16.self, capacity: count)
                for sampleIndex in 0..<count {
                    let channelIndex = nonInterleaved ? channel : sampleIndex % channels
                    let value = Float(samples[sampleIndex]) / Float(Int16.max)
                    let output = nonInterleaved
                        ? dsp.process(planarSample: value, channel: channelIndex)
                        : dsp.process(interleavedSample: value, channel: channelIndex)
                    samples[sampleIndex] = Int16(max(-1, min(1, output)) * Float(Int16.max))
                }
            }
        }
    }
}

extension MovieAudioDSP {
    fileprivate func process(planarSample sample: Float, channel: Int) -> Float {
        process(sample, channel: channel)
    }

    fileprivate func process(interleavedSample sample: Float, channel: Int) -> Float {
        process(sample, channel: channel)
    }
}

final class MatroskaAudioDecoder: @unchecked Sendable {
    enum Failure: Error { case unsupportedFormat }

    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let outputDescription: CMAudioFormatDescription
    private let converter: AVAudioConverter
    private let dsp: MovieAudioDSP
    private let channels: Int
    private var failed = false
    private var nextPresentationTime: Int64?

    init(format: CMAudioFormatDescription, profile: MovieAudioProfile) throws {
        guard let asbdPointer = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            throw Failure.unsupportedFormat
        }
        let input = AVAudioFormat(cmAudioFormatDescription: format)
        inputFormat = input
        let inputASBD = asbdPointer.pointee
        channels = Int(inputASBD.mChannelsPerFrame)
        guard channels > 0 else { throw Failure.unsupportedFormat }
        var outputASBD = AudioStreamBasicDescription(
            mSampleRate: inputASBD.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(channels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0)
        let layoutTag: AudioChannelLayoutTag = channels == 1 ? kAudioChannelLayoutTag_Mono
            : channels == 2 ? kAudioChannelLayoutTag_Stereo
            : kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)
        guard let layout = AVAudioChannelLayout(layoutTag: layoutTag),
              let output = AVAudioFormat(streamDescription: &outputASBD, channelLayout: layout),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw Failure.unsupportedFormat
        }
        outputFormat = output
        self.converter = converter
        dsp = MovieAudioDSP(profile: profile, sampleRate: inputASBD.mSampleRate, channels: channels)
        var description: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &outputASBD,
                                             layoutSize: MemoryLayout<AudioChannelLayout>.size,
                                             layout: layout.layout, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &description) == noErr,
              let description else {
            throw Failure.unsupportedFormat
        }
        outputDescription = description
        converter.primeMethod = .none
    }

    func reset() {
        converter.reset()
        dsp.reset()
        failed = false
        nextPresentationTime = nil
    }

    func decode(_ packets: [Data], presentationTime: Int64) -> CMSampleBuffer? {
        guard !packets.isEmpty else { return nil }
        let maxPacketSize = packets.map(\.count).max() ?? 0
        guard maxPacketSize > 0 else {
            failed = true
            return nil
        }
        let compressed = AVAudioCompressedBuffer(format: inputFormat,
                                                 packetCapacity: AVAudioPacketCount(packets.count),
                                                 maximumPacketSize: maxPacketSize)
        let descriptions = compressed.packetDescriptions
        var offset = 0
        for (index, packet) in packets.enumerated() {
            packet.withUnsafeBytes { source in
                guard let base = source.baseAddress else { return }
                compressed.data.advanced(by: offset).copyMemory(from: base, byteCount: packet.count)
            }
            if let descriptions {
                descriptions[index] = AudioStreamPacketDescription(
                    mStartOffset: Int64(offset), mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
            }
            offset += packet.count
        }
        compressed.byteLength = UInt32(offset)
        compressed.packetCount = AVAudioPacketCount(packets.count)

        let framesPerPacket = max(Int(inputFormat.streamDescription.pointee.mFramesPerPacket), 1)
        let capacity = min(Int(UInt32.max), max(4096, packets.count * framesPerPacket + framesPerPacket))
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(capacity)) else {
            failed = true
            return nil
        }
        var supplied = false
        var conversionError: NSError?
        let result = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            guard !supplied else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return compressed
        }
        guard result != .error, conversionError == nil else {
            failed = true
            return nil
        }
        guard output.frameLength > 0,
              let buffer = UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList).first,
              let data = buffer.mData else { return nil }
        let byteCount = Int(buffer.mDataByteSize)
        let samples = data.bindMemory(to: Float.self, capacity: byteCount / MemoryLayout<Float>.size)
        let sampleCount = byteCount / MemoryLayout<Float>.size
        dsp.process(interleaved: UnsafeMutableBufferPointer(start: samples, count: sampleCount),
                    frames: Int(output.frameLength))

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                 blockLength: byteCount, blockAllocator: kCFAllocatorDefault,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: byteCount,
                                                 flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block,
              CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: byteCount) == noErr else {
            failed = true
            return nil
        }
        let outputPresentationTime = nextPresentationTime ?? presentationTime
        nextPresentationTime = outputPresentationTime
            + Int64((Double(output.frameLength) / outputFormat.sampleRate) * 1_000_000_000)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(outputFormat.sampleRate)),
            presentationTimeStamp: CMTime(value: outputPresentationTime, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid)
        var sampleSize = Int(outputFormat.streamDescription.pointee.mBytesPerFrame)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block,
                                        formatDescription: outputDescription, sampleCount: Int(output.frameLength),
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &sampleSize,
                                        sampleBufferOut: &sample) == noErr else {
            failed = true
            return nil
        }
        return sample
    }

    var didFail: Bool { failed }
}
