import Foundation

public enum Decibels {
    public static func amplitude(_ dB: Double) -> Float { Float(pow(10, dB / 20)) }
    public static func of(_ amplitude: Float) -> Double {
        amplitude > 0 ? 20 * log10(Double(amplitude)) : -.infinity
    }
}

/// What makes the recorder start by itself.
public enum StartTrigger: String, CaseIterable, Codable, Sendable {
    /// The sound that follows a key on a MIDI keyboard. Everything else the app plays is ignored.
    case midiKey
    /// Any sound the app makes. For apps that aren't played from a keyboard.
    case anySound
}

/// How quiet is silent.
public enum SilenceLevel: String, CaseIterable, Codable, Sendable {
    case absolute, minus90, minus75, minus60, minus45

    /// Samples at or below this count as silence.
    public var amplitude: Float {
        switch self {
        // Half the smallest step of a 24-bit file: anything lower is written as exact zeros.
        case .absolute: return 0x1p-24
        case .minus90: return Decibels.amplitude(-90)
        case .minus75: return Decibels.amplitude(-75)
        case .minus60: return Decibels.amplitude(-60)
        case .minus45: return Decibels.amplitude(-45)
        }
    }
}

public enum SampleFormat: String, CaseIterable, Codable, Sendable {
    case int16, int24, float32

    public var bytesPerSample: Int {
        switch self {
        case .int16: return 2
        case .int24: return 3
        case .float32: return 4
        }
    }
}

public struct RecorderSettings: Equatable, Sendable {
    public var trigger: StartTrigger
    /// Seconds kept in front of the sound.
    public var leadIn: Double
    /// Seconds of uninterrupted silence that end a sample. They stay in the file.
    public var stopAfter: Double
    public var silence: SilenceLevel
    /// A sample that never goes quiet is saved and closed at this length, so a
    /// forgotten recorder can't fill the disk.
    public var maxLength: Double

    public init(trigger: StartTrigger = .midiKey, leadIn: Double = 0.5, stopAfter: Double = 0.5,
                silence: SilenceLevel = .absolute, maxLength: Double = 600) {
        self.trigger = trigger
        self.leadIn = leadIn
        self.stopAfter = stopAfter
        self.silence = silence
        self.maxLength = maxLength
    }

    /// Level at which something becomes audible. Anything under -80 dB can't be
    /// heard, so it never starts a sample, though it can still keep one going.
    var audible: Float { max(silence.amplitude, Decibels.amplitude(-80)) }

    /// Level that starts a sample. Sits above the silence level, so a tail
    /// hovering right at that level can't start another one.
    var starting: Float { max(silence.amplitude * 2, Decibels.amplitude(-80)) }
}
