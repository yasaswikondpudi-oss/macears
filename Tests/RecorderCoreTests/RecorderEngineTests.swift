import CaptureFIFO
import XCTest
@testable import RecorderCore

/// The whole chain, from the audio thread's queue to files on disk.
final class RecorderEngineTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// 14:32:07.482 local time, at machine time 500 s.
    private let began: Date = {
        var parts = DateComponents(year: 2026, month: 12, day: 23, hour: 14, minute: 32, second: 7)
        parts.nanosecond = 482_000_000
        return Calendar.current.date(from: parts)!
    }()

    private final class Session {
        let engine: RecorderEngine
        let fifo = capture_fifo_create(48_000, 512)!
        var samples: [RecordedSample] = []
        var errors: [Error] = []
        var silentKeys: [Int] = []
        var now = 500.0

        init(began: Date, rate: Double, settings: RecorderSettings, output: RecorderEngine.Output) {
            var machine: () -> Double = { 500 }
            engine = RecorderEngine(sampleRate: rate, settings: settings, output: output,
                                    dateNow: { began.addingTimeInterval(machine() - 500) })
            machine = { [unowned self] in self.now }
            engine.onSample = { [unowned self] in samples.append($0) }
            engine.onWriteError = { [unowned self] in errors.append($0) }
            engine.onKeyWithoutSound = { [unowned self] in silentKeys.append($0) }
        }

        deinit { capture_fifo_destroy(fifo) }

        /// Plays a signal in real-time-sized steps. Audio arrives 10 ms after it happened, keys at once.
        func play(_ signal: Signal, keys: [(time: Double, note: Int)] = [], losing lost: ClosedRange<Double>? = nil,
                  each: (Double) -> Void = { _ in }) {
            let block = 256, start = now
            var keys = keys, at = 0
            while at < signal.samples.count {
                let count = min(block, signal.samples.count - at)
                let time = Double(at) / signal.sampleRate
                if !(lost?.contains(time) ?? false) {
                    var interleaved = [Float](repeating: 0, count: count * 2)
                    for i in 0..<count { interleaved[2 * i] = signal.samples[at + i]; interleaved[2 * i + 1] = -signal.samples[at + i] }
                    interleaved.withUnsafeBufferPointer { pointer in
                        var source = capture_source(samples: pointer.baseAddress, channels: 2, frames: UInt32(count))
                        XCTAssertTrue(capture_fifo_write(fifo, &source, 1, UInt64((start + time) * 1e9), Double(at), 3))
                    }
                }
                at += count
                now = start + Double(at) / signal.sampleRate + 0.010
                while let key = keys.first, start + key.time <= now {
                    engine.keyPressed(note: key.note, velocity: 100, time: start + key.time)
                    keys.removeFirst()
                }
                engine.drain(fifo) { Double($0) / 1e9 }
                engine.tick(now: now)
                each(time)
            }
        }
    }

    private func session(rate: Double = 48_000, _ settings: RecorderSettings = .init(), prefix: String = "",
                         format: SampleFormat = .int24, folder: URL? = nil) -> Session {
        Session(began: began, rate: rate, settings: settings,
                output: .init(folder: folder ?? self.folder, prefix: prefix, format: format))
    }

    func testPlayingTwoKeysMakesTwoPerfectFiles() throws {
        for rate in [44_100.0, 48_000, 96_000] {
            let session = session(rate: rate, format: .float32, folder: folder.appendingPathComponent("\(Int(rate))/new"))
            var signal = Signal(sampleRate: rate, seconds: 5)
            signal.hit(at: 1.012, length: 0.7)
            signal.hit(at: 3.015, length: 0.4, frequency: 440)
            session.play(signal, keys: [(1, 60), (3, 64)])

            XCTAssertEqual(session.samples.count, 2)
            XCTAssertEqual(session.samples.map(\.notes), [[60], [64]])
            XCTAssertEqual(session.samples[0].keyToSound!, 0.012, accuracy: 0.0001)
            for sample in session.samples {
                let file = try WavFile(sample.url)
                XCTAssertEqual(file.sampleRate, Int(rate))
                XCTAssertEqual(Double(file.left.count) / rate, sample.duration, accuracy: 1e-9)
                let onset = Int((sample.notes == [60] ? 1.012 : 3.015) * rate + 0.5), lead = Int(rate / 2)
                XCTAssertEqual(file.left.firstIndex { $0 != 0 }, lead)
                XCTAssertEqual(file.left.map(Float.init), Array(signal.samples[(onset - lead)..<(onset - lead + file.left.count)]),
                               "every sample must be exactly what the app played")
                XCTAssertEqual(file.right, file.left.map { -$0 })
                XCTAssertEqual(file.left.count - 1 - file.left.lastIndex { abs($0) > 0x1p-24 }!, lead)
            }
        }
    }

    func testFileIsNamedAfterTheMomentTheSoundBegan() {
        let session = session(prefix: "")
        var signal = Signal(seconds: 3)
        signal.hit(at: 1, length: 0.3)                          // one second after 14:32:07.482
        session.play(signal, keys: [(0.99, 60)])
        XCTAssertEqual(session.samples.map(\.url.lastPathComponent), ["14-32-08-482.wav"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["14-32-08-482.wav"],
                       "nothing else may be left in the folder")
    }

    func testNotesAreListedOnceInTheOrderPlayed() {
        let session = session()
        var signal = Signal(seconds: 4)
        signal.hit(at: 1.01, length: 2)
        // A keyboard that sends every key through two ports, then the same key again.
        session.play(signal, keys: [(1, 64), (1.0001, 64), (1.001, 60), (1.0011, 60), (1.8, 64)])
        XCTAssertEqual(session.samples.map(\.notes), [[64, 60]])
    }

    func testRenaming() throws {
        let session = session(prefix: "Pad")
        var signal = Signal(seconds: 5)
        signal.hit(at: 1, length: 0.3)
        signal.hit(at: 3, length: 0.3)
        session.play(signal, keys: [(0.99, 60), (2.99, 60)])
        XCTAssertEqual(session.samples[0].url.lastPathComponent, "Pad 14-32-08-482.wav")

        let first = try FileNaming.rename(session.samples[0].url, to: " My fat kick: v2 ")
        XCTAssertEqual(first.lastPathComponent, "My fat kick- v2.wav")
        XCTAssertEqual(try WavFile(first).sampleRate, 48_000)
        let second = try FileNaming.rename(session.samples[1].url, to: "My fat kick- v2")
        XCTAssertEqual(second.lastPathComponent, "My fat kick- v2 2.wav", "another sample is never overwritten")
        XCTAssertEqual(try FileNaming.rename(second, to: "MY FAT KICK- V2 2").lastPathComponent, "MY FAT KICK- V2 2.wav")
        XCTAssertEqual(try FileNaming.rename(first, to: "  "), first)
        XCTAssertEqual(try FileNaming.rename(first, to: "My fat kick- v2.WAV"), first, "a typed ending isn't doubled")
        XCTAssertThrowsError(try FileNaming.rename(folder.appendingPathComponent("gone.wav"), to: "x"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
    }

    func testStoppingByHandEndsOnExactSilence() throws {
        let session = session(.init(trigger: .anySound), format: .float32)
        var signal = Signal(seconds: 3)
        signal.constant(from: 1, to: 3, level: 0.5)
        var stopped = false
        session.play(signal) { time in
            if time > 2, !stopped { session.engine.stopNow(); stopped = true }
        }
        XCTAssertEqual(session.samples.map(\.ending), [.stoppedByHand])
        let file = try WavFile(session.samples[0].url)
        XCTAssertEqual(file.left.last, 0)
        XCTAssertEqual(abs(file.left[file.left.count - 1000]), 0.5, "only the last 10 ms are faded")
        XCTAssertLessThan(abs(file.left[file.left.count - 100]), 0.12)
    }

    func testQuittingSavesTheSampleInProgress() throws {
        let session = session()
        var signal = Signal(seconds: 2)
        signal.constant(from: 1, to: 2, level: 0.5)
        session.play(signal, keys: [(1, 60)])
        XCTAssertTrue(session.samples.isEmpty)
        session.engine.finishEverything(now: session.now)
        XCTAssertEqual(session.samples.count, 1)
        XCTAssertEqual(try WavFile(session.samples[0].url).left.count, 72_000, accuracy: 600)
    }

    func testDropoutsAreNoticedAndKeepTheTiming() throws {
        let session = session(format: .float32)
        var signal = Signal(seconds: 4)
        signal.constant(from: 1, to: 2, level: 0.5)
        session.play(signal, keys: [(1, 60)], losing: 1.4...1.45)
        XCTAssertEqual(session.samples.map(\.dropouts), [1])
        XCTAssertEqual(session.samples[0].duration, 2, accuracy: 0.001)
        let clean = self.session(prefix: "clean")
        clean.play(signal, keys: [(1, 60)])
        XCTAssertEqual(clean.samples.map(\.dropouts), [0])
    }

    func testAppThatClosesItsAudioDeviceStillFinishesTheSample() {
        let session = session()
        var signal = Signal(seconds: 1.5)
        signal.constant(from: 1, to: 1.5, level: 0.5)
        session.play(signal, keys: [(1, 60)])                    // and then no more audio callbacks at all
        for _ in 0..<150 { session.now += 0.01; session.engine.tick(now: session.now) }
        XCTAssertEqual(session.samples.map(\.ending), [.silence])
        XCTAssertEqual(session.samples.first?.duration ?? 0, 1.5, accuracy: 0.001)
    }

    func testClippingIsReportedOnlyWhereItHappens() {
        var signal = Signal(seconds: 3)
        signal.constant(from: 1, to: 1.5, level: 1.2)
        let fixed = session(format: .int24)
        fixed.play(signal, keys: [(1, 60)])
        XCTAssertEqual(fixed.samples.map(\.isClipped), [true])
        let float = session(prefix: "f", format: .float32)
        float.play(signal, keys: [(1, 60)])
        XCTAssertEqual(float.samples.map(\.isClipped), [false])
        XCTAssertEqual(float.samples[0].peak, 1.2)
    }

    func testUnwritableFolderIsReportedOnceAndRecordingGoesOn() throws {
        let blocked = folder.appendingPathComponent("file")
        try Data("x".utf8).write(to: blocked)                    // a file where the folder should be
        let session = session(folder: blocked)
        var signal = Signal(seconds: 5)
        signal.hit(at: 1, length: 0.3)
        signal.hit(at: 3, length: 0.3)
        session.play(signal, keys: [(1, 60), (3, 60)]) { time in
            if time > 2 { session.engine.output.folder = self.folder }
        }
        XCTAssertEqual(session.errors.count, 1)
        XCTAssertEqual(session.samples.count, 1)
    }

    func testStatusForTheWindow() {
        let session = session(.init(stopAfter: 1))
        var signal = Signal(seconds: 4)
        signal.constant(from: 1.5, to: 2, level: 0.25)
        var seen: [Double: RecorderStatus] = [:]
        session.play(signal, keys: [(1.2, 60)]) { time in
            for moment in [1.0, 1.4, 1.8, 2.5, 3.9] where seen[moment] == nil && time >= moment { seen[moment] = session.engine.status() }
        }
        XCTAssertEqual([1.0, 1.4, 1.8, 2.5, 3.9].map { seen[$0]!.state }, [.listening, .waitingForSound, .recording, .recording, .listening])
        XCTAssertEqual(seen[1.8]!.level, 0.25)
        XCTAssertEqual(seen[1.8]!.elapsed, 0.8, accuracy: 0.02)
        XCTAssertEqual(seen[1.8]!.quietFor, 0, accuracy: 0.001)
        XCTAssertEqual(seen[2.5]!.quietFor, 0.5, accuracy: 0.02)
        XCTAssertNil(seen[2.5]!.scope.regions[0].fileEnd)
        let strip = seen[3.9]!.scope
        XCTAssertEqual(strip.regions, [.init(fileStart: 1, soundStart: 1.5, fileEnd: 3)])
        XCTAssertEqual(strip.keys, [1.2])
        let loud = strip.peaks.indices.filter { strip.peaks[$0] > 0 }.map { strip.end - Double(strip.peaks.count - $0) * strip.secondsPerPeak }
        XCTAssertEqual(loud.first!, 1.5, accuracy: 0.011)
        XCTAssertEqual(loud.last!, 1.99, accuracy: 0.011)
    }

    func testHissThatNeverFadesIsPointedOutButALongTailIsNot() {
        var hiss = Signal(seconds: 8)
        hiss.constant(from: 1, to: 1.5, level: 0.5)
        hiss.constant(from: 1.5, to: 8, level: Decibels.amplitude(-92))
        let noisy = session()
        noisy.play(hiss, keys: [(1, 60)])
        XCTAssertEqual(Decibels.of(noisy.engine.status().residue ?? 0), -92, accuracy: 0.1)

        var reverb = Signal(seconds: 8)
        for i in 48_000..<reverb.samples.count { reverb.samples[i] = 0.5 * exp(-Float(i - 48_000) / 40_000) * (i % 2 == 0 ? 1 : -1) }
        let clean = session(prefix: "r")
        var pointedOut = false
        clean.play(reverb, keys: [(1, 60)]) { _ in if clean.engine.status().residue != nil { pointedOut = true } }
        XCTAssertFalse(pointedOut)
    }

    func testKeyWithoutSound() {
        let session = session()
        session.play(Signal(seconds: 12), keys: [(1, 62)])
        XCTAssertEqual(session.silentKeys, [62])
    }
}

private func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) is not close to \(b)", file: file, line: line)
}
