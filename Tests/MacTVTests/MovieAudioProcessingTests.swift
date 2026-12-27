import Testing
@testable import MacTV

@Suite struct MovieAudioProcessingTests {
    @Test func offProfilePreservesSamplesExactly() {
        let original: [Float] = [0.1, -0.25, 0.6, -0.8]
        var samples = original
        let dsp = MovieAudioDSP(profile: .off, sampleRate: 48_000, channels: 2)
        samples.withUnsafeMutableBufferPointer {
            dsp.process(interleaved: $0, frames: 2)
        }
        #expect(samples == original)
    }

    @Test func dialogueProfileFiltersLowFrequencyContent() {
        var samples = Array(repeating: Float(0.5), count: 256)
        let dsp = MovieAudioDSP(profile: .dialogue, sampleRate: 48_000, channels: 2)
        let frames = samples.count / 2
        samples.withUnsafeMutableBufferPointer {
            dsp.process(interleaved: $0, frames: frames)
        }
        #expect(abs(samples[254]) < 0.1)
        #expect(abs(samples[255]) < 0.1)
    }

    @Test func nightProfileBoundsLoudPeaks() {
        var samples: [Float] = [1, -1, 0.8, -0.8]
        let dsp = MovieAudioDSP(profile: .night, sampleRate: 48_000, channels: 2)
        samples.withUnsafeMutableBufferPointer {
            dsp.process(interleaved: $0, frames: 2)
        }
        #expect(samples.allSatisfy { abs($0) <= 0.98 })
    }
}
