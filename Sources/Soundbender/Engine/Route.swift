import CoreAudio
import CoreAudioTypes
import Foundation

/// One live redirect: a process tap feeding a private aggregate device whose IOProc
/// copies the tapped audio onto the destination device.
///
/// Shape (see plan): the destination is the aggregate's *main* sub-device, so it owns the
/// clock, and drift compensation on the sub-tap absorbs rate differences. That is what
/// lets the IOProc be a straight copy — no resampler, no ring buffer.
final class Route {
    /// Written by the realtime IOProc, read by the main thread for diagnostics only.
    /// The race is benign: these are counters, never used for control flow.
    struct Telemetry {
        var frames: UInt64 = 0
        var cycles: UInt64 = 0
        var peak: Float = 0
        var silentCycles: UInt64 = 0
        var unexpectedLayout: UInt32 = 0

        /// What the realtime callback actually received on its first cycle. Queried stream
        /// configuration and the live buffer list are not guaranteed to agree, so this is
        /// the only trustworthy account of the layout we really read.
        var observedBufferCount: UInt32 = 0
        var observedChannels: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var observedBytes: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var chosenBuffer: Int32 = -1
        var chosenChannelInBuffer: Int32 = -1
        /// Peak across *every* input channel, ignoring our channel selection entirely. If this
        /// is non-zero while `peak` is zero, the bug is our channel maths, not the tap.
        var peakAcrossAllInputs: Float = 0
    }

    /// Realtime context. Deliberately a trivial struct behind a raw pointer so the IOProc
    /// touches no Swift class, does no ARC traffic, and never allocates.
    private struct Context {
        var tapChannelOffset: Int32 = 0
        var tapChannelCount: Int32 = 0
        var telemetry = Telemetry()
    }

    let destinationUID: String
    let tapChannels: Int

    /// Resolved input layout, exposed so a failure can be diagnosed rather than guessed at:
    /// channels per input buffer on the aggregate, and where the tap was expected to sit.
    private(set) var aggregateInputLayout: [Int] = []
    private(set) var tapChannelOffset = 0
    private(set) var layoutMatchedExpectation = true

    /// Diagnostics for why a route might be delivering silence.
    func describeState() -> String {
        guard let aggregate else { return "torn down" }
        var parts: [String] = []
        parts.append("subtaps=\(((try? aggregate.subtaps) ?? []).count)")
        parts.append("activeSubtaps=\(((try? aggregate.activeSubtaps) ?? []).count)")
        parts.append("subdevices=\(((try? aggregate.subdevices) ?? []).count)")
        parts.append("activeSubdevices=\(((try? aggregate.activeSubdevices) ?? []).count)")
        if let streams = try? aggregate.streams {
            let described = streams.map { stream -> String in
                let direction = (try? stream.direction) == .input ? "in" : "out"
                let active = (try? stream.isActive) ?? false
                let channels = (try? stream.virtualFormat.mChannelsPerFrame) ?? 0
                return "\(direction)/\(channels)ch/\(active ? "active" : "INACTIVE")"
            }
            parts.append("streams=[\(described.joined(separator: " "))]")
        }
        if let running = try? aggregate.isRunning { parts.append("running=\(running)") }
        return parts.joined(separator: " ")
    }

    private let system = AudioHardwareSystem.shared
    private let context: UnsafeMutablePointer<Context>
    private var tap: AudioHardwareTap?
    private var aggregate: AudioHardwareAggregateDevice?
    private var procID: AudioDeviceIOProcID?
    /// Kept so the description can be amended and re-applied to the live tap. Reading it back
    /// off the tap would collide with `NSObject.description`.
    private let tapDescription: CATapDescription

    var telemetry: Telemetry { context.pointee.telemetry }

    // MARK: - Lifecycle

