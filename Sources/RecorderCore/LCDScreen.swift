import Foundation

/// A one-bit picture, like the display of a hardware sampler.
public struct LCDBitmap: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Row by row, 1 where the pixel is dark.
    public private(set) var cells: [UInt8]

    public init(width: Int, height: Int) {
        self.width = max(0, width)
        self.height = max(0, height)
        cells = Array(repeating: 0, count: self.width * self.height)
    }

    public subscript(x: Int, y: Int) -> Bool {
        get { contains(x, y) && cells[y * width + x] != 0 }
        set { if contains(x, y) { cells[y * width + x] = newValue ? 1 : 0 } }
    }

    private func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < width && y >= 0 && y < height }

    mutating func fill(x: Range<Int>, y: Range<Int>) {
        for row in y.clamped(to: 0..<height) { for column in x.clamped(to: 0..<width) { cells[row * width + column] = 1 } }
    }

    mutating func invert(x: Range<Int>, y: Range<Int>) {
        for row in y.clamped(to: 0..<height) { for column in x.clamped(to: 0..<width) { cells[row * width + column] ^= 1 } }
    }

    // MARK: Text, five by seven pixels a letter

    static let textHeight = 7
    private static let advance = 6

    static func width(of text: String) -> Int { max(0, text.count * advance - 1) }

    mutating func write(_ text: String, x: Int, y: Int) {
        for (position, character) in text.uppercased().enumerated() {
            guard let glyph = Self.glyphs[character] else { continue }
            for column in 0..<5 {
                for row in 0..<7 where glyph[column] >> UInt8(row) & 1 == 1 {
                    self[x + position * Self.advance + column, y + row] = true
                }
            }
        }
    }

    /// Five columns each, the lowest bit on top.
    private static let glyphs: [Character: [UInt8]] = [
        "A": [0x7E, 0x11, 0x11, 0x11, 0x7E], "B": [0x7F, 0x49, 0x49, 0x49, 0x36], "C": [0x3E, 0x41, 0x41, 0x41, 0x22],
        "D": [0x7F, 0x41, 0x41, 0x22, 0x1C], "E": [0x7F, 0x49, 0x49, 0x49, 0x41], "F": [0x7F, 0x09, 0x09, 0x09, 0x01],
        "G": [0x3E, 0x41, 0x49, 0x49, 0x7A], "H": [0x7F, 0x08, 0x08, 0x08, 0x7F], "I": [0x00, 0x41, 0x7F, 0x41, 0x00],
        "J": [0x20, 0x40, 0x41, 0x3F, 0x01], "K": [0x7F, 0x08, 0x14, 0x22, 0x41], "L": [0x7F, 0x40, 0x40, 0x40, 0x40],
        "M": [0x7F, 0x02, 0x0C, 0x02, 0x7F], "N": [0x7F, 0x04, 0x08, 0x10, 0x7F], "O": [0x3E, 0x41, 0x41, 0x41, 0x3E],
        "P": [0x7F, 0x09, 0x09, 0x09, 0x06], "Q": [0x3E, 0x41, 0x51, 0x21, 0x5E], "R": [0x7F, 0x09, 0x19, 0x29, 0x46],
        "S": [0x46, 0x49, 0x49, 0x49, 0x31], "T": [0x01, 0x01, 0x7F, 0x01, 0x01], "U": [0x3F, 0x40, 0x40, 0x40, 0x3F],
        "V": [0x1F, 0x20, 0x40, 0x20, 0x1F], "W": [0x3F, 0x40, 0x38, 0x40, 0x3F], "X": [0x63, 0x14, 0x08, 0x14, 0x63],
        "Y": [0x07, 0x08, 0x70, 0x08, 0x07], "Z": [0x61, 0x51, 0x49, 0x45, 0x43],
        "0": [0x3E, 0x51, 0x49, 0x45, 0x3E], "1": [0x00, 0x42, 0x7F, 0x40, 0x00], "2": [0x42, 0x61, 0x51, 0x49, 0x46],
        "3": [0x21, 0x41, 0x45, 0x4B, 0x31], "4": [0x18, 0x14, 0x12, 0x7F, 0x10], "5": [0x27, 0x45, 0x45, 0x45, 0x39],
        "6": [0x3C, 0x4A, 0x49, 0x49, 0x30], "7": [0x01, 0x71, 0x09, 0x05, 0x03], "8": [0x36, 0x49, 0x49, 0x49, 0x36],
        "9": [0x06, 0x49, 0x49, 0x29, 0x1E],
        "-": [0x08, 0x08, 0x08, 0x08, 0x08], ".": [0x00, 0x60, 0x60, 0x00, 0x00], "#": [0x14, 0x7F, 0x14, 0x7F, 0x14],
    ]
}

/// The colours of a liquid crystal display, as 0xRRGGBB.
public struct LCDColors: Equatable, Sendable {
    /// A dark pixel, a clear one, and the hairline gaps around them.
    public var ink, clear, gap: UInt32

