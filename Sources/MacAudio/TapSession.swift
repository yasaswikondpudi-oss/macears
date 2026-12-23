import CaptureFIFO
import CoreAudio
import Foundation

/// Sound on its way from the recorded app. Core Audio's real-time thread fills
/// it, the recorder empties it.
public final class CaptureFeed {
    public let fifo: OpaquePointer
    public let sampleRate: Double

    init?(sampleRate: Double) {
        // Four seconds. The recorder would have to be stuck that long to lose anything.
        guard sampleRate > 0, let fifo = capture_fifo_create(UInt32(sampleRate * 4), 8192) else { return nil }
        self.fifo = fifo
        self.sampleRate = sampleRate
    }

    deinit { capture_fifo_destroy(fifo) }

    public var callbacks: UInt64 { capture_fifo_callbacks(fifo) }
    public var dropped: UInt64 { capture_fifo_dropped(fifo) }
}

/// Where an app sends its sound.
public struct OutputRoute: Equatable, Sendable {
    public let device: AudioObject
    public let uid: String
    /// Channels in each stream of the device.
    public let streams: [Int]
    public let sampleRate: Double

    public init?(device: AudioObject) {
        guard let uid = device.deviceUID, let rate = device.sampleRate, rate > 0 else { return nil }
        self.device = device
        self.uid = uid
        streams = device.outputStreams
        sampleRate = rate
    }

    /// The device these processes are playing on right now.
    public static func inUse(by processes: [AudioObject]) -> OutputRoute? {
        // A process that is actually running says more than one that merely has a device open.
        let running = processes.filter(\.isRunningOutput)
        return (running + processes).lazy.flatMap(\.outputDevices).compactMap(OutputRoute.init(device:)).first { !$0.streams.isEmpty }
    }
}

/// A live copy of what one app plays, straight from the app and before any
/// volume control. Nothing is installed for this: macOS calls it a process tap.
public final class TapSession {
    /// How to listen in.
    public enum Method: Equatable, Sendable {
        /// Everything the app plays, mixed to stereo by macOS.
        case mixdown
        /// The device's own channels, exactly as the app fills them. macOS
        /// turns the level down when it mixes many channels to stereo.
        case streams
    }

    public enum Failure: Error, Equatable {
        case noPermission
        /// The question about permission stayed unanswered for a minute. Core
        /// Audio stops working in this process then.
        case permissionTimedOut
    }

    public let feed: CaptureFeed
    public let route: OutputRoute
    public let method: Method

    private var taps: [AudioObject]
    private let recorder: AudioObject
    private let callback: AudioDeviceIOProcID
    private var isClosed = false

    /// Blocks while macOS asks the user for permission, so never on the main thread.
    public init(processes: [AudioObject], route: OutputRoute, method: Method, isMuted: Bool, correctsDrift: Bool = true) throws {
        self.route = route
        self.method = method

        // Undo everything if a later step fails.
        var undo: [() -> Void] = []
        var isComplete = false
        defer { if !isComplete { undo.reversed().forEach { $0() } } }

        let ids = processes.map(\.id)
        let descriptions = switch method {
        case .mixdown: [CATapDescription(stereoMixdownOfProcesses: ids)]
        case .streams: route.streams.indices.map { CATapDescription(processes: ids, deviceUID: route.uid, stream: UInt($0)) }
        }
        var taps: [AudioObject] = []
        for description in descriptions {
            description.name = "Sample Catcher"
            description.uuid = UUID()
            description.isPrivate = true
            description.muteBehavior = Self.muteBehavior(isMuted)
            var id = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateProcessTap(description, &id), "Connecting to the app")
            guard id != kAudioObjectUnknown else { throw CoreAudioError(step: "Connecting to the app", status: kAudioHardwareBadObjectError) }
            taps.append(AudioObject(id))
            undo.append { AudioHardwareDestroyProcessTap(id) }
        }
        self.taps = taps

