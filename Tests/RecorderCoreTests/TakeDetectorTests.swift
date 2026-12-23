import XCTest
@testable import RecorderCore

final class TakeDetectorTests: XCTestCase {
    private let rate = 48_000.0
    private func frame(_ seconds: Double) -> Int64 { Int64((seconds * rate).rounded()) }

    /// Runs a signal through the detector, `block` frames at a time, and collects the finished takes
    /// along with the sound that ended up in each file.
    private func run(_ signal: Signal, keys: [Double] = [], settings: RecorderSettings,
                     blocks: () -> Int = { 512 }, change: ((TakeDetector, Int64) -> Void)? = nil)
        -> (takes: [Take], files: [[Float]], unanswered: [KeyPress], detector: TakeDetector) {
        let history = AudioHistory(sampleRate: signal.sampleRate, seconds: 15)
        let detector = TakeDetector(sampleRate: signal.sampleRate, settings: settings)
        var takes: [Take] = [], files: [[Float]] = [], unanswered: [KeyPress] = []
        var waiting = keys.map { KeyPress(frame: Int64(($0 * signal.sampleRate).rounded()), note: 60, velocity: 100) }
        var at = 0
        while at < signal.samples.count {
            let count = min(blocks(), signal.samples.count - at)
            signal.samples.withUnsafeBufferPointer { all in
                history.append(left: all.baseAddress! + at, right: all.baseAddress! + at, count: count,
                               time: 100 + Double(at) / signal.sampleRate, sampleTime: Double(at))
            }
            at += count
            while let key = waiting.first, key.frame < Int64(at) { detector.keyPressed(waiting.removeFirst()) }
            change?(detector, Int64(at))
            detector.process(history) { event in
                switch event {
                case .began: files.append([])
                case .silence(let count): files[files.count - 1] += Array(repeating: 0, count: Int(count))
                case .audio(let range):
                    history.forEachStretch(in: range) { _, left, _, count in
                        files[files.count - 1] += Array(UnsafeBufferPointer(start: left, count: count))
                    }
                case .ended(let take): takes.append(take)
                case .keyWithoutSound(let key): unanswered.append(key)
                }
            }
        }
        for (take, file) in zip(takes, files) {
            XCTAssertEqual(Int64(file.count), take.fileEnd - take.fileStart, "file length doesn't match the take")
        }
        return (takes, files, unanswered, detector)
    }

    // MARK: What was asked for

    func testKeyStartsASampleAndSilenceEndsIt() {
        var signal = Signal(seconds: 6)
        signal.hit(at: 2.012, length: 1)                       // the app answers 12 ms after the key
        for leadIn in [0, 0.2, 0.5, 1.0] {
            for stopAfter in [0.2, 0.5, 1, 2] {
                let result = run(signal, keys: [2], settings: .init(leadIn: leadIn, stopAfter: stopAfter))
                XCTAssertEqual(result.takes.count, 1)
                let take = result.takes[0], file = result.files[0]
                // The lead-in is counted back from the sound, not from the key.
                XCTAssertEqual(take.soundStart, frame(2.012))
                XCTAssertEqual(take.fileStart, frame(2.012) - frame(leadIn))
                XCTAssertEqual(file.firstIndex { $0 != 0 }, Int(frame(leadIn)))
                // It ends on exactly that much absolute silence.
                XCTAssertEqual(file.count - 1 - file.lastIndex { abs($0) > 0x1p-24 }!, Int(frame(stopAfter)))
                XCTAssertEqual(take.ending, .silence)
                XCTAssertEqual(take.keyToSound!, 0.012, accuracy: 1e-9)
                XCTAssertTrue(result.unanswered.isEmpty)
            }
        }
    }

    func testSoundsWithoutAKeyAreIgnored() {
        var signal = Signal(seconds: 6)
        signal.hit(at: 1, length: 0.3)                         // a preview in the browser
        signal.hit(at: 4.01, length: 0.3)
        let result = run(signal, keys: [4], settings: .init())
        XCTAssertEqual(result.takes.map(\.soundStart), [frame(4.01)])
    }

