import XCTest
@testable import RecorderCore

final class LCDScreenTests: XCTestCase {
    private func rows(_ bitmap: LCDBitmap) -> [String] {
        (0..<bitmap.height).map { y in String((0..<bitmap.width).map { bitmap[$0, y] ? "#" : "." }) }
    }

    func testText() {
        var bitmap = LCDBitmap(width: 17, height: 7)
        bitmap.write("r5-", x: 0, y: 0)
        XCTAssertEqual(rows(bitmap), [
            "####..#####......",
            "#...#.#..........",
            "#...#.####.......",
            "####......#.#####",
            "#.#.......#......",
            "#..#..#...#......",
            "#...#..###.......",
        ])
        bitmap.write("ñ🥁 far outside", x: -3, y: 5)            // unknown or off the edge: no crash
    }

    func testCaughtPartIsInvertedAndSitsWhereItHappened() {
        var scope = ScopeStrip()
        scope.peaks = Array(repeating: 0, count: 800)           // eight seconds, from 2 s to 10 s
        scope.end = 10
        scope.regions = [.init(fileStart: 4, soundStart: 5, fileEnd: 8)]
        let screen = LCDScreen.draw(.init(message: "", scope: scope), width: 80, height: 60)
        let dark = (0..<80).filter { screen[$0, 20] }            // the block's first row: only inversion makes it dark
        // Ten pixels a second. The last one, 79, has just begun to fill, so 4 s is 60 before it.
        XCTAssertEqual(dark, Array(19..<59))
        scope.regions[0].fileEnd = nil
        let recording = LCDScreen.draw(.init(message: "", scope: scope), width: 80, height: 60)
        XCTAssertEqual((0..<80).filter { recording[$0, 20] }, Array(19..<80))
        let closing = LCDScreen.draw(.init(message: "", scope: scope, silence: 0.25), width: 80, height: 60)
        XCTAssertEqual((0..<80).filter { closing[$0, 57] }, Array(0..<20), "a quarter of the closing silence has passed")
    }

    func testLouderIsTaller() {
        func height(_ level: Float) -> Int {
            var scope = ScopeStrip()
            scope.peaks = Array(repeating: level, count: 800)
            scope.end = 8
            let screen = LCDScreen.draw(.init(message: "", scope: scope), width: 80, height: 60)
            return (0..<60).filter { screen[40, $0] }.count
        }
        XCTAssertEqual(height(0), 1, "silence is a thin line")
        XCTAssertLessThan(height(0.01), height(0.1))
        XCTAssertLessThan(height(0.1), height(1))
        XCTAssertEqual(height(1), height(4), "too loud stays on the display")
    }

    func testEnlarging() {
        var bitmap = LCDBitmap(width: 2, height: 1)
        bitmap[1, 0] = true
        let pixels = bitmap.enlarged(by: 3, colors: LCDColors(ink: 0x010203, clear: 0xA0B0C0, gap: 0x778899))
        let ink: [UInt8] = [1, 2, 3, 255], clear: [UInt8] = [0xA0, 0xB0, 0xC0, 255], gap: [UInt8] = [0x77, 0x88, 0x99, 255]
        let line = clear + clear + gap + ink + ink + gap
        XCTAssertEqual(pixels.withUnsafeBytes { Array($0) }, line + line + Array(repeating: gap, count: 6).flatMap { $0 })
    }

    func testAnySizeAndAnyContents() {
        var scope = ScopeStrip()
        scope.peaks = [0.5, .infinity, 0]
        scope.end = 1e6
        scope.keys = [-5, 1e6, 1e9]
        scope.regions = [.init(fileStart: -3, soundStart: 0, fileEnd: 2e9), .init(fileStart: 2e6, soundStart: 3e6, fileEnd: nil)]
        for size in [(0, 0), (1, 1), (3, 40), (40, 32), (40, 33), (40, 34), (500, 200)] {
            _ = LCDScreen.draw(.init(message: "RECORDING", reading: "-12 DB", scope: scope, silence: 7), width: size.0, height: size.1)
        }
    }
}
