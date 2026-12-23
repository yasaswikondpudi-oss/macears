import CaptureFIFO
import Foundation

/// A finished sample on disk.
public struct RecordedSample: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var url: URL
    /// When its sound began.
    public var date: Date
    public var duration: Double
    /// Every key played, once each, in the order they were first pressed.
    public var notes: [Int]
    /// Seconds from pressing the key to hearing it.
    public var keyToSound: Double?
    public var peak: Float
    public var format: SampleFormat
    /// Times the Mac couldn't keep up and sound went missing.
    public var dropouts: Int
    public var ending: Take.Ending
    /// Loudness over time, for drawing. 0…1.
    public var waveform: [Float]

    /// Louder than the file format can hold.
    public var isClipped: Bool { format != .float32 && peak > 1 }
}

/// What to draw: the last seconds of the timeline and what was caught in them.
public struct ScopeStrip: Equatable, Sendable {
    public struct Region: Equatable, Sendable {
        /// Seconds on the timeline.
        public var fileStart: Double
        public var soundStart: Double
        /// `nil` while it is being recorded.
        public var fileEnd: Double?
    }

    /// Peak levels, newest last.
    public var peaks: [Float] = []
    public var secondsPerPeak: Double = 0.01
    /// Timeline position of the strip's right edge, in seconds.
    public var end: Double = 0
    public var regions: [Region] = []
    public var keys: [Double] = []

    public init() {}
}

public struct RecorderStatus: Equatable, Sendable {
    public var state: TakeDetector.State = .listening
    /// The loudest moment of the last twentieth of a second.
    public var level: Float = 0
    /// Length of the file being recorded, in seconds.
    public var elapsed: Double = 0
    /// Seconds of silence so far at the end of it.
    public var quietFor: Double = 0
    /// A faint noise that never fades is keeping the recording going. This is its level.
    public var residue: Float?
    public var scope = ScopeStrip()

    public init() {}
}

/// Turns a stream of audio and key presses into WAV files. Not thread-safe:
/// everything happens on the queue that owns it.
public final class RecorderEngine {
    public struct Output: Equatable, Sendable {
        public var folder: URL
        public var prefix: String
        public var format: SampleFormat

        public init(folder: URL, prefix: String = "", format: SampleFormat = .int24) {
            self.folder = folder
            self.prefix = prefix
            self.format = format
        }
    }

    public let sampleRate: Double
    public var settings: RecorderSettings {
        didSet { detector.settings = settings }
    }
    public var output: Output

    public var onSample: (RecordedSample) -> Void = { _ in }
    /// A key was pressed and the app stayed silent.
    public var onKeyWithoutSound: (_ note: Int) -> Void = { _ in }
    public var onWriteError: (Error) -> Void = { _ in }

    private let history: AudioHistory
    private let detector: TakeDetector
    private let dateNow: () -> Date
    private var latest = 0.0            // machine time of the last tick
    private var writer: TakeWriter?
    private var dropoutsAtStart = 0

    private var left: [Float] = []
    private var right: [Float] = []

    // Drawing.
    private static let secondsPerPeak = 0.01
    private let framesPerPeak: Int
    private var peaks: [Float]
    private var peaksEnd: Int64 = 0     // frames already turned into peaks
    private var regions: [(start: Int64, sound: Int64, end: Int64?)] = []
    private var recentKeys: [Int64] = []

    public init(sampleRate: Double, settings: RecorderSettings, output: Output,
                stripSeconds: Double = 8, dateNow: @escaping () -> Date = Date.init) {
        self.sampleRate = sampleRate
        self.settings = settings
        self.output = output
        self.dateNow = dateNow
        history = AudioHistory(sampleRate: sampleRate, seconds: 15)
        detector = TakeDetector(sampleRate: sampleRate, settings: settings)
        framesPerPeak = max(1, Int(sampleRate * Self.secondsPerPeak))
        peaks = Array(repeating: 0, count: Int(stripSeconds / Self.secondsPerPeak))
    }

    // MARK: Input

    /// Takes in everything waiting in the queue from the audio thread.
    public func drain(_ fifo: OpaquePointer, seconds: (_ ticks: UInt64) -> Double) {
        var block = capture_block()
        while capture_fifo_peek(fifo, &block) {
            let count = Int(block.frames)
            if left.count < count {
                left = Array(repeating: 0, count: count)
                right = Array(repeating: 0, count: count)
            }
            capture_fifo_read(fifo, &left, &right)
            let hasTime = block.flags & UInt32(CAPTURE_HOST_TIME_VALID) != 0
            let hasSampleTime = block.flags & UInt32(CAPTURE_SAMPLE_TIME_VALID) != 0
            let time = hasTime ? seconds(block.hostTime) : history.time(ofFrame: history.endFrame) ?? latest
            append(left: left, right: right, count: count, time: time, sampleTime: hasSampleTime ? block.sampleTime : nil)
        }
    }

