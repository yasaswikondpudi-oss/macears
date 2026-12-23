import Foundation

public enum MidiMessages {
    /// Finds the pressed keys in a packet of MIDI 1.0 messages in Universal MIDI Packet form.
    public static func pressedKeys(in words: some Sequence<UInt32>) -> [(note: Int, velocity: Int)] {
        var pressed: [(note: Int, velocity: Int)] = []
        var toSkip = 0
        for word in words {
            if toSkip > 0 {
                toSkip -= 1
                continue
            }
            let type = word >> 28
            toSkip = wordCount(ofType: type) - 1
            // Note on. With zero velocity it means "released", as many keyboards send it.
            guard type == 0x2, (word >> 20) & 0xF == 0x9 else { continue }
            let velocity = Int(word & 0x7F)
            if velocity > 0 { pressed.append((Int((word >> 8) & 0x7F), velocity)) }
        }
        return pressed
    }

    private static func wordCount(ofType type: UInt32) -> Int {
        switch type {
        case 0x0, 0x1, 0x2, 0x6, 0x7: return 1
        case 0x3, 0x4, 0x8, 0x9, 0xA: return 2
        case 0xB, 0xC: return 3
        default: return 4
        }
    }

    /// The name of a note, like C5. Programs disagree on which octave the middle
    /// of the keyboard is in: FL Studio calls note 60 C5, most others C4.
    public static func noteName(_ note: Int, octaveOfMiddleC: Int = 4) -> String {
        let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        return names[note % 12] + String(note / 12 - 5 + octaveOfMiddleC)
    }
}
