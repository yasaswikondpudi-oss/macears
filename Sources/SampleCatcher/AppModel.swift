import AppKit
import CatcherCore
import MacAudio
import Observation
import UniformTypeIdentifiers

/// Everything the window shows, and every choice the user made.
@MainActor @Observable
final class AppModel {
    // MARK: Choices, remembered between launches

    var source: SourceApp? {
        didSet {
            defaults.set(source?.url.path, forKey: "sourcePath")
            updateOpenApps()
            guard source != oldValue, isListening else { return }
            if let source { recorder.start(source, isMuted: isMuted) } else { stop() }
        }
    }
    var isMuted: Bool {
        didSet {
            defaults.set(isMuted, forKey: "isMuted")
            recorder.setMuted(isMuted)
        }
    }
    var recording: RecorderSettings {
        didSet {
            defaults.set(recording.trigger.rawValue, forKey: "trigger")
            defaults.set(recording.leadIn, forKey: "leadIn")
            defaults.set(recording.stopAfter, forKey: "stopAfter")
            defaults.set(recording.silence.rawValue, forKey: "silence")
            recorder.configure(settings: recording, output: output)
        }
    }
    var output: RecorderEngine.Output {
        didSet {
            defaults.set(output.folder.path, forKey: "folderPath")
            defaults.set(output.prefix, forKey: "prefix")
            defaults.set(output.format.rawValue, forKey: "format")
            if output.folder != oldValue.folder { writeError = nil }
            recorder.configure(settings: recording, output: output)
        }
    }

    // MARK: What is going on

    private(set) var isListening = false
    private(set) var connection = AppCapture.State.off
    /// Changes 30 times a second. Only the display may read it.
    private(set) var status = RecorderStatus()
    private(set) var isRecording = false
    /// `nil` until CoreMIDI has answered.
    private(set) var keyboards: [String]?
    /// Open apps to choose from.
    private(set) var openApps: [SourceApp] = []
    private(set) var isSourceOpen = false
    private(set) var samples: [RecordedSample] = []

    // Reasons for a notice.
    private(set) var isMacOSAsking = false
    private(set) var silentKey: Int?
    /// Level of a noise that keeps the current sample from ending, in decibels.
    private(set) var hiss: Int?
    private(set) var writeError: String?
    var renameError: String?

    let player = Player()