    public init(ink: UInt32, clear: UInt32, gap: UInt32) {
        self.ink = ink
        self.clear = clear
        self.gap = gap
    }
}

extension LCDBitmap {
    /// Enlarges every pixel to `scale` by `scale`, one of which is the gap to
    /// the next. The bytes of each element are red, green, blue and an unused one.
    public func enlarged(by scale: Int, colors: LCDColors) -> [UInt32] {
        func bytes(_ color: UInt32) -> UInt32 { (color << 8 | 0xFF).bigEndian }
        let shades = [bytes(colors.clear), bytes(colors.ink)], gap = bytes(colors.gap)
        var result: [UInt32] = []
        result.reserveCapacity(width * scale * height * scale)
        var line = Array(repeating: gap, count: width * scale)
        let gapLine = line
        for y in 0..<height {
            for x in 0..<width {
                let shade = shades[Int(cells[y * width + x])]
                for i in 0..<(scale - 1) { line[x * scale + i] = shade }
            }
            for _ in 0..<(scale - 1) { result.append(contentsOf: line) }
            result.append(contentsOf: gapLine)
        }
        return result
    }
}

/// Lays out the recorder's display: a line of text, and the last seconds of
/// sound below it, moving left. Whatever ends up in a file is shown inverted:
/// lead-in, sound and closing silence.
public enum LCDScreen {
    public struct Contents: Equatable, Sendable {
        public var message: String
        public var reading: String
        public var scope: ScopeStrip
        /// How much of the closing silence has passed, 0…1.
        public var silence: Double

        public init(message: String, reading: String = "", scope: ScopeStrip = ScopeStrip(), silence: Double = 0) {
            self.message = message
            self.reading = reading
            self.scope = scope
            self.silence = silence
        }
    }

    public static func draw(_ contents: Contents, width: Int, height: Int) -> LCDBitmap {
        var screen = LCDBitmap(width: width, height: height)
        let margin = 5
        screen.write(contents.message, x: margin, y: margin)
        screen.write(contents.reading, x: width - margin - LCDBitmap.width(of: contents.reading), y: margin)
        let scopeTop = margin + LCDBitmap.textHeight + 4
        if height > scopeTop + 16 {
            drawScope(contents.scope, on: &screen, rows: scopeTop..<height, silence: contents.silence)
        }
        return screen
    }

    private static func drawScope(_ scope: ScopeStrip, on screen: inout LCDBitmap, rows: Range<Int>, silence: Double) {
        guard screen.width > 0 else { return }
        let columns = screen.width
        let perColumn = Double(max(1, scope.peaks.count)) * scope.secondsPerPeak / Double(columns)
        // Columns are tied to the timeline, so the picture moves in whole pixels and never shimmers.
        let first = Int((scope.end / perColumn).rounded(.down)) - columns + 1
        func column(_ seconds: Double) -> Int { Int((seconds / perColumn).rounded(.down)) - first }

        let markerRows = 4, barRows = 6
        let block = (rows.lowerBound + markerRows)..<(rows.upperBound - barRows)
        let wave = (block.lowerBound + 1)..<(block.upperBound - 1)
        let middle = (wave.lowerBound + wave.upperBound) / 2
        let reach = Double(wave.count / 2)
        for x in 0..<columns {
            let from = Double(first + x) * perColumn
            let peakStart = Double(scope.peaks.count) - (scope.end - from) / scope.secondsPerPeak
            let low = max(0, Int(peakStart.rounded(.down)))
            let high = min(scope.peaks.count, Int((peakStart + perColumn / scope.secondsPerPeak).rounded(.up)))
            let level = low < high ? scope.peaks[low..<high].max() ?? 0 : 0
            // The square root keeps quiet tails visible. Silence is a thin line.
            let height = Int((min(1, Double(level)).squareRoot() * reach).rounded())
            screen.fill(x: x..<(x + 1), y: (middle - height)..<(middle + height + 1))
        }

        // A small arrow where a key was pressed.
        for key in scope.keys {
            let x = column(key)
            for row in 0..<3 { screen.fill(x: (x - 2 + row)..<(x + 3 - row), y: (rows.lowerBound + row)..<(rows.lowerBound + row + 1)) }
        }

        for region in scope.regions {
            let from = column(region.fileStart)
            let to = max(from + 1, region.fileEnd.map(column) ?? columns)
            // A dotted line where the sound begins.
            let sound = column(region.soundStart)
            if sound > from { for y in stride(from: wave.lowerBound, to: wave.upperBound, by: 2) { screen[sound, y] = true } }
            screen.invert(x: from..<to, y: block)
        }

        // The closing silence fills this bar. When it is full, the sample is saved.
        if silence > 0 {
            screen.fill(x: 0..<Int((min(1, silence) * Double(columns)).rounded()), y: (rows.upperBound - 4)..<(rows.upperBound - 1))
        }
    }
}
