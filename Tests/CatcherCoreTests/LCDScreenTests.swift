import XCTest
@testable import CatcherCore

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
        let bottom = (0..<80).filter { screen[$0, 59] }          // clear of the wave: only inversion makes it dark
        // Ten pixels a second. The last one, 79, has just begun to fill, so 4 s is 60 before it.
        XCTAssertEqual(bottom, Array(19..<59))
        scope.regions[0].fileEnd = nil
        let recording = LCDScreen.draw(.init(message: "", scope: scope), width: 80, height: 60)
        XCTAssertEqual((0..<80).filter { recording[$0, 59] }, Array(19..<80))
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

    func testAnySizeAndAnyContents() {
        var scope = ScopeStrip()
        scope.peaks = [0.5, .infinity, 0]
        scope.end = 1e6
        scope.keys = [-5, 1e6, 1e9]
        scope.regions = [.init(fileStart: -3, soundStart: 0, fileEnd: 2e9), .init(fileStart: 2e6, soundStart: 3e6, fileEnd: nil)]
        for size in [(0, 0), (1, 1), (3, 40), (40, 28), (40, 29), (40, 30), (500, 200)] {
            _ = LCDScreen.draw(.init(message: "RECORDING", reading: "-12 DB", scope: scope, silence: 7), width: size.0, height: size.1)
        }
    }
}
