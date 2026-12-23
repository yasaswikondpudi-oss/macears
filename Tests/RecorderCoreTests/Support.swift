import Foundation
@testable import RecorderCore

/// The same "random" numbers on every run, so a failure can be reproduced.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// Reads back what `WavWriter` wrote, without sharing any code with it.
struct WavFile {
    var formatTag = 0, channels = 0, sampleRate = 0, bits = 0
    var left: [Double] = []
    var right: [Double] = []
    /// The exact stored numbers, before scaling.
    var rawLeft: [Int] = []

    init(_ url: URL) throws {
        let bytes = [UInt8](try Data(contentsOf: url))
        func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        func text(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
        struct Broken: Error { var why: String }
        guard text(0) == "RIFF", text(8) == "WAVE" else { throw Broken(why: "not a WAV file") }
        guard number(4, 4) == bytes.count - 8 else { throw Broken(why: "RIFF size \(number(4, 4)), file \(bytes.count)") }
        var at = 12
        while at + 8 <= bytes.count {
            let size = number(at + 4, 4), body = at + 8
            switch text(at) {
            case "fmt ":
                formatTag = number(body, 2); channels = number(body + 2, 2)
                sampleRate = number(body + 4, 4); bits = number(body + 14, 2)
                guard number(body + 12, 2) == channels * bits / 8,
                      number(body + 8, 4) == sampleRate * channels * bits / 8 else { throw Broken(why: "fmt") }
            case "data":
                guard body + size == bytes.count else { throw Broken(why: "data size") }
                let width = bits / 8
                for frame in 0..<(size / (width * channels)) {
                    for channel in 0..<channels {
                        let raw = number(body + (frame * channels + channel) * width, width)
                        let value: Double
                        if formatTag == 3 {
                            value = Double(Float(bitPattern: UInt32(raw)))
                        } else {
                            let signed = raw >= 1 << (bits - 1) ? raw - 1 << bits : raw
                            value = Double(signed) / Double(1 << (bits - 1))
                            if channel == 0 { rawLeft.append(signed) }
                        }
                        if channel == 0 { left.append(value) } else { right.append(value) }
                    }
                }
            default: break
            }
            at = body + size + size % 2
        }
    }
}

func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macears-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Plays the part of FL Studio: a stretch of sound, exact zeros where nothing plays.
struct Signal {
    let sampleRate: Double
    var samples: [Float]

    init(sampleRate: Double = 48_000, seconds: Double) {
        self.sampleRate = sampleRate
        samples = Array(repeating: 0, count: Int(seconds * sampleRate))
    }

    /// A burst that starts at full level on the exact frame and decays to nothing.
    mutating func hit(at time: Double, length: Double, level: Float = 0.5, frequency: Double = 220) {
        let start = Int((time * sampleRate).rounded()), count = Int(length * sampleRate)
        for i in 0..<count where start + i < samples.count {
            let fade = Float(1 - Double(i) / Double(count))
            samples[start + i] += level * fade * Float(cos(2 * .pi * frequency * Double(i) / sampleRate))
        }
    }

    mutating func constant(from: Double, to: Double, level: Float) {
        for i in Int(from * sampleRate)..<min(samples.count, Int(to * sampleRate)) { samples[i] += i % 2 == 0 ? level : -level }
    }
}
