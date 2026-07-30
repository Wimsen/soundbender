import AVFoundation
import Foundation

/// Measures what the speakers are actually doing, via the built-in microphone.
///
/// This exists to settle one question objectively instead of by ear: does the tap's mute
/// behavior actually silence the source? If it does, a tone playing through the speakers must
/// disappear while a route is active. There is no API to observe a device's output, so the
/// microphone is the only available instrument.
///
/// It reports two things per interval:
///   * broadband level — everything the mic heard, including room noise
///   * narrowband level at a chosen frequency, via a Goertzel filter
///
/// The narrowband figure is the one to trust. Broadband RMS proved unusable: the input's
/// automatic gain control drifts between intervals, so a quiet room and a muted tone look
/// similar, and successive readings of the *same* condition differed by several dB. Goertzel
/// answers only "how much energy is at exactly this frequency", which room noise and AGC
/// drift do not fake.
///
/// Note: `installTap(onBus:)` is an AVAudioEngine node tap and has nothing to do with the
/// CoreAudio process taps under test. It needs only microphone permission.
final class MicMonitor: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private let frequency: Double

    private var sumOfSquares = 0.0
    private var sampleCount = 0
    private var narrowbandSum = 0.0
    private var blockCount = 0

    init(frequency: Double = 660) {
        self.frequency = frequency
    }

    func start() throws {
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        let coefficient = 2 * cos(2 * .pi * frequency / format.sampleRate)

        input.installTap(onBus: 0, bufferSize: 8192, format: format) { [weak self] buffer, _ in
            guard let self, let channels = buffer.floatChannelData else { return }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { return }

            // Channel 0 is enough; the mic is mono in practice.
            let samples = channels[0]

            var energy = 0.0
            var previous = 0.0
            var beforePrevious = 0.0
            for frame in 0..<frames {
                let value = Double(samples[frame])
                energy += value * value
                let current = value + coefficient * previous - beforePrevious
                beforePrevious = previous
                previous = current
            }
            let magnitudeSquared =
                previous * previous + beforePrevious * beforePrevious
                - coefficient * previous * beforePrevious
            // Peak amplitude of the component at `frequency`.
            let amplitude = 2 * magnitudeSquared.squareRoot() / Double(frames)

            lock.withLock {
                sumOfSquares += energy
                sampleCount += frames
                narrowbandSum += amplitude
                blockCount += 1
            }
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    struct Reading {
        var broadband: Double
        var narrowband: Double
    }

    /// Levels since the last call, in dBFS, then resets the accumulators.
    func read() -> Reading {
        let (energy, samples, narrow, blocks): (Double, Int, Double, Int) = lock.withLock {
            defer {
                sumOfSquares = 0; sampleCount = 0
                narrowbandSum = 0; blockCount = 0
            }
            return (sumOfSquares, sampleCount, narrowbandSum, blockCount)
        }
        func decibels(_ value: Double) -> Double { value > 0 ? 20 * log10(value) : -.infinity }
        let rms = samples > 0 ? (energy / Double(samples)).squareRoot() : 0
        let mean = blocks > 0 ? narrow / Double(blocks) : 0
        return Reading(broadband: decibels(rms), narrowband: decibels(mean))
    }
}
