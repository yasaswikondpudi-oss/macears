import CatcherCore
import Foundation

/// The whole recorder without its window: listens to an app and to the MIDI
/// keyboards, and turns what it hears into files. Made once, kept forever.
public final class Recorder {
    public var onSample: @MainActor (RecordedSample) -> Void = { _ in }
    /// About 30 times a second while listening.
    public var onStatus: @MainActor (RecorderStatus) -> Void = { _ in }
    public var onConnection: @MainActor (AppCapture.State) -> Void = { _ in }
    public var onKeyboards: @MainActor ([String]) -> Void = { _ in }
    /// A key was pressed and the app stayed silent.
    public var onSilentKey: @MainActor (_ note: Int) -> Void = { _ in }
    public var onWriteError: @MainActor (Error) -> Void = { _ in }

    private let capture = AppCapture()
    private let keyboards = MidiKeyboards()

    /// Runs the engine. Independent of the window, which may be busy.
    private let queue = DispatchQueue(label: "local.samplecatcher.recorder", qos: .userInteractive)
    // Only touched on `queue`.
    private var settings: RecorderSettings
    private var output: RecorderEngine.Output
    private var engine: RecorderEngine?
    private var feed: CaptureFeed?
    private var isListening = false
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var ticks = 0
    private var isStatusOnItsWay = false
    private var silentKeysInARow = 0

    public init(settings: RecorderSettings, output: RecorderEngine.Output) {
        self.settings = settings
        self.output = output
    }

    /// Finds the MIDI keyboards. Call once the callbacks are set.
    public func prepare() {
        // `self` lives as long as the app, so nothing here needs to be weak.
        capture.onState = { [self] state in DispatchQueue.main.async { self.onConnection(state) } }
        capture.onFeed = { [self] feed in queue.async { self.use(feed) } }
        keyboards.onChange = { [self] names in DispatchQueue.main.async { self.onKeyboards(names) } }
        keyboards.onKey = { [self] note, velocity, ticks in
            queue.async { self.engine?.keyPressed(note: note, velocity: velocity, time: HostClock.seconds(ticks)) }
        }
        keyboards.start()
    }

    // MARK: Control

    public func start(_ source: SourceApp, isMuted: Bool) {
        queue.async { [self] in
            isListening = true
            silentKeysInARow = 0
            engine?.finishEverything(now: HostClock.now)        // another app until now
            guard timer == nil else { return }
            // Keeps macOS from slowing the app down while its window is hidden behind FL Studio.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                             reason: "Waiting for sound to record")
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(2))
            timer.setEventHandler { [self] in tick() }
            timer.resume()
            self.timer = timer
        }
        capture.start(source, isMuted: isMuted)
    }

    /// Saves what is being recorded and lets go of the app.
    public func stop(then done: @escaping @MainActor () -> Void = {}) {
        capture.stop()
        queue.async { [self] in
            isListening = false
            timer?.cancel()
            timer = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            if let engine, let feed {
                engine.drain(feed.fifo, seconds: HostClock.seconds)
                engine.finishEverything(now: HostClock.now)
            }
            engine = nil
            feed = nil
            DispatchQueue.main.async { done() }
        }
    }

    /// Ends the current sample right now, without waiting for silence.
    public func finishSample() {
        queue.async { [self] in engine?.stopNow() }
    }

    public func setMuted(_ isMuted: Bool) { capture.setMuted(isMuted) }

    public func configure(settings: RecorderSettings, output: RecorderEngine.Output) {
        queue.async { [self] in
            self.settings = settings
            self.output = output
            engine?.settings = settings
            engine?.output = output
        }
    }

    // MARK: On `queue`

    private func use(_ new: CaptureFeed) {
        guard isListening else { return }
        if let engine, let feed { engine.drain(feed.fifo, seconds: HostClock.seconds) }
        feed = new
        if let engine, engine.sampleRate == new.sampleRate {
            engine.deviceChanged()
        } else {
            engine?.finishEverything(now: HostClock.now)
            engine = makeEngine(sampleRate: new.sampleRate)
        }
    }

    private func makeEngine(sampleRate: Double) -> RecorderEngine {
        let engine = RecorderEngine(sampleRate: sampleRate, settings: settings, output: output)
        engine.onSample = { [self] sample in
            silentKeysInARow = 0
            DispatchQueue.main.async { self.onSample(sample) }
        }
        engine.onKeyWithoutSound = { [self] note in
            silentKeysInARow += 1
            // Usually the user's doing: a muted channel, a key without a sample. But
            // macOS has been seen to go deaf after an overload, and only a new
            // connection helps then.
            if silentKeysInARow % 2 == 0 { capture.reconnect() }
            DispatchQueue.main.async { self.onSilentKey(note) }
        }
        engine.onWriteError = { [self] error in DispatchQueue.main.async { self.onWriteError(error) } }
        return engine
    }

    private func tick() {
        guard let engine, let feed else { return }
        engine.drain(feed.fifo, seconds: HostClock.seconds)
        engine.tick(now: HostClock.now)
        ticks += 1
        // If the window is slow, it gets fewer updates instead of a growing pile of them.
        guard ticks % 4 == 0, !isStatusOnItsWay else { return }
        isStatusOnItsWay = true
        let status = engine.status()
        DispatchQueue.main.async { [self] in
            onStatus(status)
            queue.async { self.isStatusOnItsWay = false }
        }
    }
}
