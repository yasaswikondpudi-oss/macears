import Foundation

public struct KeyPress: Equatable, Sendable {
    public var frame: Int64
    public var note: Int
    public var velocity: Int

    public init(frame: Int64, note: Int, velocity: Int) {
        self.frame = frame
        self.note = note
        self.velocity = velocity
    }
}

/// One sample, as a stretch of the timeline.
public struct Take: Equatable, Sendable {
    public enum Ending: String, Equatable, Codable, Sendable {
        case silence, stoppedByHand, tooLong
    }

    /// First frame of the file: the chosen lead-in before `soundStart`.
    public var fileStart: Int64
    public var soundStart: Int64
    /// The last frame that wasn't silent.
    public var lastSound: Int64
    /// One past the last frame of the file.
    public var fileEnd: Int64
    public var keys: [KeyPress]
    /// Seconds from pressing the key to hearing it.
    public var keyToSound: Double?
    public var peak: Float
    public var ending: Ending
}

public enum TakeEvent: Equatable {
    case began(Take)
    /// This many silent frames come next in the file.
    case silence(Int64)
    /// These frames of the timeline come next in the file.
    case audio(Range<Int64>)
    case ended(Take)
    case keyWithoutSound(KeyPress)
}

/// Finds samples in the timeline: starts them when a sound begins, ends them
/// once it has been silent for long enough. The result depends only on the
/// sound and the keys, never on how the audio happened to be split into blocks.
public final class TakeDetector {
    public enum State: Equatable, Sendable {
        case listening
        /// A key was pressed and nothing has been heard yet.
        case waitingForSound
        case recording
        /// A take was cut off while still sounding. Waits for quiet, so the rest
        /// of that same sound doesn't become another sample.
        case untilQuiet
    }

    public var settings: RecorderSettings
    public private(set) var state: State = .listening
    /// The sample being recorded.
    public private(set) var take: Take?

    private let sampleRate: Double
    /// Everything before this frame has been dealt with.
    private var cursor: Int64 = 0
    private var keys: [KeyPress] = []
    private var stopRequested = false

    // While waiting for a sound.
    private var waitingFrom: Int64 = 0
    private var deadline: Int64 = 0
    private var waitingInDoubt = false

    /// First frame after the previous sample's sound. Nothing earlier may leak
    /// into the next sample's lead-in.
    private var previousSoundEnd: Int64 = 0
    /// While waiting for quiet: the last frame that wasn't.
    private var lastLoud: Int64 = 0

    /// How long to wait for a key's sound. Generous, for slow pads.
    static let patience = 10.0
    /// Fingers of one chord land within this many seconds of each other.
    static let chordSpread = 0.05

    public init(sampleRate: Double, settings: RecorderSettings) {
        self.sampleRate = sampleRate
        self.settings = settings
    }

    public func keyPressed(_ key: KeyPress) {
        let position = keys.lastIndex { $0.frame <= key.frame }.map { $0 + 1 } ?? 0
        keys.insert(key, at: position)
        if state == .waitingForSound {
            deadline = max(deadline, key.frame + frames(Self.patience))
            waitingInDoubt = false
        }
    }

    /// Ends the current sample right here, or stops waiting for one.
    public func stopNow() { stopRequested = true }