    func testAnySoundNeedsNoKey() {
        var signal = Signal(seconds: 6)
        signal.hit(at: 1, length: 0.3)
        signal.hit(at: 4, length: 0.3)
        let result = run(signal, settings: .init(trigger: .anySound))
        XCTAssertEqual(result.takes.map(\.soundStart), [frame(1), frame(4)])
        XCTAssertNil(result.takes[0].keyToSound)
    }

    func testKeysPlayedWhileItStillSoundsStayInOneFile() {
        var signal = Signal(seconds: 8)
        signal.hit(at: 1.01, length: 1.5)
        signal.hit(at: 2.01, length: 1.5, frequency: 330)
        signal.hit(at: 3.01, length: 1, frequency: 440)
        signal.hit(at: 6.01, length: 0.5)
        let result = run(signal, keys: [1, 2, 3, 6], settings: .init())
        XCTAssertEqual(result.takes.count, 2)
        XCTAssertEqual(result.takes[0].keys.count, 3)
        XCTAssertEqual(result.takes[0].lastSound, frame(4.01) - 1, accuracy: 4)
        XCTAssertEqual(result.takes[1].keys.count, 1)
    }

    // MARK: Awkward timing

    func testKeyDuringTheClosingSilenceStartsTheNextSample() {
        // The first sample closes at 2.0 s. The second key comes just before, its sound just after.
        var signal = Signal(seconds: 5)
        signal.constant(from: 1.01, to: 1.5, level: 0.3)
        signal.constant(from: 2.005, to: 2.5, level: 0.3)
        let result = run(signal, keys: [1, 1.99], settings: .init())
        XCTAssertEqual(result.takes.map(\.soundStart), [frame(1.01), frame(2.005)])
        guard result.takes.count == 2 else { return }
        XCTAssertEqual(result.takes[1].keyToSound!, 0.015, accuracy: 1e-9)
        XCTAssertEqual(result.takes[0].keys.count, 1)
    }

    func testPreviousSampleNeverLeaksIntoTheLeadIn() {
        // Only 0.3 s of silence lies between the two, but the lead-in is a whole second.
        var signal = Signal(seconds: 5)
        signal.constant(from: 1, to: 2, level: 0.3)
        signal.constant(from: 2.3, to: 3, level: 0.3)
        let result = run(signal, keys: [1, 2.29], settings: .init(leadIn: 1, stopAfter: 0.2))
        XCTAssertEqual(result.takes.count, 2)
        XCTAssertEqual(result.files[1].firstIndex { $0 != 0 }, Int(frame(1)), "lead-in must be clean and a full second long")
    }

    func testLeadInBeforeAnythingWasRecordedIsSilence() {
        var signal = Signal(seconds: 3)
        signal.hit(at: 0.1, length: 0.3)
        let result = run(signal, keys: [0.09], settings: .init(leadIn: 1))
        XCTAssertEqual(result.files[0].firstIndex { $0 != 0 }, Int(frame(1)))
    }

    func testChordIsMeasuredFromTheFirstFinger() {
        var signal = Signal(seconds: 4)
        signal.hit(at: 2.02, length: 0.5)
        let result = run(signal, keys: [0.5, 2, 2.008, 2.015], settings: .init())
        XCTAssertEqual(result.takes[0].keyToSound!, 0.02, accuracy: 1e-9)
        XCTAssertEqual(result.takes[0].keys.count, 3, "the unanswered key at 0.5 s isn't part of the chord")
    }

    func testSoundThatSeemsToStartJustBeforeItsKeyKeepsItsAttack() {
        // Audio and MIDI clocks can disagree by a few milliseconds.
        var signal = Signal(seconds: 4)
        signal.constant(from: 1.997, to: 2.5, level: 0.4)
        let result = run(signal, keys: [2], settings: .init(leadIn: 0))
        XCTAssertEqual(result.takes[0].soundStart, frame(1.997))
        XCTAssertEqual(result.takes[0].keyToSound, 0)
    }

