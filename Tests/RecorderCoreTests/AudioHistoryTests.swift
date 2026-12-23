import XCTest
@testable import RecorderCore

final class AudioHistoryTests: XCTestCase {
    private func append(_ history: AudioHistory, _ values: [Float], time: Double, sampleTime: Double?) {
        history.append(left: values, right: values.map { -$0 }, count: values.count, time: time, sampleTime: sampleTime)
    }

    private func contents(_ history: AudioHistory, _ range: Range<Int64>) -> [Float] {
        var result: [Float] = []
        history.forEachStretch(in: range) { _, left, right, count in
            for i in 0..<count {
                XCTAssertEqual(right[i], -left[i])
                result.append(left[i])
            }
        }
        return result
    }

    func testKeepsTheNewestFrames() {
        let history = AudioHistory(sampleRate: 10, seconds: 1)
        for i in 0..<7 { append(history, [Float(i * 3 + 1), Float(i * 3 + 2), Float(i * 3 + 3)], time: Double(i) * 0.3, sampleTime: Double(i * 3)) }
        XCTAssertEqual(history.endFrame, 21)
        XCTAssertEqual(history.oldestFrame, 11)
        XCTAssertEqual(contents(history, 0..<100), (12...21).map(Float.init))
        XCTAssertEqual(contents(history, 13..<16), [14, 15, 16])
    }

    func testBlockLongerThanTheHistory() {
        let history = AudioHistory(sampleRate: 10, seconds: 1)
        append(history, (1...25).map(Float.init), time: 0, sampleTime: 0)
        XCTAssertEqual(contents(history, 0..<100), (16...25).map(Float.init))
    }

    func testMissingAudioBecomesSilenceOfTheSameLength() {
        let history = AudioHistory(sampleRate: 100, seconds: 10)
        append(history, [1, 1], time: 5, sampleTime: 1000)
        append(history, [2, 2], time: 5.05, sampleTime: 1005)       // three frames never arrived
        XCTAssertEqual(contents(history, 0..<100), [1, 1, 0, 0, 0, 2, 2])
        XCTAssertEqual(history.dropouts, 1)
    }

    func testJitteryClockAloneNeverCutsOrStretchesSound() {
        let history = AudioHistory(sampleRate: 48_000, seconds: 10)
        for i in 0..<500 {
            let jitter = i % 2 == 0 ? 0.004 : -0.004
            append(history, Array(repeating: 1, count: 480), time: Double(i) * 0.01 + jitter, sampleTime: Double(i * 480))
        }
        XCTAssertEqual(history.endFrame, 240_000)
        XCTAssertEqual(history.dropouts, 0)
    }

    func testDeviceRestartFollowsTheMachineClock() {
        let history = AudioHistory(sampleRate: 1000, seconds: 10)
        append(history, Array(repeating: 1, count: 100), time: 20, sampleTime: 50_000)
        append(history, Array(repeating: 1, count: 100), time: 21, sampleTime: 0)
        XCTAssertEqual(history.endFrame, 1100)
        XCTAssertEqual(history.frame(at: 21), 1000)
        XCTAssertEqual(history.dropouts, 0)
    }

    func testAnotherDevicesSampleClockIsNotMistakenForAHole() {
        let history = AudioHistory(sampleRate: 1000, seconds: 10)
        append(history, Array(repeating: 1, count: 100), time: 20, sampleTime: 0)
        history.deviceChanged()
        append(history, Array(repeating: 1, count: 100), time: 20.3, sampleTime: 3000)   // by chance just ahead
        XCTAssertEqual(history.endFrame, 400)
        XCTAssertEqual(history.dropouts, 0)
    }

    func testOverlappingDevicesHandOverWithoutLosingOrRepeatingAFrame() {
        let history = AudioHistory(sampleRate: 1000, seconds: 10)
        let sound = (0..<400).map { Float($0 + 1) }                  // frame n happens at 5 s + n ms
        for start in stride(from: 0, to: 200, by: 50) {
            append(history, Array(sound[start..<start + 50]), time: 5 + Double(start) / 1000, sampleTime: Double(start))
        }
        history.deviceChanged()
        for start in stride(from: 120, to: 400, by: 40) {            // the new device was already running since 120 ms
            append(history, Array(sound[start..<start + 40]), time: 5 + Double(start) / 1000 + 0.0002, sampleTime: Double(start) - 77)
        }
        XCTAssertEqual(contents(history, 0..<1000), sound)
        XCTAssertEqual(history.dropouts, 0)
    }

    func testAppThatStopsItsAudioLeavesSilenceBehind() {
        let history = AudioHistory(sampleRate: 1000, seconds: 10)
        history.fillStall(now: 99)                                   // nothing recorded yet
        XCTAssertEqual(history.endFrame, 0)
        append(history, Array(repeating: 1, count: 100), time: 10, sampleTime: 0)
        history.fillStall(now: 10.2)                                 // merely a late block
        XCTAssertEqual(history.endFrame, 100)
        for step in 1...20 { history.fillStall(now: 10 + Double(step) * 0.1) }
        XCTAssertEqual(Double(history.endFrame), 1900, accuracy: 160)
        append(history, Array(repeating: 2, count: 100), time: 13, sampleTime: 7)
        XCTAssertEqual(history.frame(at: 13), 3000)
        XCTAssertEqual(contents(history, 2999..<3001), [0, 2])
    }

    func testTimeAndFramesConvertBothWays() {
        let history = AudioHistory(sampleRate: 44_100, seconds: 10)
        XCTAssertNil(history.frame(at: 1))
        for i in 0..<200 { append(history, Array(repeating: 0, count: 441), time: 1000 + Double(i) * 0.01, sampleTime: Double(i * 441)) }
        XCTAssertEqual(history.frame(at: 1001), 44_100)
        XCTAssertEqual(history.time(ofFrame: 44_100)!, 1001, accuracy: 1e-6)
        XCTAssertEqual(history.frame(at: 999.5), -22_050)            // before recording began
    }
}