    @ObservationIgnored private let recorder: Recorder
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var askingTimer: Task<Void, Never>?
    @ObservationIgnored private var silentKeyTimer: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        let defaults = UserDefaults.standard
        func number(_ key: String, _ fallback: Double) -> Double {
            defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key)
        }
        func choice<Choice: RawRepresentable<String>>(_ key: String, _ fallback: Choice) -> Choice {
            defaults.string(forKey: key).flatMap { Choice(rawValue: $0) } ?? fallback
        }
        let recording = RecorderSettings(
            trigger: choice("trigger", .midiKey), leadIn: number("leadIn", 0.5), stopAfter: number("stopAfter", 0.5),
            silence: choice("silence", .absolute)
        )
        let folder = defaults.string(forKey: "folderPath").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let output = RecorderEngine.Output(
            folder: folder ?? URL.musicDirectory.appending(path: "SampleCatcher", directoryHint: .isDirectory),
            prefix: defaults.string(forKey: "prefix") ?? "", format: choice("format", .int24)
        )
        self.recording = recording
        self.output = output
        isMuted = defaults.bool(forKey: "isMuted")
        recorder = Recorder(settings: recording, output: output)

        let remembered = defaults.string(forKey: "sourcePath").map { URL(fileURLWithPath: $0) }
        if let remembered, FileManager.default.fileExists(atPath: remembered.path) {
            source = SourceApp(url: remembered)
        } else {
            source = Self.findFLStudio()
        }
    }

    /// Called once the window is there.
    func opened() {
        samples = SampleArchive.load()
        connectRecorder()
        updateOpenApps()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateOpenApps() }
            })
        }
        // For the automatic tests: open -a "Sample Catcher" --args -listensAtLaunch YES
        if defaults.bool(forKey: "listensAtLaunch") { start() }
    }

    private func connectRecorder() {
        recorder.onStatus = { [weak self] status in
            guard let self, isListening else { return }
            if isRecording != (status.state == .recording) { isRecording.toggle() }
            let hiss = status.residue.map { Int(Decibels.of($0).rounded()) }
            if self.hiss != hiss { self.hiss = hiss }
            // Nobody is looking while FL Studio covers the window.
            if NSApp.occlusionState.contains(.visible) { self.status = status }
        }
        recorder.onConnection = { [weak self] in self?.connectionChanged($0) }
        recorder.onKeyboards = { [weak self] in self?.keyboards = $0 }
        recorder.onSample = { [weak self] in self?.add($0) }
        recorder.onSilentKey = { [weak self] in self?.keyStayedSilent($0) }
        recorder.onWriteError = { [weak self] in self?.writeError = $0.localizedDescription }
        recorder.prepare()
    }

    // MARK: Listening

    func start() {
        guard let source, !isListening else { return }
        player.stop()
        isListening = true
        writeError = nil
        recorder.start(source, isMuted: isMuted)
    }

    func stop(then done: @escaping @MainActor () -> Void = {}) {
        isListening = false
        recorder.stop { [weak self] in
            self?.status = RecorderStatus()
            self?.isRecording = false
            self?.hiss = nil
            self?.silentKey = nil
            done()
        }
    }

    func finishSample() { recorder.finishSample() }

    private func connectionChanged(_ state: AppCapture.State) {
        connection = state
        askingTimer?.cancel()
        isMacOSAsking = false
        guard state == .connecting else { return }
        // Connecting takes a fraction of a second, unless macOS is asking for permission.
        askingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.isMacOSAsking = true }
        }
    }

    private func keyStayedSilent(_ note: Int) {
        silentKey = note
        silentKeyTimer?.cancel()
        silentKeyTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.silentKey = nil }
        }
    }

    /// FL Studio calls the middle C of the keyboard C5, most other programs C4.
    func noteName(_ note: Int) -> String {
        MidiMessages.noteName(note, octaveOfMiddleC: source?.isFLStudio == true ? 5 : 4)
    }

    // MARK: The app to record

    var sourceName: String { source?.name ?? "App" }

    /// Lets the user pick any app, open or not.
    func chooseApp() {
        let panel = NSOpenPanel()
        panel.message = "Choose the app you want to record."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { source = SourceApp(url: url) }
    }

    func openSource() {
        guard let url = source?.url else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func updateOpenApps() {
        openApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .compactMap { SourceApp($0) }
            .reduce(into: []) { apps, app in if !apps.contains(where: { $0.id == app.id }) { apps.append(app) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        isSourceOpen = source?.runningApps.isEmpty == false
        if source == nil, let studio = openApps.first(where: \.isFLStudio) { source = studio }
    }

    /// The newest FL Studio, open or just installed.
    private static func findFLStudio() -> SourceApp? {
        let open = NSWorkspace.shared.runningApplications.compactMap { SourceApp($0) }.first(where: \.isFLStudio)
        let installed = (try? FileManager.default.contentsOfDirectory(at: URL(filePath: "/Applications"), includingPropertiesForKeys: nil)) ?? []
        return open ?? installed.filter { $0.pathExtension == "app" }.map(SourceApp.init(url:)).filter(\.isFLStudio)
            .max { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Samples

    private func add(_ sample: RecordedSample) {
        samples.insert(sample, at: 0)
        silentKey = nil
        writeError = nil
        SampleArchive.save(samples)
    }

    func rename(_ sample: RecordedSample, to name: String) {
        guard let index = samples.firstIndex(where: { $0.id == sample.id }) else { return }
        do {
            samples[index].url = try FileNaming.rename(sample.url, to: name)
            SampleArchive.save(samples)
        } catch {
            renameError = "“\(sample.name)” couldn’t be renamed. \(error.localizedDescription)"
        }
    }

    func moveToTrash(_ sample: RecordedSample) {
        if player.sample == sample.id { player.stop() }
        try? FileManager.default.trashItem(at: sample.url, resultingItemURL: nil)
        if !FileManager.default.fileExists(atPath: sample.url.path) { samples.removeAll { $0.id == sample.id } }
        SampleArchive.save(samples)
    }

    func showInFinder(_ sample: RecordedSample) { NSWorkspace.shared.activateFileViewerSelecting([sample.url]) }

    /// Files the user moved or deleted in the Finder. A disk that is merely
    /// disconnected may come back.
    func forgetMissingFiles() {
        let files = FileManager.default
        let missing = samples.filter {
            !files.fileExists(atPath: $0.url.path) && files.fileExists(atPath: $0.url.deletingLastPathComponent().path)
        }
        guard !missing.isEmpty else { return }
        samples.removeAll { sample in missing.contains { $0.id == sample.id } }
        SampleArchive.save(samples)
    }

    // MARK: The folder

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.message = "Choose where new samples are saved."
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = output.folder
        if panel.runModal() == .OK, let url = panel.url { output.folder = url }
    }

    func showFolder() {
        try? FileManager.default.createDirectory(at: output.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(output.folder)
    }

    // MARK: Permission

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }

    func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

extension RecordedSample {
    var name: String { url.deletingPathExtension().lastPathComponent }
}

/// Remembers the list of samples between launches. The files themselves are
/// ordinary files in the user's folder.
enum SampleArchive {
    private static let file = URL.applicationSupportDirectory.appending(path: "SampleCatcher/samples.json")

    static func load() -> [RecordedSample] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([RecordedSample].self, from: data)) ?? []
    }

    static func save(_ samples: [RecordedSample]) {
        guard let data = try? JSONEncoder().encode(Array(samples.prefix(300))) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