        // A tap can only be read through a device. This one contains nothing
        // else, and only this app can see it.
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Sample Catcher",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            // Always running, so there is a "before" to include when a sound starts.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: descriptions.map {
                [kAudioSubTapUIDKey: $0.uuid.uuidString, kAudioSubTapDriftCompensationKey: correctsDrift] as [String: Any]
            },
        ]
        var recorderID = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &recorderID), "Creating the recording device")
        let recorder = AudioObject(recorderID)
        self.recorder = recorder
        undo.append { AudioHardwareDestroyAggregateDevice(recorderID) }

        // The app's own rate, so nothing gets converted.
        recorder.set(kAudioDevicePropertyNominalSampleRate, to: route.sampleRate)
        guard let feed = CaptureFeed(sampleRate: recorder.sampleRate ?? route.sampleRate) else {
            throw CoreAudioError(step: "Reserving memory", status: kAudioHardwareUnspecifiedError)
        }
        self.feed = feed

        // The very first time, macOS now asks for permission and this waits for the answer.
        let asked = HostClock.now
        var callback: AudioDeviceIOProcID?
        let attached = capture_fifo_attach(feed.fifo, recorderID, &callback)
        guard HostClock.now - asked < 55 else { throw Failure.permissionTimedOut }
        guard Self.hasPermission(taps[0]) else { throw Failure.noPermission }
        try check(attached, "Preparing to record")
        guard let callback else { throw CoreAudioError(step: "Preparing to record", status: kAudioHardwareUnspecifiedError) }
        undo.append { AudioDeviceDestroyIOProcID(recorderID, callback) }

        try check(AudioDeviceStart(recorderID, callback), "Starting to record")
        self.callback = callback
        isComplete = true
    }

    deinit { close() }

    /// Gives the app its own sound back and stops recording it.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        // Waits for a running callback to return.
        if AudioDeviceStop(recorder.id, callback) != noErr {
            // It may still be called, so its memory has to stay.
            _ = Unmanaged.passRetained(feed)
        }
        AudioDeviceDestroyIOProcID(recorder.id, callback)
        AudioHardwareDestroyAggregateDevice(recorder.id)
        taps.forEach { AudioHardwareDestroyProcessTap($0.id) }
    }

    /// Mutes or unmutes the app, or follows it to other processes, without interrupting the recording.
    public func update(processes: [AudioObject], isMuted: Bool) throws {
        let ids = processes.map(\.id)
        let mute = Self.muteBehavior(isMuted)
        for tap in taps {
            guard let description = tap.reference(kAudioTapPropertyDescription, to: CATapDescription.self) else {
                throw CoreAudioError(step: "Reading the connection", status: kAudioHardwareBadObjectError)
            }
            guard Set(description.processes) != Set(ids) || description.muteBehavior != mute else { continue }
            description.processes = ids
            description.muteBehavior = mute
            try check(Self.write(description, to: tap), "Changing the connection")
        }
    }

    /// The sample rate macOS delivers the tap in.
    public var tapFormat: AudioStreamBasicDescription? {
        var address = AudioObject.address(kAudioTapPropertyFormat, kAudioObjectPropertyScopeGlobal)
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(taps[0].id, &address, 0, nil, &size, &format) == noErr else { return nil }
        return format
    }

    /// Muted only while this app is really recording. If it ever crashed, macOS
    /// would give the muted app its sound back at once.
    private static func muteBehavior(_ isMuted: Bool) -> CATapMuteBehavior { isMuted ? .mutedWhenTapped : .unmuted }

    /// Without permission a tap looks fine but delivers nothing but silence.
    /// Writing to it is what fails.
    private static func hasPermission(_ tap: AudioObject) -> Bool {
        guard let description = tap.reference(kAudioTapPropertyDescription, to: CATapDescription.self) else { return false }
        return write(description, to: tap) == noErr
    }

    private static func write(_ description: CATapDescription, to tap: AudioObject) -> OSStatus {
        var address = AudioObject.address(kAudioTapPropertyDescription, kAudioObjectPropertyScopeGlobal)
        var reference = Unmanaged.passUnretained(description)
        return withExtendedLifetime(description) {
            withUnsafePointer(to: &reference) {
                AudioObjectSetPropertyData(tap.id, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), $0)
            }
        }
    }
}
