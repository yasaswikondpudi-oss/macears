import Foundation

/// Noise made of exact 24-bit numbers, so a recording of it can be checked bit
/// by bit. `scripts/check_samples.py` makes the same numbers again on its own.
public enum TestSound {
    public static func noise(seed: UInt32, count: Int) -> [Int32] {
        var x = seed &* 2_654_435_761 | 1
        return (0..<count).map { _ in
            x = x &* 1_664_525 &+ 1_013_904_223
            return Int32(bitPattern: x) >> 9        // half of full scale
        }
    }

    /// Noise that starts at once and fades out evenly, like a plucked string.
    public static func pluck(seed: UInt32, count: Int) -> [Int32] {
        noise(seed: seed, count: count).enumerated().map { i, value in
            let gain = Int64(65_536 * (count - i) / count)
            return Int32((Int64(value) * gain) >> 16)
        }
    }

    public static func float(_ value: Int32) -> Float { Float(value) / 8_388_608 }
}
