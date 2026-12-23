import CoreAudio
import Foundation
import os

/// Keeps a recording of one app going: waits for the app to open, follows it to
/// another audio device, and reconnects when macOS drops the connection.
public final class AppCapture {
    public enum State: Equatable, Sendable {
        case off
        /// If this takes longer than a moment, macOS is asking the user for permission.
        case connecting
        /// The app isn't open, or hasn't used audio since it was opened.
        case waitingForApp
        case running
        case noPermission
        /// The question about permission was never answered. Only opening this app again helps.
        case needsRelaunch
        /// Tried again by itself every few seconds.
        case failed(String)
    }

    /// Called on the main thread.
    public var onState: (State) -> Void = { _ in }
    /// Called on a background queue with every new connection.
    public var onFeed: (CaptureFeed) -> Void = { _ in }

    private let log = Logger(subsystem: "local.samplecatcher", category: "capture")
    /// Creating a tap can block for a long time, so it all happens here.
    private let queue = DispatchQueue(label: "local.samplecatcher.capture", qos: .userInitiated)

    // Only touched on `queue`.
    private var source: SourceApp?
    private var isMuted = false
    private var session: TapSession?
    private var state = State.off
    private var watcher: PropertyWatcher!
    private var timer: DispatchSourceTimer?
    private var isCheckComing = false
    private var callbacks: (count: UInt64, since: Double) = (0, 0)
    private var failures = 0
    private var nextAttempt = 0.0

    public init() {
        watcher = PropertyWatcher { [weak self] audioRestarted in
            guard let self else { return }
            queue.async {
                if audioRestarted {
                    self.log.notice("the audio system restarted")
                    self.watcher.forgetAll()
                    self.disconnect()
                }
                self.checkSoon()
            }
        }
    }

    // MARK: Control, from any thread

    public func start(_ source: SourceApp, isMuted: Bool) {
        queue.async { [self] in
            if source != self.source { disconnect() }
            self.source = source
            self.isMuted = isMuted
            failures = 0
            nextAttempt = 0
            check()
            guard timer == nil else { return }
            // Changes are noticed at once through `watcher`. This is for whatever slips through.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 2, repeating: 2, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.regularCheck() }
            timer.resume()
            self.timer = timer
        }
    }

    public func setMuted(_ isMuted: Bool) {
        queue.async { [self] in
            self.isMuted = isMuted
            if source != nil { check() }
        }
    }

    public func stop() {
        queue.async { [self] in
            source = nil
            timer?.cancel()
            timer = nil
            watcher.watch([])
            disconnect()
            set(.off)
        }
    }

    /// Replaces the connection with a fresh one. For when the app is playing but
    /// nothing arrives. The old one ends only once the new one runs, so nothing
    /// played in between is lost.
    public func reconnect() {
        queue.async { [self] in
            guard let old = session, let processes = source?.audioProcesses(), !processes.isEmpty,
                  let new = try? openSession(processes, old.route) else { return }
            log.notice("replaced the connection")
            session = new
            callbacks = (0, HostClock.now)
            onFeed(new.feed)
            old.close()
        }
    }

    // MARK: Keeping the connection right, on `queue`

