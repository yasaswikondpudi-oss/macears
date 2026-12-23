import XCTest
@testable import RecorderCore

final class FileTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = temporaryFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func write(_ values: [Float], format: SampleFormat, sampleRate: Double = 44_100) throws -> WavFile {
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let writer = try WavWriter(url: url, sampleRate: sampleRate, format: format)
        for start in stride(from: 0, to: values.count, by: 7) {
            let part = Array(values[start..<min(start + 7, values.count)])
            try writer.append(left: part, right: part.map { -$0 }, count: part.count)
        }
        try writer.close()
        return try WavFile(url)
    }

    func test24BitSurvivesUnchanged() throws {
        var dice = Dice(3)
        let steps = [0, 1, -1, 8_388_607, -8_388_607] + (0..<5000).map { _ in Int.random(in: -8_388_607...8_388_607, using: &dice) }
        let file = try write(steps.map { Float($0) / 8_388_608 }, format: .int24, sampleRate: 96_000)
        XCTAssertEqual(file.rawLeft, steps)
        XCTAssertEqual([file.formatTag, file.channels, file.sampleRate, file.bits], [1, 2, 96_000, 24])
        XCTAssertEqual(file.right, file.left.map { -$0 })
    }

    func testOtherFormats() throws {
        let short = try write([0, 0.5, -1], format: .int16)
        XCTAssertEqual(short.rawLeft, [0, 16_384, -32_768])
        XCTAssertEqual(short.bits, 16)
        let float = try write([0, 1.75, -0.123, 1e-9], format: .float32)
        XCTAssertEqual(float.left.map(Float.init), [0, 1.75, -0.123, 1e-9], "nothing is clipped or rounded")
        XCTAssertEqual(float.formatTag, 3)
    }

    func testTooLoudIsClippedInsteadOfWrappingAround() throws {
        XCTAssertEqual(try write([1.5, -1.5, 1], format: .int24).rawLeft, [8_388_607, -8_388_608, 8_388_607])
        XCTAssertEqual(try write([1.5, -1.5, 1], format: .int16).rawLeft, [32_767, -32_768, 32_767])
    }

    func testAnythingBelowAbsoluteSilenceIsWrittenAsZero() throws {
        let quiet = SilenceLevel.absolute.amplitude
        XCTAssertEqual(try write([quiet, -quiet, quiet * 0.9], format: .int24).rawLeft, [0, 0, 0])
        XCTAssertEqual(try write([quiet * 1.01], format: .int24).rawLeft, [1])
    }

    func testEmptyFileIsValid() throws {
        XCTAssertEqual(try write([], format: .int24).left.count, 0)
    }

    // MARK: Names

    private func date(_ hour: Int, _ minute: Int, _ second: Int, _ millisecond: Int, zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: hour, minute: minute, second: second))!
            .addingTimeInterval(Double(millisecond) / 1000)
    }

    func testNameIsHourMinuteSecondMillisecond() {
        let zone = TimeZone(identifier: "Asia/Kolkata")!
        XCTAssertEqual(FileNaming.timeStamp(date(14, 32, 7, 482, zone: zone), timeZone: zone), "14-32-07-482")
        XCTAssertEqual(FileNaming.timeStamp(date(0, 0, 0, 0, zone: zone), timeZone: zone), "00-00-00-000")
        for millisecond in 0..<1000 {
            XCTAssertTrue(FileNaming.timeStamp(date(9, 5, 3, millisecond, zone: zone), timeZone: zone)
                .hasSuffix(String(1000 + millisecond).dropFirst()), "\(millisecond)")
        }
    }

    func testOwnTextGoesInFront() {
        let zone = TimeZone(identifier: "UTC")!, when = date(14, 32, 7, 482, zone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(FileNaming.automaticName(prefix: "", date: when, timeZone: zone), "14-32-07-482")
        XCTAssertEqual(FileNaming.automaticName(prefix: "  Dark Pads ", date: when, timeZone: zone), "Dark Pads 14-32-07-482")
        XCTAssertEqual(FileNaming.automaticName(prefix: " . ", date: when, timeZone: zone), "14-32-07-482")
    }

    func testAnyTypedNameBecomesAUsableFileName() throws {
        XCTAssertEqual(FileNaming.cleaned("Kick 808 (hard) – ñ 🥁"), "Kick 808 (hard) – ñ 🥁")
        XCTAssertEqual(FileNaming.cleaned("a/b:c\\d"), "a-b-c-d")
        XCTAssertEqual(FileNaming.cleaned("..hidden"), "hidden")
        XCTAssertEqual(FileNaming.cleaned("two\nlines\t"), "twolines")
        XCTAssertEqual(FileNaming.cleaned("   "), "")
        XCTAssertEqual(FileNaming.cleaned(".."), "")
        let long = FileNaming.cleaned(String(repeating: "🥁", count: 300))
        try Data().write(to: folder.appendingPathComponent(long + " 12.wav"))
    }

    func testTakenNamesGetANumber() throws {
        XCTAssertEqual(FileNaming.availableURL(in: folder, name: "Kick").lastPathComponent, "Kick.wav")
        try Data().write(to: folder.appendingPathComponent("Kick.wav"))
        XCTAssertEqual(FileNaming.availableURL(in: folder, name: "Kick").lastPathComponent, "Kick 2.wav")
        try Data().write(to: folder.appendingPathComponent("Kick 2.wav"))
        XCTAssertEqual(FileNaming.availableURL(in: folder, name: "Kick").lastPathComponent, "Kick 3.wav")
    }

    // MARK: MIDI

    func testFindsPressedKeysAmongOtherMessages() {
        let words: [UInt32] = [
            0x2090_3C64,                            // note 60 pressed, velocity 100
            0x2090_3C00,                            // the same key released, sent as velocity 0
            0x2080_3C40,                            // and as a real note off
            0x10F8_0000,                            // clock
            0x3016_2090, 0x3C64_0000,               // system exclusive whose data looks like a note
            0x25_9F_24_01,                          // note 36, softest, last channel of another group
            0x20B0_4064,                            // sustain pedal
        ]
        let keys = MidiMessages.pressedKeys(in: words)
        XCTAssertEqual(keys.map(\.note), [60, 36])
        XCTAssertEqual(keys.map(\.velocity), [100, 1])
    }

    func testNoteNamesMatchTheProgram() {
        XCTAssertEqual(MidiMessages.noteName(60, octaveOfMiddleC: 5), "C5")      // FL Studio
        XCTAssertEqual(MidiMessages.noteName(60), "C4")
        XCTAssertEqual(MidiMessages.noteName(61), "C#4")
        XCTAssertEqual(MidiMessages.noteName(0), "C-1")
        XCTAssertEqual(MidiMessages.noteName(127), "G9")
    }
}