    func testKeyWhileSomethingElseIsPlayingStartsAtTheKey() {
        var signal = Signal(seconds: 5)
        signal.constant(from: 0.5, to: 3, level: 0.2)
        let result = run(signal, keys: [2], settings: .init())
        XCTAssertEqual(result.takes[0].soundStart, frame(2))
    }

    func testKeyWithoutSoundIsReportedOnceAndLeavesNoFile() {
        let result = run(Signal(seconds: 14), keys: [1, 1.5], settings: .init())
        XCTAssertTrue(result.takes.isEmpty)
        XCTAssertEqual(result.unanswered.map(\.frame), [frame(1.5)])
        XCTAssertEqual(result.detector.state, .listening)
    }

    func testSlowPadIsStillCaught() {
        var signal = Signal(seconds: 9)
        signal.hit(at: 5, length: 1)
        XCTAssertEqual(run(signal, keys: [0.5], settings: .init()).takes.count, 1)
    }

    // MARK: Silence

    func testAbsoluteSilenceWaitsForTheVeryLastBitOfATail() {
        var signal = Signal(seconds: 5)
        signal.constant(from: 1, to: 1.5, level: 0.5)
        signal.constant(from: 1.5, to: 3, level: Decibels.amplitude(-130))
        let absolute = run(signal, keys: [1], settings: .init())
        XCTAssertEqual(absolute.takes[0].lastSound, frame(3) - 1)
        let relaxed = run(signal, keys: [1], settings: .init(silence: .minus90))
        XCTAssertEqual(relaxed.takes[0].lastSound, frame(1.5) - 1)
    }

    func testSilenceMustLastExactlyAsLongAsChosen() {
        // 0.2 s are 9600 frames. One frame less keeps the sample going, whatever the block size.
        for (gap, expected) in [(9_599, 1), (9_600, 2), (9_601, 2)] {
            var signal = Signal(seconds: 2)
            signal.samples[20_000] = 0.5
            signal.samples[20_000 + gap + 1] = 0.5
            for block in [1, 480, 96_000] {
                let result = run(signal, settings: .init(trigger: .anySound, stopAfter: 0.2)) { block }
                XCTAssertEqual(result.takes.count, expected, "\(gap) silent frames, blocks of \(block)")
                XCTAssertEqual(result.takes[0].fileEnd, expected == 2 ? 29_601 : 39_201)
            }
        }
    }

    func testInaudibleNoiseNeverStartsASample() {
        var signal = Signal(seconds: 3)
        signal.constant(from: 0, to: 3, level: Decibels.amplitude(-100))
        XCTAssertTrue(run(signal, settings: .init(trigger: .anySound)).takes.isEmpty)
    }

    func testTailHoveringAtTheSilenceLevelDoesNotStartAnotherSample() {
        var signal = Signal(seconds: 5)
        signal.constant(from: 1, to: 1.5, level: 0.5)
        signal.constant(from: 1.5, to: 2.3, level: Decibels.amplitude(-61))
        signal.constant(from: 2.3, to: 2.4, level: Decibels.amplitude(-58))
        let result = run(signal, settings: .init(trigger: .anySound, silence: .minus60))
        XCTAssertEqual(result.takes.count, 1)
    }

    func testEndlessSoundIsSavedAtTheLimitAndNotRecordedAgain() {
        var signal = Signal(seconds: 12)
        signal.constant(from: 1, to: 8, level: 0.2)
        signal.hit(at: 10, length: 0.5)
        let result = run(signal, settings: .init(trigger: .anySound, maxLength: 3))
        XCTAssertEqual(result.takes.map(\.ending), [.tooLong, .silence])
        XCTAssertEqual(result.files[0].count, Int(frame(3)))
        XCTAssertEqual(result.takes[1].soundStart, frame(10))
    }

