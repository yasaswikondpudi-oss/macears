import CoreAudio
import Foundation

public struct CoreAudioError: LocalizedError, Equatable {
    /// What was being done, like "Creating the tap".
    public let step: String
    public let status: OSStatus

    public var errorDescription: String? { "\(step) failed with error \(Self.code(status))." }

    /// Most of Core Audio's error numbers are four letters, like `!dev`.
    public static func code(_ status: OSStatus) -> String {
        let number = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: number >> $0) }
        return bytes.allSatisfy { (32...126).contains($0) } ? "'\(String(decoding: bytes, as: UTF8.self))'" : String(status)
    }
}

func check(_ status: OSStatus, _ step: String) throws {
    guard status == noErr else { throw CoreAudioError(step: step, status: status) }
}

/// Anything Core Audio has a number for: a device, an app that uses audio, a tap.
public struct AudioObject: Hashable, Sendable {
    public let id: AudioObjectID

    public init(_ id: AudioObjectID) { self.id = id }

    public static let system = AudioObject(AudioObjectID(kAudioObjectSystemObject))

    // MARK: Properties

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Reads a plain number. `nil` if the object is gone or doesn't have this property.
    public func number<Value: Numeric>(_ selector: AudioObjectPropertySelector, as type: Value.Type) -> Value? {
        var address = Self.address(selector, kAudioObjectPropertyScopeGlobal)
        var value: Value = 0
        var size = UInt32(MemoryLayout<Value>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    @discardableResult
    public func set<Value: Numeric>(_ selector: AudioObjectPropertySelector, to value: Value) -> OSStatus {
        var address = Self.address(selector, kAudioObjectPropertyScopeGlobal)
        return withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Value>.size), $0)
        }
    }

    public func objects(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObject] {
        var address = Self.address(selector, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids) == noErr else { return [] }
        // The list can have become shorter between the two calls.
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).filter { $0 != kAudioObjectUnknown }.map(AudioObject.init)
    }

    public func text(_ selector: AudioObjectPropertySelector) -> String? {
        reference(selector, to: CFString.self) as String?
    }

    func reference<Object: AnyObject>(_ selector: AudioObjectPropertySelector, to type: Object.Type) -> Object? {
        var address = Self.address(selector, kAudioObjectPropertyScopeGlobal)
        var reference: Unmanaged<Object>?
        var size = UInt32(MemoryLayout<Unmanaged<Object>?>.size)
        let status = withUnsafeMutablePointer(to: &reference) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        return status == noErr ? reference?.takeRetainedValue() : nil
    }
}

// MARK: - Devices

public extension AudioObject {
    static var defaultOutput: AudioObject? {
        system.number(kAudioHardwarePropertyDefaultOutputDevice, as: AudioObjectID.self)
            .flatMap { $0 == kAudioObjectUnknown ? nil : AudioObject($0) }
    }

    static var devices: [AudioObject] { system.objects(kAudioHardwarePropertyDevices) }

    var name: String { text(kAudioObjectPropertyName) ?? "?" }
    var deviceUID: String? { text(kAudioDevicePropertyDeviceUID) }
    var sampleRate: Double? { number(kAudioDevicePropertyNominalSampleRate, as: Double.self) }

    /// The number of channels in each of a device's output streams.
    var outputStreams: [Int] {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        // A list of unknown length, so it needs memory of its own.
        let memory = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
                                                      alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { memory.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, memory) == noErr else { return [] }
        let buffers = UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.map { Int($0.mNumberChannels) }
    }
}

// MARK: - Apps that use audio

public extension AudioObject {
    /// One for every process that is connected to macOS's audio system.
    static var processes: [AudioObject] { system.objects(kAudioHardwarePropertyProcessObjectList) }

    var pid: pid_t? { number(kAudioProcessPropertyPID, as: pid_t.self) }
    /// Its audio device is running, whether or not anything can be heard.
    var isRunningOutput: Bool { number(kAudioProcessPropertyIsRunningOutput, as: UInt32.self) == 1 }
    var outputDevices: [AudioObject] { objects(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput) }
}

// MARK: - The machine's clock

public enum HostClock {
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    public static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * secondsPerTick }
    public static func ticks(_ seconds: Double) -> UInt64 { UInt64(seconds / secondsPerTick) }
    public static var now: Double { seconds(mach_absolute_time()) }
}