    /// Looks at everything that is new in `history` and reports, in order, what to do with it.
    public func process(_ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows {
        repeat {
            var more = true
            while more {
                switch state {
                case .listening: more = try listen(history, emit)
                case .waitingForSound: more = try waitForSound(history, emit)
                case .recording: more = try record(history, emit)
                case .untilQuiet: more = waitForQuiet(history)
                }
            }
        } while try applyStop(history, emit)
    }

    private func applyStop(_ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows -> Bool {
        guard stopRequested else { return false }
        stopRequested = false
        switch state {
        case .recording:
            guard let take else { return false }
            try finish(take, at: cursor, .stoppedByHand, emit)
            return true
        case .waitingForSound:
            keys.removeAll()
            state = .listening
            return false
        case .listening, .untilQuiet:
            return false
        }
    }

    // MARK: States. Each returns true if there may be more to do right away.

    private func listen(_ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows -> Bool {
        switch settings.trigger {
        case .anySound:
            guard let found = history.firstFrame(above: settings.starting, in: range(cursor, history.endFrame)) else {
                cursor = max(cursor, history.endFrame)
                keys.removeAll { $0.frame < cursor - frames(1) }
                return false
            }
            let earliest = max(previousSoundEnd, found - frames(0.25))
            try begin(at: history.startOfSound(at: found, above: settings.audible, notBefore: earliest, pause: frames(0.01)),
                      history, emit)
            return true

        case .midiKey:
            // The keyboard can be ahead of the audio. Its sound can't have arrived yet then.
            guard let key = keys.first, key.frame < history.endFrame else {
                cursor = max(cursor, history.endFrame)
                return false
            }
            waitingFrom = max(key.frame, previousSoundEnd)
            cursor = waitingFrom
            // Pressed just as the previous sample faded out: its sound may already be part of that one.
            waitingInDoubt = key.frame < previousSoundEnd
            deadline = key.frame + frames(waitingInDoubt ? 1.5 : Self.patience)
            state = .waitingForSound
            return true
        }
    }

    private func waitForSound(_ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows -> Bool {
        guard settings.trigger == .midiKey else {
            state = .listening
            return true
        }
        let end = min(history.endFrame, deadline)
        if let found = history.firstFrame(above: settings.starting, in: range(cursor, end)) {
            // Clocks can disagree by a hair, so the sound may seem to start just before its key.
            let pause = frames(0.01)
            let earliest = max(previousSoundEnd, waitingFrom - frames(0.1))
            var start = history.startOfSound(at: found, above: settings.audible, notBefore: earliest, pause: pause)
            // Something was playing all along: there is no beginning to find, so take the key itself.
            if start - earliest < pause { start = max(waitingFrom, earliest) }
            try begin(at: start, history, emit)
            return true
        }
        cursor = max(cursor, end)
        guard cursor >= deadline else { return false }
        while let key = keys.first, key.frame < cursor {
            keys.removeFirst()
            if keys.first.map({ $0.frame >= cursor }) ?? true, !waitingInDoubt { try emit(.keyWithoutSound(key)) }
        }
        state = .listening
        return true
    }

    private func begin(at start: Int64, _ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows {
        var pressed: [KeyPress] = []
        while let key = keys.first, key.frame <= start + frames(0.005) { pressed.append(keys.removeFirst()) }
        // Only the last chord made this sound. Earlier keys stayed silent.
        let spread = frames(Self.chordSpread)
        var chord = pressed.count
        while chord > 0, chord == pressed.count || pressed[chord].frame - pressed[chord - 1].frame <= spread { chord -= 1 }
        pressed.removeFirst(chord)
        if settings.trigger == .anySound, let last = pressed.last, start - last.frame > frames(0.5) { pressed = [] }

        let fileStart = start - frames(settings.leadIn)
        let new = Take(fileStart: fileStart, soundStart: start, lastSound: start, fileEnd: start, keys: pressed,
                       keyToSound: pressed.first.map { Double(max(0, start - $0.frame)) / sampleRate },
                       peak: 0, ending: .silence)
        take = new
        state = .recording
        cursor = start

        try emit(.began(new))
        let clean = min(max(previousSoundEnd, history.oldestFrame), start)
        if fileStart < clean { try emit(.silence(clean - fileStart)) }
        let recorded = range(max(fileStart, clean), start)
        if !recorded.isEmpty { try emit(.audio(recorded)) }
    }

    private func record(_ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows -> Bool {
        guard var take else {
            state = .listening
            return true
        }
        let quiet = max(1, frames(settings.stopAfter))
        let longest = max(cursor, take.fileStart + frames(settings.maxLength))
        let from = cursor
        let to = max(from, min(history.endFrame, longest))
        let silence = settings.silence.amplitude

        var lastSound = take.lastSound
        var peak = take.peak
        var isOver = false
        history.forEachStretch(in: from..<to) { first, left, right, count in
            guard !isOver else { return }
            for i in 0..<count {
                let level = max(abs(left[i]), abs(right[i]))
                guard level > silence else { continue }
                let frame = first + Int64(i)
                if frame - lastSound > quiet {
                    isOver = true
                    return
                }
                lastSound = frame
                if level > peak { peak = level }
            }
        }
        take.lastSound = lastSound
        take.peak = peak
        self.take = take

        let quietEnd = lastSound + 1 + quiet
        if isOver || to >= quietEnd {
            // Shortening the silence setting mid-sample can put the end behind what is already written.
            let end = max(from, quietEnd)
            try emitAudio(from..<end, history, emit)
            try finish(take, at: end, .silence, emit)
            return true
        }
        try emitAudio(from..<to, history, emit)
        cursor = to
        if to >= longest {
            try finish(take, at: to, .tooLong, emit)
            return true
        }
        return false
    }

    private func emitAudio(_ range: Range<Int64>, _ history: AudioHistory, _ emit: (TakeEvent) throws -> Void) rethrows {
        // Only after a stall longer than the whole history. Keeps the file's length right.
        let lost = min(max(0, history.oldestFrame - range.lowerBound), Int64(range.count))
        if lost > 0 { try emit(.silence(lost)) }
        let rest = (range.lowerBound + lost)..<range.upperBound
        if !rest.isEmpty { try emit(.audio(rest)) }
    }

    private func finish(_ finished: Take, at end: Int64, _ ending: Take.Ending,
                        _ emit: (TakeEvent) throws -> Void) rethrows {
        var finished = finished
        finished.fileEnd = end
        finished.ending = ending

        // Keys played along the way belong to this sample. One pressed as it was
        // fading out, or during the closing silence, may still be about to sound.
        let settled = ending == .silence ? max(finished.soundStart, finished.lastSound - frames(Self.chordSpread)) : end
        while let key = keys.first, key.frame <= settled { finished.keys.append(keys.removeFirst()) }

        previousSoundEnd = ending == .silence ? finished.lastSound + 1 : end
        lastLoud = end - 1
        cursor = end
        take = nil
        state = ending != .silence && settings.trigger == .anySound ? .untilQuiet : .listening
        try emit(.ended(finished))
    }

    private func waitForQuiet(_ history: AudioHistory) -> Bool {
        guard settings.trigger == .anySound else {
            state = .listening
            return true
        }
        let quiet = max(1, frames(settings.stopAfter))
        while cursor < history.endFrame {
            guard let loud = history.firstFrame(above: settings.silence.amplitude, in: cursor..<history.endFrame) else {
                cursor = history.endFrame
                break
            }
            if loud - lastLoud > quiet { break }
            lastLoud = loud
            cursor = loud + 1
        }
        guard history.endFrame - 1 - lastLoud >= quiet else { return false }
        previousSoundEnd = lastLoud + 1
        cursor = lastLoud + 1 + quiet
        state = .listening
        return true
    }

    private func frames(_ seconds: Double) -> Int64 { Int64((seconds * sampleRate).rounded()) }
    private func range(_ from: Int64, _ to: Int64) -> Range<Int64> { from..<max(from, to) }
}
