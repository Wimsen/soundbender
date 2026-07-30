import AVFoundation
import Foundation

/// Plays a sine tone to the default output device from *this* process.
///
/// Why this exists: `afplay` is a command-line tool with no bundle identifier, and the tap
/// mute behavior appears to be keyed to a registered application. Generating the tone inside
/// our own signed, bundled app removes that variable, so mute can be tested against a
/// process macOS considers a real app.
final class ToneGenerator {
    private let engine = AVAudioEngine()
    private let phase = UnsafeMutablePointer<Double>.allocate(capacity: 1)

    init() { phase.initialize(to: 0) }

    deinit { phase.deallocate() }

    func start(frequency: Double = 660, amplitude: Float = 0.5) throws {
        let output = engine.outputNode
        let format = output.inputFormat(forBus: 0)
        let increment = 2 * Double.pi * frequency / format.sampleRate
        let phase = self.phase

        // Realtime render block: writes a sine into every channel. No allocation, and the
        // only mutable state is a pre-allocated scalar.
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            for frame in 0..<Int(frameCount) {
                let value = Float(sin(phase.pointee)) * amplitude
                phase.pointee += increment
                if phase.pointee > 2 * .pi { phase.pointee -= 2 * .pi }
                for buffer in buffers {
                    guard let data = buffer.mData else { continue }
                    data.assumingMemoryBound(to: Float.self)[frame] = value
                }
            }
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: output, format: format)
        try engine.start()
    }

    func stop() {
        engine.stop()
    }
}
