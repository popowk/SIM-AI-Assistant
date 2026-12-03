#if os(macOS)
import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import Darwin
import SIMAICore

enum LiveAudioFailure: Error {
    case reason(String)
}

final class LiveMacMicrophone {
    private let queue: RealtimeAudioBuffer
    private var engine: AVAudioEngine?
    init(queue: RealtimeAudioBuffer) { self.queue = queue }

    func start() throws {
        guard engine == nil else { return }
        let audio = AVAudioEngine()
        let input = audio.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 16000, channels: 1,
                                         interleaved: false),
              let converter = AVAudioConverter(from: format, to: target)
        else { throw LiveAudioFailure.reason("MIC_FORMAT_UNSUPPORTED") }

        // Reuse the conversion destination. Per-tap heap allocations and
        // array removeFirst() were causing unnecessary work in the microphone
        // callback. The input node invokes this tap serially.
        guard let converted = AVAudioPCMBuffer(pcmFormat: target,
                                               frameCapacity: 4096) else {
            throw LiveAudioFailure.reason("MIC_BUFFER_UNAVAILABLE")
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) {
            [weak self, converter, converted] original, _ in
            guard let self else { return }
            converted.frameLength = 0
            var supplied = false
            var convertError: NSError?
            _ = converter.convert(to: converted, error: &convertError) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return original
            }
            guard convertError == nil, converted.frameLength > 0,
                  let samples = converted.floatChannelData?[0] else { return }
            // Convert directly into the bounded ring without allocating and
            // removing arrays on each realtime audio callback.
            self.queue.appendFloatSamples(samples, count: Int(converted.frameLength))
        }
        queue.setCaptureEnabled(true)
        do {
            try audio.start()
            engine = audio
        } catch {
            queue.setCaptureEnabled(false)
            input.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() {
        // Discard buffered microphone speech immediately on mute/stop.
        queue.setCaptureEnabled(false)
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }
}

/// Continuously pull PCM from a bounded ring buffer instead of scheduling
/// thousands of small AVAudioPlayerNode buffers. Those completion callbacks
/// could stop draining under CoreAudio device routing and drop almost every
/// 20ms phone frame even while the ADB stream remained healthy.
final class LiveMacSpeaker {
    // Use the macOS HAL output unit directly. On some virtual/physical devices
    // AVAudioEngine.start() succeeded but AVAudioSourceNode was never pulled,
    // silently dropping thousands of telephone frames.
    private let gate = NSLock()
    private let capacity = 320 * 50
    private var samples = [Float](repeating: 0, count: 320 * 50)
    private var readIndex = 0
    private var writeIndex = 0
    private var queued = 0
    private var dropped = 0
    private var rendered = 0
    private var stopped = false
    private var resamplePhase = 0.0
    private var currentSample: Float = 0
    private var nextSample: Float = 0
    private var primed = false
    private var unit: AudioUnit?
    private let outputRate: Double

