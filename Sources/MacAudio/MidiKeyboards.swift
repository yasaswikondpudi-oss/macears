import CatcherCore
import CoreMIDI
import Foundation
import os

/// Listens to every connected MIDI keyboard, next to FL Studio and any other
/// app: macOS hands the same keys to all of them.
public final class MidiKeyboards {
    /// Called the moment a key goes down, on a thread of CoreMIDI's.
    public var onKey: (_ note: Int, _ velocity: Int, _ hostTicks: UInt64) -> Void = { _, _, _ in }
    /// Called on the main thread with the names of all keyboards.
    public var onChange: ([String]) -> Void = { _ in }

    /// The first contact with CoreMIDI can take a while, so none of this happens on the main thread.
    private let queue = DispatchQueue(label: "local.samplecatcher.midi", qos: .userInitiated)
    private var client = MIDIClientRef()
    private var port = MIDIPortRef()
    private var connected: Set<MIDIEndpointRef> = []

    public init() {}

    public func start() {
        queue.async { [self] in
            do {
                try check(MIDIClientCreateWithBlock("Sample Catcher" as CFString, &client) { [weak self] notification in
                    guard let self, notification.pointee.messageID == .msgSetupChanged else { return }
                    queue.async { self.connectAll() }
                }, "Opening MIDI")
                try check(MIDIInputPortCreateWithProtocol(client, "Keys" as CFString, ._1_0, &port) { [weak self] events, _ in
                    self?.receive(events)
                }, "Opening a MIDI input")
            } catch {
                Logger(subsystem: "local.samplecatcher", category: "midi").error("\(error.localizedDescription, privacy: .public)")
            }
            connectAll()
        }
    }

    private func connectAll() {
        let sources = (0..<MIDIGetNumberOfSources()).map(MIDIGetSource).filter { $0 != 0 && !isOffline($0) }
        for source in sources where !connected.contains(source) { MIDIPortConnectSource(port, source, nil) }
        connected = Set(sources)
        let names = sources.map(name)
        DispatchQueue.main.async { [self] in onChange(names) }
    }

    private func receive(_ events: UnsafePointer<MIDIEventList>) {
        for packet in events.unsafeSequence() {
            for key in MidiMessages.pressedKeys(in: packet.words()) {
                let ticks = packet.pointee.timeStamp
                onKey(key.note, key.velocity, ticks == 0 ? mach_absolute_time() : ticks)    // 0 means "now"
            }
        }
    }

    private func name(_ source: MIDIEndpointRef) -> String {
        var name: Unmanaged<CFString>?
        MIDIObjectGetStringProperty(source, kMIDIPropertyDisplayName, &name)
        return name?.takeRetainedValue() as String? ?? "MIDI"
    }

    private func isOffline(_ source: MIDIEndpointRef) -> Bool {
        var offline: Int32 = 0
        MIDIObjectGetIntegerProperty(source, kMIDIPropertyOffline, &offline)
        return offline != 0
    }
}
