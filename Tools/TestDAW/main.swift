// Stands in for FL Studio when the app is tested on GitHub's Macs. Not part of the app.
//
//   TestDAW --truth out.json    plays a tune on its own virtual MIDI keyboard and
//                               notes down what it did. More options: --device <UID>,
//                               --rate <Hz>, --channel <first output>, --wait <seconds>
//   TestDAW --remote            does what TapProbe tells it to
import AppKit
import CoreAudio
import CoreMIDI
import TestSound

func option(_ name: String) -> String? {
    let arguments = CommandLine.arguments
    guard let at = arguments.firstIndex(of: "--" + name) else { return nil }
    return at + 1 < arguments.count ? arguments[at + 1] : ""
}

// MARK: - Remote control

/// One command a line, one answer a line.
func runRemote() {
    setvbuf(stdout, nil, _IOLBF, 0)
    var player: Player?
    while let line = readLine() {
        let words = line.split(separator: " ").map(String.init)
        switch words.first {
        case "open":                                            // open <device> <rate> <first channel>
            player?.stop()
            guard let device = Device.withUID(words[1]) else { fail("no device \(words[1])") }
            Device.setRate(Double(words[2])!, of: device)
            // Half a second: a quarter of noise, a quarter of silence, over and over.
            let quarter = Int(Double(words[2])! / 4)
            let left = TestSound.noise(seed: 1, count: quarter), right = TestSound.noise(seed: 2, count: quarter)
            let sound = (0..<quarter).flatMap { [TestSound.float(left[$0]), TestSound.float(right[$0])] }
            player = Player(device: device, firstChannel: Int(words[3])!, stereo: sound + Array(repeating: 0, count: quarter * 2), repeats: true)
            player?.start()
            print("ok")
        case "noise": print(player!.play())
        case "quiet": player!.quiet(); print("ok")
        case "halt": player!.stop(); print("ok")
        case "go": player!.start(); print("ok")
        case "heard": print(player!.heard())
        default: exit(0)
        }
    }
}

// MARK: - A tune

struct Pluck: Codable { var at: Double; var length: Double; var seed: UInt32 }
struct Key: Codable { var at: Double; var note: Int }

struct Truth: Codable {
    var sampleRate: Double
    /// When the first frame was heard.
    var hostTime: Double
    var unixTime: Double
    var plucks: [Pluck]
    var keys: [Key]
    /// The loudest thing that reached the audio device, per hundredth of a second.
    var heard: [Float]
}

/// Every pluck follows its key by about 12 ms, a typical delay in a DAW.
let score: (plucks: [Pluck], keys: [Key], length: Double) = (
    plucks: [
        Pluck(at: 1.512, length: 0.8, seed: 11),
        Pluck(at: 4.015, length: 1.0, seed: 12),
        Pluck(at: 6.500, length: 0.4, seed: 13),                // no key: something else playing
        Pluck(at: 8.512, length: 1.2, seed: 14),
        Pluck(at: 9.012, length: 1.0, seed: 15),                // while the one before still rings
        Pluck(at: 13.012, length: 0.3, seed: 16),
    ],
    keys: [
        Key(at: 1.5, note: 60),
        Key(at: 4.0, note: 62), Key(at: 4.002, note: 65), Key(at: 4.005, note: 69),   // a chord
        Key(at: 8.5, note: 60), Key(at: 9.0, note: 67),
        Key(at: 11.8, note: 72),                                // makes no sound
        Key(at: 13.0, note: 74),
    ],
    length: 16
)

func rendered(_ plucks: [Pluck], length: Double, rate: Double) -> [Float] {
    var sound = [Int32](repeating: 0, count: Int(length * rate) * 2)
    for pluck in plucks {
        let start = Int((pluck.at * rate).rounded()), count = Int((pluck.length * rate).rounded())
        for side in 0..<2 {
            for (i, value) in TestSound.pluck(seed: pluck.seed + UInt32(side) * 1000, count: count).enumerated() {
                sound[(start + i) * 2 + side] += value
            }
        }
    }
    return sound.map(TestSound.float)
}

final class Keyboard {
    private var client = MIDIClientRef(), source = MIDIEndpointRef()

    init() {
        MIDIClientCreateWithBlock("Test DAW" as CFString, &client, nil)
        let status = MIDISourceCreateWithProtocol(client, "Test Keyboard" as CFString, ._1_0, &source)
        if status != noErr { fail("no virtual keyboard, error \(status)") }
    }

    func press(_ note: Int, at time: Double) {
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        var word = 0x2090_0000 | UInt32(note) << 8 | 100
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, Clock.ticks(time), 1, &word)
        MIDIReceivedEventList(source, &list)
    }
}

func playScore(truthPath: String) {
    let device = option("device").flatMap(Device.withUID) ?? Device.byDefault()
    if let rate = option("rate").flatMap(Double.init) { Device.setRate(rate, of: device) }
    let keyboard = Keyboard()
    let player = Player(device: device, firstChannel: option("channel").flatMap(Int.init) ?? 0,
                        stereo: rendered(score.plucks, length: score.length, rate: Device.rate(of: device)), repeats: false)
    player.start()
    Thread.sleep(forTimeInterval: option("wait").flatMap(Double.init) ?? 3)      // time for the recorder to find this app
    let start = player.play()
    let unixTime = Date().timeIntervalSince1970 + start - Clock.now
    for key in score.keys {
        Thread.sleep(forTimeInterval: max(0, start + key.at - Clock.now))
        keyboard.press(key.note, at: start + key.at)
    }
    Thread.sleep(forTimeInterval: max(0, start + score.length - Clock.now))
    let truth = Truth(sampleRate: player.rate, hostTime: start, unixTime: unixTime, plucks: score.plucks, keys: score.keys, heard: player.heardOverTime)
    try! JSONEncoder().encode(truth).write(to: URL(fileURLWithPath: truthPath))
    // Stays open: closing would end the recording for another reason than silence.
    Thread.sleep(forTimeInterval: 2)
    exit(0)
}

if option("remote") != nil {
    runRemote()
} else if let path = option("truth") {
    Thread.detachNewThread { playScore(truthPath: path) }
    MainActor.assumeIsolated {
        _ = NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.run()
    }
} else {
    fail("use --remote or --truth <file>")
}