    init(deviceID: AudioDeviceID? = nil) throws {
        let device: AudioDeviceID
        if let deviceID {
            device = deviceID
        } else {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var selected: AudioDeviceID = 0
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                &size, &selected) == noErr, selected != 0 else {
                throw LiveAudioFailure.reason("SPEAKER_NO_DEFAULT_DEVICE")
            }
            device = selected
        }
        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var nominal: Float64 = 48000
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(device, &rateAddr, 0, nil,
                                          &rateSize, &nominal) == noErr,
              nominal >= 8000 else {
            throw LiveAudioFailure.reason("SPEAKER_RATE_UNAVAILABLE")
        }
        outputRate = nominal

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc) else {
            throw LiveAudioFailure.reason("SPEAKER_HAL_UNAVAILABLE")
        }
        var instance: AudioUnit?
        guard AudioComponentInstanceNew(component, &instance) == noErr,
              let instance else {
            throw LiveAudioFailure.reason("SPEAKER_HAL_CREATE")
        }
        do {
            var enableOutput: UInt32 = 1
            guard AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO,
                                       kAudioUnitScope_Output, 0, &enableOutput,
                                       UInt32(MemoryLayout<UInt32>.size)) == noErr else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_ENABLE")
            }
            var disableInput: UInt32 = 0
            _ = AudioUnitSetProperty(instance, kAudioOutputUnitProperty_EnableIO,
                                     kAudioUnitScope_Input, 1, &disableInput,
                                     UInt32(MemoryLayout<UInt32>.size))
            var selected = device
            guard AudioUnitSetProperty(instance, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0, &selected,
                                       UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_SELECT_DEVICE")
            }
            var actual: AudioDeviceID = 0
            var actualSize = UInt32(MemoryLayout<AudioDeviceID>.size)
            guard AudioUnitGetProperty(instance, kAudioOutputUnitProperty_CurrentDevice,
                                       kAudioUnitScope_Global, 0,
                                       &actual, &actualSize) == noErr, actual == device else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_DEVICE_MISMATCH")
            }
            let channels: UInt32 = 2
            var format = AudioStreamBasicDescription(
                mSampleRate: nominal,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: channels * 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: channels * 4,
                mChannelsPerFrame: channels,
                mBitsPerChannel: 32,
                mReserved: 0)
            guard AudioUnitSetProperty(instance, kAudioUnitProperty_StreamFormat,
                                       kAudioUnitScope_Input, 0, &format,
                                       UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_FORMAT")
            }
            var callback = AURenderCallbackStruct(
                inputProc: { refCon, _, _, _, frameCount, ioData in
                    guard let ioData else { return noErr }
                    return Unmanaged<LiveMacSpeaker>.fromOpaque(refCon)
                        .takeUnretainedValue().render(frames: Int(frameCount), to: ioData)
                },
                inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            guard AudioUnitSetProperty(instance, kAudioUnitProperty_SetRenderCallback,
                                       kAudioUnitScope_Input, 0, &callback,
                                       UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr,
                  AudioUnitInitialize(instance) == noErr else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_CALLBACK")
            }
            self.unit = instance
            guard AudioOutputUnitStart(instance) == noErr else {
                throw LiveAudioFailure.reason("SPEAKER_HAL_START")
            }
        } catch {
            _ = AudioOutputUnitStop(instance)
            _ = AudioUnitUninitialize(instance)
            _ = AudioComponentInstanceDispose(instance)
            unit = nil
            throw error
        }
    }

    private func nextQueuedSample() -> Float {
        guard queued > 0 else { return 0 }
        let sample = samples[readIndex]
        readIndex = (readIndex + 1) % capacity
        queued -= 1
        return sample
    }

    private func render(frames: Int, to data: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(data)
        gate.lock()
        if stopped {
            for buffer in buffers {
                buffer.mData?.initializeMemory(as: UInt8.self,
                                               repeating: 0, count: Int(buffer.mDataByteSize))
            }
            gate.unlock()
            return noErr
        }
        let step = 16000.0 / outputRate
        for frame in 0..<frames {
            if !primed {
                currentSample = nextQueuedSample()
                nextSample = nextQueuedSample()
                primed = true
            }
            let signalAvailable = queued > 0 || currentSample != 0 || nextSample != 0
            let value = currentSample + Float(resamplePhase) * (nextSample - currentSample)
            for buffer in buffers {
                guard let ptr = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                guard channels > 0 && (frame + 1) * channels * 4 <= Int(buffer.mDataByteSize) else { continue }
                for channel in 0..<channels { ptr[frame * channels + channel] = value }
            }
            if signalAvailable { rendered += 1 }
            resamplePhase += step
            while resamplePhase >= 1 {
                currentSample = nextSample
                nextSample = nextQueuedSample()
                resamplePhase -= 1
            }
        }
        gate.unlock()
        return noErr
    }

    func feed(_ bytes: [UInt8]) {
        guard bytes.count == 640 else { return }
        gate.lock()
        defer { gate.unlock() }
        guard !stopped else { return }
        if queued + 320 > capacity {
            readIndex = (readIndex + 320) % capacity
            queued -= 320
            dropped += 1
        }
        for i in 0..<320 {
            let value = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
            samples[writeIndex] = Float(Int16(bitPattern: value)) / 32768.0
            writeIndex = (writeIndex + 1) % capacity
        }
        queued += 320
    }

    func droppedFrames() -> Int {
        gate.lock(); defer { gate.unlock() }
        return dropped
    }

    func renderedFrames() -> Int {
        gate.lock(); defer { gate.unlock() }
        return Int(Double(rendered) / (outputRate * 0.02))
    }

    func stop() {
        gate.lock()
        stopped = true
        queued = 0
        let currentUnit = unit
        unit = nil
        gate.unlock()
        if let currentUnit {
            _ = AudioOutputUnitStop(currentUnit)
            _ = AudioUnitUninitialize(currentUnit)
            _ = AudioComponentInstanceDispose(currentUnit)
        }
    }
}