    func testStoppingByHand() {
        var signal = Signal(seconds: 8)
        signal.constant(from: 1, to: 5, level: 0.2)
        signal.hit(at: 7, length: 0.3)
        var stopped = false
        let result = run(signal, settings: .init(trigger: .anySound)) { 480 } change: { detector, now in
            if now >= 96_000, !stopped { detector.stopNow(); stopped = true }
        }
        XCTAssertEqual(result.takes.map(\.ending), [.stoppedByHand, .silence])
        XCTAssertEqual(result.takes[0].fileEnd, 96_000)
        XCTAssertEqual(result.takes[1].soundStart, frame(7))
    }

    // MARK: Against a second, independent implementation

    /// Works out the takes in one go from the whole recording, the slow and obvious way.
    private func obviousTakes(_ samples: [Float], settings: RecorderSettings) -> [Range<Int>] {
        let quiet = Int(frame(settings.stopAfter)), silence = settings.silence.amplitude
        var takes: [Range<Int>] = [], at = 0
        while let start = samples[at...].firstIndex(where: { abs($0) > settings.starting }) {
            // Walk back to where the sound became audible, across gaps shorter than 10 ms.
            var began = start
            let floor = max(takes.last.map { $0.upperBound - quiet } ?? 0, start - Int(frame(0.25)))
            var probe = start - 1
            while probe >= floor, began - probe < Int(frame(0.01)) {
                if abs(samples[probe]) > settings.audible { began = probe }
                probe -= 1
            }
            var last = began
            for i in began..<samples.count where abs(samples[i]) > silence {
                if i - last > quiet { break }
                last = i
            }
            guard last + 1 + quiet <= samples.count else { break }
            takes.append(began..<(last + 1 + quiet))
            at = last + 1 + quiet
            if at >= samples.count { break }
        }
        return takes
    }

    // Four parts, so they can run side by side.
    func testMatchesTheObviousAnswerOnRandomRecordings1() { compareWithTheObviousAnswer(seeds: 1...100) }
    func testMatchesTheObviousAnswerOnRandomRecordings2() { compareWithTheObviousAnswer(seeds: 101...200) }
    func testMatchesTheObviousAnswerOnRandomRecordings3() { compareWithTheObviousAnswer(seeds: 201...300) }
    func testMatchesTheObviousAnswerOnRandomRecordings4() { compareWithTheObviousAnswer(seeds: 301...400) }

    private func compareWithTheObviousAnswer(seeds: ClosedRange<UInt64>) {
        var takesSeen = 0
        for seed in seeds {
            var dice = Dice(seed)
            var signal = Signal(sampleRate: 48_000, seconds: 1.5)
            for _ in 0..<Int.random(in: 1...6, using: &dice) {
                let from = Double.random(in: 0...1.4, using: &dice)
                let level = Decibels.amplitude(Double.random(in: -150...0, using: &dice))
                signal.constant(from: from, to: from + Double.random(in: 0.0001...0.3, using: &dice), level: level)
            }
            let settings = RecorderSettings(
                trigger: .anySound, leadIn: 0.05, stopAfter: [0.02, 0.1, 0.25].randomElement(using: &dice)!,
                silence: SilenceLevel.allCases.randomElement(using: &dice)!)
            let biggest = [1, 37, 512, 9_000].randomElement(using: &dice)!
            let result = run(signal, settings: settings) { Int.random(in: 1...biggest, using: &dice) }
            let expected = obviousTakes(signal.samples, settings: settings)
            takesSeen += expected.count
            XCTAssertEqual(result.takes.map { Int($0.soundStart)..<Int($0.fileEnd) }, expected, "seed \(seed)")
            for (take, file) in zip(result.takes, result.files) {
                XCTAssertEqual(Array(file.suffix(Int(take.fileEnd - take.soundStart))),
                               Array(signal.samples[Int(take.soundStart)..<Int(take.fileEnd)]), "seed \(seed)")
            }
        }
        XCTAssertGreaterThan(takesSeen, 75, "the random recordings should actually contain samples")
    }
}

private func XCTAssertEqual(_ a: Int64, _ b: Int64, accuracy: Int64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) is not close to \(b)", file: file, line: line)
}