    private func checkSoon() {
        // Changes come in bursts, for example when the app switches to another device.
        guard !isCheckComing else { return }
        isCheckComing = true
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.isCheckComing = false
            self?.check()
        }
    }

    private func regularCheck() {
        if let session {
            let now = HostClock.now
            if session.feed.callbacks != callbacks.count {
                callbacks = (session.feed.callbacks, now)
            } else if now - callbacks.since > 1.5, source?.audioProcesses().contains(where: \.isRunningOutput) == true {
                log.error("macOS stopped delivering sound although the app is playing")
                disconnect()
            }
        }
        check()
    }

    private func check() {
        guard let source else { return }
        let processes = source.audioProcesses()
        // An app that isn't playing has no device. Stay where it was last, or
        // where it will most likely start.
        let route = OutputRoute.inUse(by: processes)
            ?? session.flatMap { OutputRoute(device: $0.route.device) }
            ?? AudioObject.defaultOutput.flatMap(OutputRoute.init(device:))
        watch(processes, route?.device)

        guard !processes.isEmpty, let route else {
            disconnect()
            set(.waitingForApp)
            return
        }
        if let session, session.route == route {
            do {
                try session.update(processes: processes, isMuted: isMuted)
                set(.running)
                return
            } catch {
                log.error("could not update the tap: \(error.localizedDescription, privacy: .public)")
            }
        }
        disconnect()
        guard HostClock.now >= nextAttempt else { return }
        connect(processes, route)
    }

    private func connect(_ processes: [AudioObject], _ route: OutputRoute) {
        // A problem stays on display until it is solved, not just until the next attempt.
        switch state {
        case .noPermission, .failed: break
        default: set(.connecting)
        }
        let began = HostClock.now
        do {
            let session = try openSession(processes, route)
            self.session = session
            callbacks = (0, HostClock.now)
            failures = 0
            log.notice("""
                connected to \(processes.count) process(es) on \(route.device.name, privacy: .public) \
                \(String(describing: route.streams), privacy: .public) channels at \(session.feed.sampleRate) Hz, \
                \(String(describing: session.method), privacy: .public), in \(HostClock.now - began, format: .fixed(precision: 3)) s
                """)
            onFeed(session.feed)
            set(.running)
        } catch TapSession.Failure.noPermission {
            log.error("no permission to record other apps")
            // Asked again, in case the user turns it on in System Settings.
            nextAttempt = HostClock.now + 3
            set(.noPermission)
        } catch TapSession.Failure.permissionTimedOut {
            log.error("the permission question timed out")
            nextAttempt = .infinity
            set(.needsRelaunch)
        } catch {
            failures += 1
            nextAttempt = HostClock.now + min(30, pow(2, Double(failures)))
            log.error("connecting failed: \(error.localizedDescription, privacy: .public)")
            set(.failed(error.localizedDescription))
        }
    }

    private func openSession(_ processes: [AudioObject], _ route: OutputRoute) throws -> TapSession {
        guard route.streams.reduce(0, +) > 2 else {
            return try TapSession(processes: processes, route: route, method: .mixdown, isMuted: isMuted)
        }
        do {
            return try TapSession(processes: processes, route: route, method: .streams, isMuted: isMuted)
        } catch let error as CoreAudioError {
            log.error("no direct tap on this device: \(error.localizedDescription, privacy: .public)")
            return try TapSession(processes: processes, route: route, method: .mixdown, isMuted: isMuted)
        }
    }

    private func disconnect() {
        guard let session else { return }
        self.session = nil
        session.close()
        log.notice("disconnected")
    }

    private func watch(_ processes: [AudioObject], _ device: AudioObject?) {
        var properties: Set<PropertyWatcher.Property> = [
            .init(object: .system, selector: kAudioHardwarePropertyServiceRestarted),
            .init(object: .system, selector: kAudioHardwarePropertyProcessObjectList),
            .init(object: .system, selector: kAudioHardwarePropertyDefaultOutputDevice),
        ]
        for process in processes {
            properties.insert(.init(object: process, selector: kAudioProcessPropertyIsRunningOutput))
            properties.insert(.init(object: process, selector: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput))
        }
        if let device {
            properties.insert(.init(object: device, selector: kAudioDevicePropertyNominalSampleRate))
            properties.insert(.init(object: device, selector: kAudioDevicePropertyDeviceIsAlive))
            properties.insert(.init(object: device, selector: kAudioDevicePropertyStreamConfiguration, scope: kAudioObjectPropertyScopeOutput))
        }
        watcher.watch(properties)
    }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        DispatchQueue.main.async { [self] in onState(new) }
    }
}
