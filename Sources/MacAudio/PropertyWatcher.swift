import CoreAudio

/// Calls back when something changes in Core Audio. Lives as long as the app.
final class PropertyWatcher {
    struct Property: Hashable {
        let object: AudioObject
        let selector: AudioObjectPropertySelector
        var scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    }

    /// `audioRestarted` means every device, tap and listener from before is gone.
    /// Called on a thread of Core Audio's.
    private let onChange: (_ audioRestarted: Bool) -> Void
    private var watched: Set<Property> = []

    init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange }

    func watch(_ properties: Set<Property>) {
        // Plain functions instead of blocks: Swift wraps a closure anew on each
        // call, so Core Audio can't recognise a block it is asked to remove.
        let context = Unmanaged.passUnretained(self).toOpaque()
        for property in watched.subtracting(properties) {
            var address = AudioObject.address(property.selector, property.scope)
            AudioObjectRemovePropertyListener(property.object.id, &address, Self.listener, context)
        }
        for property in properties.subtracting(watched) {
            var address = AudioObject.address(property.selector, property.scope)
            AudioObjectAddPropertyListener(property.object.id, &address, Self.listener, context)
        }
        watched = properties
    }

    func forgetAll() { watched = [] }

    private static let listener: AudioObjectPropertyListenerProc = { _, count, addresses, context in
        guard let context else { return noErr }
        let watcher = Unmanaged<PropertyWatcher>.fromOpaque(context).takeUnretainedValue()
        watcher.onChange((0..<Int(count)).contains { addresses[$0].mSelector == kAudioHardwarePropertyServiceRestarted })
        return noErr
    }
}