/// Separate, opt-in return path for ChatGPT output. BlackHole 16ch must be
/// selected as the ChatGPT playback device. The monitor goes only to an
/// explicitly chosen physical output; the phone uplink is off by default.
/// Samples live in fixed in-memory rings and are not written to logs/disk.
final class LiveAIReplyCapture {
    let phoneQueue = RealtimeAudioBuffer()
    private let monitorQueue = RealtimeAudioBuffer()
    private let engine = AVAudioEngine()
    private let monitor: LiveMacSpeaker
    private let lock = NSLock()
    private var stopped = false
    private var capturedSamples = 0
    private var peakRMS = 0.0
    private var windowPeakRMS = 0.0

    init(virtualInput: AudioDeviceID, physicalOutput: AudioDeviceID) throws {
        self.monitor = try LiveMacSpeaker(deviceID: physicalOutput)
        let input = engine.inputNode
        guard let unit = input.audioUnit else {
            monitor.stop()
            throw LiveAudioFailure.reason("AI_RETURN_NO_INPUT_UNIT")
        }
        var selected = virtualInput
        let size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                    kAudioUnitScope_Global, 0, &selected, size) == noErr else {
            monitor.stop()
            throw LiveAudioFailure.reason("AI_RETURN_INPUT_SELECT_FAILED")
        }
        var actual: AudioDeviceID = 0
        var actualSize = size
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                    kAudioUnitScope_Global, 0, &actual, &actualSize) == noErr,
              actual == selected else {
            monitor.stop()
            throw LiveAudioFailure.reason("AI_RETURN_INPUT_MISMATCH")
        }

        let source = input.inputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: 16000, channels: 1,
                                         interleaved: false),
              let converter = AVAudioConverter(from: source, to: target),
              let converted = AVAudioPCMBuffer(pcmFormat: target,
                                               frameCapacity: 4096) else {
            monitor.stop()
            throw LiveAudioFailure.reason("AI_RETURN_FORMAT_UNSUPPORTED")
        }
        converter.channelMap = [0]
        // Do not even buffer a caller-facing PCM frame until separately
        // authorized; monitoring uses its own independent queue.
        phoneQueue.setCaptureEnabled(false)
        monitorQueue.setCaptureEnabled(true)
        // Only this named virtual device is tapped. If it is set as the
        // macOS system output, other applications may ALSO feed this device.
        // User is warned to silence other apps before enabling PSTN uplink.
        // BlackHole 16ch is a multichannel virtual device. Previously
        // converter.channelMap=[0] silently lost GPT if WebKit wrote stereo
        // content to another channel pair. Choose the loudest real source
        // channel from the virtual device before downmixing; this has no
        // effect on the Mac's global output routing.
        var selectedSourceChannel = 0
        input.installTap(onBus: 0, bufferSize: 1024, format: source) {
            [weak self, converter, converted] buffer, _ in
            guard let self else { return }
            if let channels = buffer.floatChannelData {
                let count = Int(buffer.frameLength)
                let n = min(Int(buffer.format.channelCount), 16)
                if count > 0 && n > 1 {
                    var bestIndex = selectedSourceChannel
                    var bestPower = 0.0
                    var selectedPower = 0.0
                    let stride = Int(buffer.format.channelCount)
                    for channel in 0..<n {
                        var power = 0.0
                        for frame in 0..<count {
                            let sample = buffer.format.isInterleaved
                                ? channels[0][frame * stride + channel]
                                : channels[channel][frame]
                            power += Double(sample) * Double(sample)
                        }
                        if channel == selectedSourceChannel { selectedPower = power }
                        if power > bestPower {
                            bestPower = power
                            bestIndex = channel
                        }
                    }
                    // Move only if the selected channel is nearly silent
                    // compared with another active one; stereo voices must
                    // not flip channels on every small volume fluctuation.
                    if bestIndex != selectedSourceChannel &&
                       bestPower / Double(count) > 0.000_009 &&
                       selectedPower < bestPower * 0.08 {
                        selectedSourceChannel = bestIndex
                        converter.channelMap = [NSNumber(value: bestIndex)]
                    }
                }
            }
            converted.frameLength = 0
            var supplied = false
            var err: NSError?
            _ = converter.convert(to: converted, error: &err) { _, status in
                if supplied {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard err == nil, converted.frameLength > 0,
                  let data = converted.floatChannelData?[0] else { return }
            let count = Int(converted.frameLength)
            var power = 0.0
            for i in 0..<count {
                let v = Double(data[i])
                power += v * v
            }
            let rms = sqrt(power / Double(count))
            self.phoneQueue.appendFloatSamples(data, count: count)
            self.monitorQueue.appendFloatSamples(data, count: count)
            self.lock.lock()
            self.capturedSamples += count
            self.peakRMS = max(self.peakRMS, rms)
            self.windowPeakRMS = max(self.windowPeakRMS, rms)
            self.lock.unlock()
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            phoneQueue.setCaptureEnabled(false)
            monitorQueue.setCaptureEnabled(false)
            monitor.stop()
            throw LiveAudioFailure.reason("AI_RETURN_CAPTURE_START")
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.monitorLoop()
        }
    }

    private func monitorLoop() {
        var pacer = AudioFramePacer()
        while true {
            lock.lock()
            let isStopped = stopped
            lock.unlock()
            if isStopped { break }
            let wait = pacer.waitNanoseconds(now: DispatchTime.now().uptimeNanoseconds)
            if wait > 0 {
                usleep(useconds_t(max(100, min(20_000, wait / 1_000))))
                continue
            }
            monitor.feed(monitorQueue.nextFrame())
        }
    }

    func setPhoneForwarding(_ enabled: Bool) {
        // Clears old speech on every on/off transition. No pre-consent
        // buffered audio can leak when the user enables forwarding later.
        phoneQueue.setCaptureEnabled(enabled)
    }
    func nextPhoneFrame() -> [UInt8] { phoneQueue.nextFrame() }

    func statistics() -> (captured: Int, monitorDropped: Int, uplinkUnderflow: Int, peakRMS: Double, recentRMS: Double) {
        lock.lock()
        let samples = capturedSamples
        let peak = peakRMS
        let recent = windowPeakRMS
        windowPeakRMS = 0
        lock.unlock()
        return (samples / 320, monitor.droppedFrames(), phoneQueue.statistics().underflowFrames, peak, recent)
    }

    func stop() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true
        lock.unlock()
        phoneQueue.setCaptureEnabled(false)
        monitorQueue.setCaptureEnabled(false)
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        monitor.stop()
    }
}
#endif