    public func append(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int, time: Double, sampleTime: Double?) {
        history.append(left: left, right: right, count: count, time: time, sampleTime: sampleTime)
    }

    /// From now on audio comes from another device at the same sample rate.
    public func deviceChanged() { history.deviceChanged() }

    /// - Parameter time: when it was pressed, in seconds on the machine's clock.
    public func keyPressed(note: Int, velocity: Int, time: Double) {
        guard let frame = history.frame(at: time) else { return }
        detector.keyPressed(KeyPress(frame: frame, note: note, velocity: velocity))
        recentKeys.append(frame)
    }

    /// Finishes the current sample right away.
    public func stopNow() { detector.stopNow() }

    /// Call many times a second.
    /// - Parameter now: seconds on the machine's clock.
    public func tick(now: Double) {
        latest = now
        history.fillStall(now: now)
        detector.process(history) { handle($0) }
    }

    /// Saves what is being recorded, because the source is going away.
    public func finishEverything(now: Double) {
        detector.stopNow()
        tick(now: now)
    }

    // MARK: Writing files

    private func handle(_ event: TakeEvent) {
        switch event {
        case .began(let take):
            dropoutsAtStart = history.dropouts
            regions.append((take.fileStart, take.soundStart, nil))
            do {
                writer = try TakeWriter(folder: output.folder, sampleRate: sampleRate, format: output.format)
            } catch {
                onWriteError(error)
            }

        case .silence(let count):
            write { try $0.appendSilence(Int(count)) }

        case .audio(let range):
            write { writer in
                try history.forEachStretch(in: range) { _, left, right, count in
                    try writer.append(left: left, right: right, count: count)
                }
            }

        case .ended(let take):
            if !regions.isEmpty { regions[regions.count - 1].end = take.fileEnd }
            write { writer in
                let date = self.date(of: take.soundStart)
                let url = try writer.close(name: FileNaming.automaticName(prefix: output.prefix, date: date))
                onSample(RecordedSample(
                    id: UUID(), url: url, date: date,
                    duration: Double(writer.frames) / sampleRate,
                    notes: take.keys.reduce(into: []) { if !$0.contains($1.note) { $0.append($1.note) } },
                    keyToSound: take.keyToSound,
                    peak: take.peak, format: writer.format,
                    dropouts: history.dropouts - dropoutsAtStart,
                    ending: take.ending, waveform: writer.waveform(bars: 64)
                ))
            }
            writer = nil

        case .keyWithoutSound(let key):
            onKeyWithoutSound(key.note)
        }
    }

    private func write(_ body: (TakeWriter) throws -> Void) {
        guard let writer else { return }
        do {
            try body(writer)
        } catch {
            // Reported once. The rest of this sample is let go.
            writer.discard()
            self.writer = nil
            onWriteError(error)
        }
    }

    private func date(of frame: Int64) -> Date {
        dateNow().addingTimeInterval((history.time(ofFrame: frame) ?? latest) - latest)
    }

    // MARK: What the window shows

    public func status() -> RecorderStatus {
        updatePeaks()
        var status = RecorderStatus()
        status.state = detector.state
        status.level = peaks.suffix(5).max() ?? 0

        if let take = detector.take {
            status.elapsed = Double(history.endFrame - take.fileStart) / sampleRate
            status.quietFor = Double(max(0, history.endFrame - 1 - take.lastSound)) / sampleRate
            status.residue = residue(since: take.soundStart)
        }

        let first = peaksEnd - Int64(peaks.count * framesPerPeak)
        regions.removeAll { ($0.end ?? .max) < first }
        recentKeys.removeAll { $0 < first }
        status.scope.peaks = peaks
        status.scope.secondsPerPeak = Double(framesPerPeak) / sampleRate
        status.scope.end = Double(peaksEnd) / sampleRate
        status.scope.regions = regions.map {
            .init(fileStart: Double($0.start) / sampleRate, soundStart: Double($0.sound) / sampleRate,
                  fileEnd: $0.end.map { Double($0) / sampleRate })
        }
        status.scope.keys = recentKeys.map { Double($0) / sampleRate }
        return status
    }