    /// - Parameters:
    ///   - destination: the device the audio should come out of.
    ///   - tapDescription: which processes to capture. Caller sets the mute behavior:
    ///     `.mutedWhenTapped` for a real redirect, `.unmuted` to observe without altering.
    init(
        destination: AudioHardwareDevice,
        tapDescription: CATapDescription,
        privateAggregate: Bool = true
    ) throws {
        destinationUID = try destination.uid
        self.tapDescription = tapDescription
        context = .allocate(capacity: 1)
        context.initialize(to: Context())

        guard let tap = try system.makeProcessTap(description: tapDescription) else {
            context.deallocate()
            throw RouteError.tapCreationReturnedNil
        }
        self.tap = tap

        let tapUID = try tap.uid
        let tapFormat = try tap.format
        tapChannels = Int(tapFormat.mChannelsPerFrame)

        guard tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0 else {
            throw RouteError.unsupportedTapFormat(tapFormat)
        }

        // The tap is exposed as input channels on the aggregate, positioned *after* the
        // sub-device's own input channels. A destination with inputs of its own (common on
        // USB interfaces, and true of the Teams loopback device here) therefore pushes the
        // tap's channels along — so this offset must be computed, never assumed to be 0.
        let destinationInputChannels = try destination.inputStreamConfiguration
            .reduce(0) { $0 + Int($1.mNumberChannels) }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Soundbender → \((try? destination.name) ?? destinationUID)",
            kAudioAggregateDeviceUIDKey: "\(RouteEngine.aggregateUIDPrefix)\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: privateAggregate,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: destinationUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: destinationUID]],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUID,
                    kAudioSubTapDriftCompensationKey: true,
                ]
            ],
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]

        guard let aggregate = try system.makeAggregateDevice(description: composition) else {
            throw RouteError.aggregateCreationReturnedNil
        }
        self.aggregate = aggregate

        // Validate the offset assumption instead of trusting it.
        aggregateInputLayout = try aggregate.inputStreamConfiguration.map { Int($0.mNumberChannels) }
        tapChannelOffset = destinationInputChannels
        let aggregateInputChannels = aggregateInputLayout.reduce(0, +)
        layoutMatchedExpectation = aggregateInputChannels == destinationInputChannels + tapChannels
        if !layoutMatchedExpectation {
            context.pointee.telemetry.unexpectedLayout = 1
            // The tap is the only thing we can actually read; if the channel maths does not
            // add up, trusting the computed offset would read the wrong audio. Fall back to
            // the last `tapChannels` channels, which is where a tap appended to the
            // composition lands.
            tapChannelOffset = max(0, aggregateInputChannels - tapChannels)
        }

        context.pointee.tapChannelOffset = Int32(tapChannelOffset)
        context.pointee.tapChannelCount = Int32(tapChannels)
    }

    deinit {
        context.deallocate()
    }

    /// Amends the mute behavior of the already-created tap. `kAudioTapPropertyDescription` is
    /// documented as settable on a live tap, so this is the supported way to toggle a redirect
    /// on and off without tearing the tap down.
    func setMuteBehavior(_ behavior: CATapMuteBehavior) throws {
        guard let tap else { throw RouteError.notConfigured }
        tapDescription.muteBehavior = behavior
        try tap.setDescription(tapDescription)
    }

    func start() throws {
        guard let aggregate else { throw RouteError.notConfigured }
        let context = self.context

        var newProcID: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&newProcID, aggregate.id, nil) {
            _, inInputData, _, outOutputData, _ in
            Route.render(context: context, input: inInputData, output: outOutputData)
        }
        guard status == noErr, let newProcID else { throw AudioHardwareError(status) }
        procID = newProcID
        try aggregate.start(IOProcID: newProcID)
    }

    /// Idempotent, and ordered so audio is never left silent: stop the IOProc (which waits
    /// for the realtime thread to leave the callback) before anything is torn down.
    func stop() {
        if let aggregate, let procID {
            try? aggregate.stop(IOProcID: procID)
            AudioDeviceDestroyIOProcID(aggregate.id, procID)
        }
        procID = nil
        if let aggregate {
            try? system.destroyAggregateDevice(aggregate)
        }
        aggregate = nil
        if let tap {
            try? system.destroyProcessTap(tap)
        }
        tap = nil
    }

    // MARK: - Realtime render

    /// Realtime thread. No allocation, no locks, no ARC, no Swift runtime calls.
    private static func render(
        context: UnsafeMutablePointer<Context>,
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>
    ) {
        let inList = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        let tapOffset = Int(context.pointee.tapChannelOffset)
        let tapCount = Int(context.pointee.tapChannelCount)

        // Record the real layout once, and scan every input channel for signal. This
        // separates "the tap is silent" from "we are reading the wrong channels".
        if context.pointee.telemetry.observedBufferCount == 0 {
            context.pointee.telemetry.observedBufferCount = UInt32(inList.count)
            var index = 0
            for buffer in inList where index < 4 {
                withUnsafeMutablePointer(to: &context.pointee.telemetry.observedChannels) {
                    $0.withMemoryRebound(to: UInt32.self, capacity: 4) { $0[index] = buffer.mNumberChannels }
                }
                withUnsafeMutablePointer(to: &context.pointee.telemetry.observedBytes) {
                    $0.withMemoryRebound(to: UInt32.self, capacity: 4) { $0[index] = buffer.mDataByteSize }
                }
                index += 1
            }
        }
        var globalPeak: Float = 0
        for buffer in inList {
            guard let data = buffer.mData else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            for sample in 0..<count { globalPeak = max(globalPeak, abs(samples[sample])) }
        }
        context.pointee.telemetry.peakAcrossAllInputs =
            max(context.pointee.telemetry.peakAcrossAllInputs, globalPeak)

        // Locate the buffer holding the tap's channels by walking the input list and
        // accumulating channel counts until we reach the tap's offset.
        var walked = 0
        var source: AudioBuffer?
        var channelInSource = 0
        var bufferIndex = 0
        for (index, buffer) in inList.enumerated() {
            let channels = Int(buffer.mNumberChannels)
            if tapOffset < walked + channels {
                source = buffer
                channelInSource = tapOffset - walked
                bufferIndex = index
                break
            }
            walked += channels
        }
        context.pointee.telemetry.chosenBuffer = Int32(source == nil ? -1 : bufferIndex)
        context.pointee.telemetry.chosenChannelInBuffer = Int32(source == nil ? -1 : channelInSource)

        guard let source, let sourceData = source.mData else {
            Route.silence(outList)
            context.pointee.telemetry.cycles &+= 1
            return
        }

        let sourceChannels = Int(source.mNumberChannels)
        let availableChannels = min(tapCount, sourceChannels - channelInSource)
        guard availableChannels > 0 else {
            Route.silence(outList)
            context.pointee.telemetry.cycles &+= 1
            return
        }

        let sourceSamples = sourceData.assumingMemoryBound(to: Float.self)
        let frames = Int(source.mDataByteSize) / (MemoryLayout<Float>.size * max(sourceChannels, 1))

        var peak: Float = 0

        for outBuffer in outList {
            guard let outData = outBuffer.mData else { continue }
            let outChannels = Int(outBuffer.mNumberChannels)
            let outSamples = outData.assumingMemoryBound(to: Float.self)
            let outFrames = Int(outBuffer.mDataByteSize) / (MemoryLayout<Float>.size * max(outChannels, 1))
            let count = min(frames, outFrames)

            for frame in 0..<count {
                let sourceBase = frame * sourceChannels + channelInSource
                if outChannels == 1 {
                    // Mono destination (the Teams loopback device here): fold the tap down
                    // rather than silently dropping a channel.
                    var sum: Float = 0
                    for channel in 0..<availableChannels {
                        sum += sourceSamples[sourceBase + channel]
                    }
                    let value = sum / Float(availableChannels)
                    outSamples[frame] = value
                    peak = max(peak, abs(value))
                } else {
                    for channel in 0..<outChannels {
                        let value = channel < availableChannels
                            ? sourceSamples[sourceBase + channel]
                            : 0
                        outSamples[frame * outChannels + channel] = value
                        peak = max(peak, abs(value))
                    }
                }
            }
            // Any frames the destination wanted but the tap did not supply must be zeroed,
            // otherwise the driver replays whatever was left in the buffer.
            if outFrames > count {
                let remaining = (outFrames - count) * outChannels
                outSamples.advanced(by: count * outChannels)
                    .update(repeating: 0, count: remaining)
            }
        }

        context.pointee.telemetry.cycles &+= 1
        context.pointee.telemetry.frames &+= UInt64(frames)
        context.pointee.telemetry.peak = max(context.pointee.telemetry.peak, peak)
        if peak == 0 { context.pointee.telemetry.silentCycles &+= 1 }
    }

    private static func silence(_ list: UnsafeMutableAudioBufferListPointer) {
        for buffer in list {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }
}

enum RouteError: LocalizedError {
    case tapCreationReturnedNil
    case aggregateCreationReturnedNil
    case unsupportedTapFormat(AudioStreamBasicDescription)
    case notConfigured

    var errorDescription: String? {
        switch self {
        case .tapCreationReturnedNil:
            "Creating the process tap returned no tap and no error."
        case .aggregateCreationReturnedNil:
            "Creating the aggregate device returned no device and no error."
        case .unsupportedTapFormat(let format):
            "Tap format is not 32-bit float (flags \(format.mFormatFlags))."
        case .notConfigured:
            "Route has already been torn down."
        }
    }
}
