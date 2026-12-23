// Measures how macOS taps behave, on GitHub's Macs. Not part of the app.
//
//   TapProbe measure <TestDAW>        prints one line per measurement
//   TapProbe windows <bundle id>      prints the numbers of an app's windows, for screenshots
//   TapProbe quit <bundle id>         asks an app to quit and waits until it has
import AppKit
import CaptureFIFO
import CoreAudio
import MacAudio
import TestSound

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments

func say(_ name: String, _ text: String) { print("PROBE \(name.padding(toLength: 34, withPad: " ", startingAt: 0)) \(text)") }

/// A test sound source in a process of its own.
final class Source {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private var unread = Data()

    init(_ path: String) throws {
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--remote", ""]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
    }

    @discardableResult
    func ask(_ command: String) -> String {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
        while true {
            if let end = unread.firstIndex(of: 10) {
                defer { unread = Data(unread[(end + 1)...]) }
                return String(decoding: unread[..<end], as: UTF8.self)
            }
            let more = output.fileHandleForReading.availableData
            if more.isEmpty { return "(the source crashed)" }
            unread.append(more)
        }
    }

    func quit() {
        input.fileHandleForWriting.write(Data("quit\n".utf8))
        process.waitUntilExit()
    }

    var audio: [AudioObject] { AudioObject.processes.filter { $0.pid == process.processIdentifier } }
}

struct Recording {
    var left: [Float] = [], right: [Float] = []
    /// When each callback's first frame happened, by the machine's clock, and how many frames came before it.
    var blocks: [(time: Double, frame: Int)] = []
    var jumps = 0
    var rate = 0.0

    func time(of frame: Int) -> Double {
        guard let block = blocks.last(where: { $0.frame <= frame }) else { return 0 }
        return block.time + Double(frame - block.frame) / rate
    }
}

/// Collects what arrives for a while.
func record(_ feed: CaptureFeed, _ seconds: Double, during action: () -> Void = {}) -> Recording {
    var recording = Recording()
    recording.rate = feed.sampleRate
    var expected: Double?
    var left = [Float](repeating: 0, count: 65_536), right = left
    let end = HostClock.now + seconds
    var isActionDone = false
    while HostClock.now < end {
        var block = capture_block()
        while capture_fifo_peek(feed.fifo, &block) {
            capture_fifo_read(feed.fifo, &left, &right)
            recording.blocks.append((HostClock.seconds(block.hostTime), recording.left.count))
            recording.left += left.prefix(Int(block.frames))
            recording.right += right.prefix(Int(block.frames))
            if let expected, abs(block.sampleTime - expected) > 0.5 { recording.jumps += 1 }
            expected = block.sampleTime + Double(block.frames)
        }
        if !isActionDone { action(); isActionDone = true }
        usleep(3000)
    }
    return recording
}

func reference(rate: Double) -> (left: [Float], right: [Float]) {
    let quarter = Int(rate / 4)
    return (TestSound.noise(seed: 1, count: quarter).map(TestSound.float), TestSound.noise(seed: 2, count: quarter).map(TestSound.float))
}

/// Compares every burst of noise in a recording with the original.
func compare(_ recording: Recording, rate: Double) -> String {
    let original = reference(rate: rate)
    guard var at = recording.left.firstIndex(where: { abs($0) > 1e-5 }) else { return "SILENCE, \(recording.blocks.count) callbacks" }
    // Recording may have begun in the middle of a burst. The next one starts after a pause.
    if at < Int(rate / 8) {
        var quiet = 0
        while at < recording.left.count, quiet < Int(rate / 8) { quiet = abs(recording.left[at]) > 1e-5 ? 0 : quiet + 1; at += 1 }
        guard let next = recording.left[at...].firstIndex(where: { abs($0) > 1e-5 }) else { return "no whole burst" }
        at = next
    }
    let count = min(original.left.count, recording.left.count - at)
    var product = 0.0, energy = 0.0, power = 0.0, worst: Float = 0, sides: Float = 0
    for i in 0..<count {
        let heard = recording.left[at + i], played = original.left[i]
        product += Double(heard * played)
        energy += Double(played * played)
        power += Double(heard * heard)
        worst = max(worst, abs(heard - played))
        sides = max(sides, abs(recording.right[at + i] - original.right[i]))
    }
    let gain = product / energy, likeness = product / (energy * power).squareRoot()
    let exact = worst == 0 && sides == 0 ? "EXACT" : String(format: "worst error %.6f left, %.6f right", worst, sides)
    return String(format: "gain %.4f (%+.2f dB), likeness %.5f, %@, %d of %d frames", gain, 20 * log10(max(gain, 1e-9)), likeness, exact,
                  count, original.left.count)
}