    private func updatePeaks() {
        let whole = history.endFrame / Int64(framesPerPeak) * Int64(framesPerPeak)
        let first = max(peaksEnd, whole - Int64(peaks.count * framesPerPeak), 0)
        guard whole > first else { return }
        var fresh = Array(repeating: Float(0), count: Int(whole - first) / framesPerPeak)
        history.forEachStretch(in: first..<whole) { frame, left, right, count in
            for i in 0..<count {
                let at = Int(frame + Int64(i) - first) / framesPerPeak
                fresh[at] = max(fresh[at], abs(left[i]), abs(right[i]))
            }
        }
        peaks.removeFirst(fresh.count)
        peaks.append(contentsOf: fresh)
        peaksEnd = whole
    }

    /// Finds a hiss that will never fade out: very quiet, not silent, and steady
    /// for three seconds. A long reverb tail keeps falling, so it doesn't count.
    private func residue(since start: Int64) -> Float? {
        let window = Int(3 / Self.secondsPerPeak)
        guard history.endFrame - start > Int64(window * framesPerPeak) else { return nil }
        let recent = peaks.suffix(window)
        guard let loudest = recent.max(), let quietest = recent.min(),
              quietest > settings.silence.amplitude, loudest < Decibels.amplitude(-40),
              loudest < quietest * 4 else { return nil }
        return loudest
    }
}

/// Writes one sample to a hidden file and gives it its name once it is
/// complete, so half a sample never shows up in FL Studio's browser.
private final class TakeWriter {
    let format: SampleFormat
    var frames: Int { wav.frames }

    private let wav: WavWriter
    private let folder: URL
    /// The last few milliseconds, kept back until it is known whether they are the end.
    private var heldLeft: [Float] = []
    private var heldRight: [Float] = []
    private let fade: Int
    private var peaks: [Float] = []
    private var peakFrames = 0
    private let framesPerPeak: Int

    init(folder: URL, sampleRate: Double, format: SampleFormat) throws {
        self.folder = folder
        self.format = format
        fade = max(1, Int(sampleRate * 0.01))
        framesPerPeak = max(1, Int(sampleRate * 0.01))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        wav = try WavWriter(url: folder.appendingPathComponent(".\(UUID().uuidString).recording"),
                            sampleRate: sampleRate, format: format)
    }

    func append(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) throws {
        for i in 0..<count {
            let level = max(abs(left[i]), abs(right[i]))
            if peakFrames % framesPerPeak == 0 { peaks.append(level) } else if level > peaks[peaks.count - 1] { peaks[peaks.count - 1] = level }
            peakFrames += 1
        }
        heldLeft.append(contentsOf: UnsafeBufferPointer(start: left, count: count))
        heldRight.append(contentsOf: UnsafeBufferPointer(start: right, count: count))
        let ready = heldLeft.count - fade
        guard ready > 0 else { return }
        try wav.append(left: heldLeft, right: heldRight, count: ready)
        heldLeft.removeFirst(ready)
        heldRight.removeFirst(ready)
    }

    func appendSilence(_ count: Int) throws {
        let chunk = [Float](repeating: 0, count: min(count, 65_536))
        var left = count
        while left > 0 {
            let run = min(left, chunk.count)
            try append(left: chunk, right: chunk, count: run)
            left -= run
        }
    }

    /// Ends the file on exact silence: the last 10 ms ramp down to zero. They are
    /// already below the silence level, unless the sample was stopped by hand.
    func close(name: String) throws -> URL {
        let count = heldLeft.count
        for i in 0..<count {
            let gain = Float(count - 1 - i) / Float(max(1, count))
            heldLeft[i] *= gain
            heldRight[i] *= gain
        }
        try wav.append(left: heldLeft, right: heldRight, count: count)
        try wav.close()
        let url = FileNaming.availableURL(in: folder, name: name)
        try FileManager.default.moveItem(at: wav.url, to: url)
        return url
    }

    func discard() {
        try? wav.close()
        try? FileManager.default.removeItem(at: wav.url)
    }

    func waveform(bars: Int) -> [Float] {
        guard !peaks.isEmpty else { return [] }
        return (0..<bars).map { bar in
            let from = bar * peaks.count / bars
            let to = max(from + 1, (bar + 1) * peaks.count / bars)
            return peaks[from..<min(to, peaks.count)].max() ?? 0
        }
    }
}
