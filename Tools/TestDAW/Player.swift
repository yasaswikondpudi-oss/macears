import CoreAudio
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("TestDAW: \(message)\n".utf8))
    exit(1)
}

enum Clock {
    static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * secondsPerTick }
    static func ticks(_ seconds: Double) -> UInt64 { UInt64(seconds / secondsPerTick) }
    static var now: Double { seconds(mach_absolute_time()) }
}

enum Device {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func byDefault() -> AudioObjectID {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    static func withUID(_ uid: String) -> AudioObjectID? {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size)
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { self.uid(of: $0) == uid }
    }

    static func uid(of id: AudioObjectID) -> String {
        var address = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        withUnsafeMutablePointer(to: &uid) { _ = AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return uid?.takeRetainedValue() as String? ?? ""
    }

    static func rate(of id: AudioObjectID) -> Double {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate)
        return rate
    }

    /// Changes take effect a little later, so this waits for it.
    static func setRate(_ rate: Double, of id: AudioObjectID) {
        guard self.rate(of: id) != rate else { return }
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var rate = rate
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &rate)
        for _ in 0..<100 where self.rate(of: id) != rate { usleep(20_000) }
        if self.rate(of: id) != rate { fail("the device refuses \(rate) Hz") }
    }
}

/// Plays a stretch of sound the way a DAW does: the audio device runs all the
/// time, whether or not there is anything to hear. Also listens to the device's
/// own input, where BlackHole returns everything that reached it.
final class Player {
    let device: AudioObjectID
    let rate: Double

    /// Written before playing, read by the audio thread.
    private struct Shared {
        var sound: UnsafeMutablePointer<Float>
        var frames = 0
        var repeats = false
        var firstChannel = 0
        /// Set to ask for a start. The audio thread answers in `startedAt`.
        var isPlaying = false
        var position = 0
        var startedAt: UInt64 = 0
        var heard: Float = 0
        /// The loudest input in every hundredth of a second of the sound.
        var heardOverTime: UnsafeMutablePointer<Float>
        var windows = 0
    }

    private let shared = UnsafeMutablePointer<Shared>.allocate(capacity: 1)
    private var proc: AudioDeviceIOProcID?

    /// - Parameter stereo: interleaved left and right.
    init(device: AudioObjectID, firstChannel: Int = 0, stereo: [Float], repeats: Bool) {
        self.device = device
        rate = Device.rate(of: device)
        let sound = UnsafeMutablePointer<Float>.allocate(capacity: stereo.count)
        sound.initialize(from: stereo, count: stereo.count)
        let windows = stereo.count / 2 / Int(rate / 100) + 1
        let heard = UnsafeMutablePointer<Float>.allocate(capacity: windows)
        heard.initialize(repeating: 0, count: windows)
        shared.initialize(to: Shared(sound: sound, frames: stereo.count / 2, repeats: repeats, firstChannel: firstChannel,
                                     heardOverTime: heard, windows: windows))
        let shared = shared, framesPerWindow = Int(rate / 100)
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, output, outputTime in
            Player.render(shared, input, output, outputTime.pointee.mHostTime, framesPerWindow)
        }
        guard status == noErr, proc != nil else { fail("could not open the device, error \(status)") }
    }

    func start() {
        let status = AudioDeviceStart(device, proc)
        if status != noErr { fail("could not start the device, error \(status)") }
    }

    func stop() { AudioDeviceStop(device, proc) }

    /// Starts from the top and returns when, on the machine's clock, the first frame is heard.
    func play() -> Double {
        shared.pointee.startedAt = 0
        shared.pointee.position = 0
        shared.pointee.isPlaying = true
        for _ in 0..<2000 {
            if shared.pointee.startedAt != 0 { return Clock.seconds(shared.pointee.startedAt) }
            usleep(1000)
        }
        fail("the device is not running")
    }

    func quiet() { shared.pointee.isPlaying = false }

    /// The loudest thing that reached the device since the last time this was asked.
    func heard() -> Float {
        defer { shared.pointee.heard = 0 }
        return shared.pointee.heard
    }

    var heardOverTime: [Float] { (0..<shared.pointee.windows).map { shared.pointee.heardOverTime[$0] } }

    private static func render(_ shared: UnsafeMutablePointer<Shared>, _ input: UnsafePointer<AudioBufferList>,
                               _ output: UnsafeMutablePointer<AudioBufferList>, _ time: UInt64, _ framesPerWindow: Int) {
        var peak: Float = 0
        for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for i in 0..<Int(buffer.mDataByteSize) / 4 { peak = max(peak, abs(data[i])) }
        }
        shared.pointee.heard = max(shared.pointee.heard, peak)

        let isPlaying = shared.pointee.isPlaying, sound = shared.pointee.sound, length = shared.pointee.frames
        if isPlaying, shared.pointee.startedAt == 0 { shared.pointee.startedAt = time }
        let start = shared.pointee.position
        var channel = 0, frames = 0
        for buffer in UnsafeMutableAudioBufferListPointer(output) {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
            frames = Int(buffer.mDataByteSize) / 4 / channels
            for side in 0..<2 {
                let at = shared.pointee.firstChannel + side - channel
                guard isPlaying, at >= 0, at < channels else { continue }
                for i in 0..<frames {
                    var from = start + i
                    if shared.pointee.repeats { from %= length } else if from >= length { break }
                    data[i * channels + at] = sound[from * 2 + side]
                }
            }
            channel += channels
        }
        if isPlaying {
            let window = start / framesPerWindow
            if window < shared.pointee.windows { shared.pointee.heardOverTime[window] = max(shared.pointee.heardOverTime[window], peak) }
            shared.pointee.position = start + frames
        }
    }
}