func onset(_ recording: Recording) -> Double? { recording.left.firstIndex { abs($0) > 1e-5 }.map(recording.time) }

func device(_ uid: String) -> AudioObject { AudioObject.devices.first { $0.deviceUID == uid }! }

func setVolume(_ volume: Float, of device: AudioObject) -> OSStatus {
    var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioObjectPropertyScopeOutput, mElement: 0)
    var volume = volume
    return AudioObjectSetPropertyData(device.id, &address, 0, nil, 4, &volume)
}

func measure(_ path: String) throws {
    let small = "BlackHole2ch_UID", big = "BlackHole16ch_UID"
    for device in AudioObject.devices {
        say("device", "\(device.name) '\(device.deviceUID ?? "")' \(device.outputStreams) \(device.sampleRate ?? 0) Hz\(device == .defaultOutput ? ", default" : "")")
    }

    // MARK: Level, sample rate and exactness, for every kind of tap and device
    let source = try Source(path)
    let cases: [(uid: String, rate: Double, channel: Int)] = [
        (small, 48_000, 0), (small, 44_100, 0), (big, 44_100, 0), (big, 44_100, 2), (big, 96_000, 6),
    ]
    for (uid, rate, channel) in cases {
        source.ask("open \(uid) \(Int(rate)) \(channel)")
        let route = OutputRoute.inUse(by: source.audio)
        let name = "\(uid == small ? "2ch" : "16ch") \(Int(rate)) out \(channel + 1)"
        if route?.uid != uid { say(name, "WRONG ROUTE \(String(describing: route))") }
        guard let route else { continue }
        for method in [TapSession.Method.mixdown, .streams] {
            for drift in [true, false] {
                let label = "\(name) \(method)\(drift ? "" : " nodrift")"
                do {
                    let began = HostClock.now
                    let session = try TapSession(processes: source.audio, route: route, method: method, isMuted: false, correctsDrift: drift)
                    let opened = HostClock.now - began
                    let idle = record(session.feed, 0.4)
                    let started = Double(source.ask("noise")) ?? 0
                    let recording = record(session.feed, 0.8)
                    source.ask("quiet")
                    let format = session.tapFormat
                    let delay = onset(recording).map { ($0 - started) * 1000 } ?? .nan
                    say(label, compare(recording, rate: session.feed.sampleRate)
                        + String(format: "; tap %.0f Hz %d ch, device %.0f Hz; opened in %.0f ms; idle: %d callbacks of %d frames, peak %g; clock %+.2f ms, %d jumps",
                                 format?.mSampleRate ?? 0, format?.mChannelsPerFrame ?? 0, session.feed.sampleRate, opened * 1000,
                                 idle.blocks.count, idle.blocks.count > 1 ? idle.blocks[1].frame - idle.blocks[0].frame : 0,
                                 idle.left.map(abs).max() ?? 0, delay, recording.jumps))
                    session.close()
                } catch {
                    say(label, "FAILED \(error.localizedDescription) \(error)")
                }
            }
        }
    }

    // MARK: An app that stops its audio device, and starts it together with a sound
    source.ask("open \(small) 48000 0")
    var route = OutputRoute.inUse(by: source.audio)!
    for method in [TapSession.Method.mixdown, .streams] {
        let session = try TapSession(processes: source.audio, route: route, method: method, isMuted: false)
        _ = record(session.feed, 0.2)
        source.ask("halt")
        let halted = record(session.feed, 1)
        say("app stops its device, \(method)", "\(halted.blocks.count) callbacks in 1 s, running \(source.audio.contains(where: \.isRunningOutput)), devices \(source.audio.flatMap(\.outputDevices).count)")
        var started = 0.0
        let recording = record(session.feed, 1) {
            source.ask("go")
            started = Double(source.ask("noise")) ?? 0
        }
        source.ask("quiet")
        let early = onset(recording).map { String(format: "sound arrives %+.2f ms after it was played", ($0 - started) * 1000) } ?? "NOTHING ARRIVES"
        say("app starts its device, \(method)", early + ", " + compare(recording, rate: 48_000) + ", \(recording.jumps) jumps")
        session.close()
    }

    // MARK: Muting
    for method in [TapSession.Method.mixdown, .streams] {
        source.ask("noise")
        let session = try TapSession(processes: source.audio, route: route, method: method, isMuted: false)
        _ = record(session.feed, 0.3)
        source.ask("heard")
        _ = record(session.feed, 0.6)
        let loud = source.ask("heard")
        let toggling = record(session.feed, 0.6) { try? session.update(processes: source.audio, isMuted: true) }
        source.ask("heard")
        let muted = record(session.feed, 0.8)
        let silent = source.ask("heard")
        try session.update(processes: source.audio, isMuted: false)
        _ = record(session.feed, 0.3)
        source.ask("heard")
        _ = record(session.feed, 0.6)
        let again = source.ask("heard")
        try session.update(processes: source.audio, isMuted: true)
        _ = record(session.feed, 0.3)
        session.close()
        usleep(200_000)
        source.ask("heard")
        usleep(600_000)
        say("mute, \(method)", "device hears \(loud), muted \(silent), unmuted \(again), after closing \(source.ask("heard")); while muted: \(compare(muted, rate: 48_000)); \(toggling.jumps) jumps when toggled")
        source.ask("quiet")
    }

    // MARK: Volume
    let volume = setVolume(0.25, of: device(small))
    var session = try TapSession(processes: source.audio, route: route, method: .mixdown, isMuted: false)
    source.ask("noise")
    source.ask("heard")
    let quieter = record(session.feed, 1)
    say("device volume at a quarter", "set: \(volume); device hears \(source.ask("heard")); tap: \(compare(quieter, rate: 48_000))")
    source.ask("quiet")
    session.close()
    _ = setVolume(1, of: device(small))

    // MARK: Following an app to another process
    let second = try Source(path)
    second.ask("open \(small) 48000 0")
    session = try TapSession(processes: source.audio, route: route, method: .mixdown, isMuted: false)
    try session.update(processes: second.audio, isMuted: false)
    second.ask("noise")
    say("tap moved to a new process", compare(record(session.feed, 0.8), rate: 48_000))
    second.quit()
    let gone = record(session.feed, 0.5)
    say("after that process quit", "\(gone.blocks.count) callbacks in 0.5 s")
    session.close()

    // MARK: Two connections at once, as when a stale one is replaced
    let one = try TapSession(processes: source.audio, route: route, method: .mixdown, isMuted: true)
    let two = try TapSession(processes: source.audio, route: route, method: .mixdown, isMuted: true)
    source.ask("noise")
    say("two taps at once", "first: \(compare(record(one.feed, 0.8), rate: 48_000)); second: \(compare(record(two.feed, 0.8), rate: 48_000))")
    source.ask("quiet")
    one.close()
    two.close()

    // MARK: A device with several output streams, like some interfaces
    var both = AudioObjectID(kAudioObjectUnknown)
    let composition: [String: Any] = [
        kAudioAggregateDeviceNameKey: "Both", kAudioAggregateDeviceUIDKey: "local.samplecatcher.both",
        kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: small], [kAudioSubDeviceUIDKey: big]],
    ]
    let made = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &both)
    defer { AudioHardwareDestroyAggregateDevice(both) }
    usleep(500_000)
    for channel in [0, 2, 4] {
        source.ask("open local.samplecatcher.both 48000 \(channel)")
        guard let inUse = OutputRoute.inUse(by: source.audio) else { say("two streams", "no route, made \(made)"); break }
        route = inUse
        for method in [TapSession.Method.mixdown, .streams] {
            do {
                let session = try TapSession(processes: source.audio, route: route, method: method, isMuted: false)
                source.ask("noise")
                say("two streams \(route.streams) out \(channel + 1), \(method)", compare(record(session.feed, 1), rate: session.feed.sampleRate) + ", \(session.feed.sampleRate) Hz")
                source.ask("quiet")
                session.close()
            } catch {
                say("two streams \(route.streams) out \(channel + 1), \(method)", "FAILED \(error)")
            }
        }
    }
    source.quit()
}

// MARK: - Helpers for the scripts

func apps(_ id: String) -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id) }

switch arguments.dropFirst().first {
case "measure":
    do { try measure(arguments[2]) } catch { say("STOPPED", "\(error)"); exit(1) }

case "windows":
    let pids = Set(apps(arguments[2]).map(\.processIdentifier))
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in windows where pids.contains(window[kCGWindowOwnerPID as String] as? pid_t ?? 0) {
        print(window[kCGWindowNumber as String] as? Int ?? 0)
    }

case "quit":
    let running = apps(arguments[2])
    running.forEach { $0.terminate() }
    for _ in 0..<100 where running.contains(where: { !$0.isTerminated }) { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    let survivors = running.filter { !$0.isTerminated }
    survivors.forEach { $0.forceTerminate() }
    print(running.isEmpty ? "was not running" : survivors.isEmpty ? "quit" : "HAD TO BE KILLED")
    exit(running.isEmpty || !survivors.isEmpty ? 1 : 0)

default:
    print("use measure, windows or quit")
    exit(1)
}
