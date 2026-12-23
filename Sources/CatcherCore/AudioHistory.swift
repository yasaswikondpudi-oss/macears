import Foundation

/// The last few seconds of sound, always being recorded, on one unbroken
/// timeline. Every frame has a number that never changes, so "half a second
/// before that sound" is simple arithmetic. Holes, from an overloaded Mac or an
/// app that closed its audio device, become silence of the same length.
public final class AudioHistory {
    public let sampleRate: Double
    public let capacity: Int
    /// One past the newest frame.
    public private(set) var endFrame: Int64 = 0
    /// How many times sound went missing while the device was running.
    public private(set) var dropouts = 0

    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private var anchors: [(frame: Int64, time: Double)] = []
    private var nextSampleTime: Double?
    private var isTakingOver = false

    public init(sampleRate: Double, seconds: Double) {
        self.sampleRate = sampleRate
        capacity = max(1, Int(sampleRate * seconds))
        left = .allocate(capacity: capacity)
        right = .allocate(capacity: capacity)
        left.initialize(repeating: 0, count: capacity)
        right.initialize(repeating: 0, count: capacity)
    }

    deinit {
        left.deallocate()
        right.deallocate()
    }

    public var oldestFrame: Int64 { max(0, endFrame - Int64(capacity)) }

    // MARK: Recording

    /// - Parameters:
    ///   - time: when the first frame happened, in seconds on the machine's clock.
    ///   - sampleTime: its position on the device's own sample clock, if known.
    public func append(left newLeft: UnsafePointer<Float>, right newRight: UnsafePointer<Float>,
                       count: Int, time: Double, sampleTime: Double?) {
        var (newLeft, newRight, count, time) = (newLeft, newRight, count, time)
        var sampleTime = sampleTime
        if isTakingOver, let end = self.time(ofFrame: endFrame) {
            // The new device was started before the old one stopped, so nothing
            // is lost. What both of them heard is only used once.
            let known = min(count, max(0, Int(((end - time) * sampleRate).rounded())))
            newLeft += known
            newRight += known
            count -= known
            time += Double(known) / sampleRate
            sampleTime = sampleTime.map { $0 + Double(known) }
        }
        guard count > 0 else { return }
        isTakingOver = false
        appendSilence(missingFrames(before: time, sampleTime: sampleTime))

        anchors.append((endFrame, time))
        write(newLeft, newRight, count)
        nextSampleTime = sampleTime.map { $0 + Double(count) }

        if anchors.count > 64, anchors[32].frame < oldestFrame { anchors.removeFirst(32) }
    }

    /// An app that closes its audio device stops the flow of blocks altogether.
    /// Call this regularly so the timeline keeps moving, with silence, until
    /// blocks come back.
    public func fillStall(now: Double) {
        guard let end = time(ofFrame: endFrame) else { return }
        let tolerance = 0.25
        guard now - end > tolerance else { return }
        appendSilence(Int((now - end - tolerance / 2) * sampleRate))
        nextSampleTime = nil
    }

    /// The next block comes from another device, whose sample clock has nothing to do with the last one's.
    public func deviceChanged() {
        nextSampleTime = nil
        isTakingOver = true
    }

    private func missingFrames(before time: Double, sampleTime: Double?) -> Int {
        guard let expected = self.time(ofFrame: endFrame) else { return 0 }
        if let sampleTime, let next = nextSampleTime {
            let jump = sampleTime - next
            if abs(jump) < 1 { return 0 }
            if jump > 0, jump < sampleRate * 5 {
                dropouts += 1
                return Int(jump.rounded())
            }
        }
        // The device restarted its sample clock, so go by the machine's.
        let hole = time - expected
        return hole > 0.005 ? Int((hole * sampleRate).rounded()) : 0
    }

    private func write(_ newLeft: UnsafePointer<Float>, _ newRight: UnsafePointer<Float>, _ count: Int) {
        // Only the newest `capacity` frames can survive anyway.
        var offset = max(0, count - capacity)
        while offset < count {
            let at = Int((endFrame + Int64(offset)) % Int64(capacity))
            let run = min(count - offset, capacity - at)
            (left + at).update(from: newLeft + offset, count: run)
            (right + at).update(from: newRight + offset, count: run)
            offset += run
        }
        endFrame += Int64(count)
    }

    private func appendSilence(_ count: Int) {
        guard count > 0 else { return }
        var offset = max(0, count - capacity)
        while offset < count {
            let at = Int((endFrame + Int64(offset)) % Int64(capacity))
            let run = min(count - offset, capacity - at)
            (left + at).update(repeating: 0, count: run)
            (right + at).update(repeating: 0, count: run)
            offset += run
        }
        endFrame += Int64(count)
    }

    // MARK: Time

    public func frame(at time: Double) -> Int64? {
        guard let anchor = anchors.last(where: { $0.time <= time }) ?? anchors.first else { return nil }
        return anchor.frame + Int64(((time - anchor.time) * sampleRate).rounded())
    }

    public func time(ofFrame frame: Int64) -> Double? {
        guard let anchor = anchors.last(where: { $0.frame <= frame }) ?? anchors.first else { return nil }
        return anchor.time + Double(frame - anchor.frame) / sampleRate
    }

    // MARK: Reading

    /// Calls `body` with the one or two unbroken stretches of memory that hold
    /// `range`, in order. Frames too old to still be here are skipped.
    public func forEachStretch(in range: Range<Int64>,
                               _ body: (Int64, UnsafePointer<Float>, UnsafePointer<Float>, Int) throws -> Void) rethrows {
        var frame = max(range.lowerBound, oldestFrame)
        let end = min(range.upperBound, endFrame)
        while frame < end {
            let at = Int(frame % Int64(capacity))
            let run = min(Int(end - frame), capacity - at)
            try body(frame, UnsafePointer(left + at), UnsafePointer(right + at), run)
            frame += Int64(run)
        }
    }

    /// The louder of the two sides at one frame.
    func level(at frame: Int64) -> Float {
        guard frame >= oldestFrame, frame < endFrame else { return 0 }
        let at = Int(frame % Int64(capacity))
        return max(abs(left[at]), abs(right[at]))
    }

    func firstFrame(above level: Float, in range: Range<Int64>) -> Int64? {
        var frame = max(range.lowerBound, oldestFrame)
        let end = min(range.upperBound, endFrame)
        while frame < end {
            if self.level(at: frame) > level { return frame }
            frame += 1
        }
        return nil
    }

    /// Follows a sound back to where it began: the earliest frame that `frame`
    /// is connected to without a pause of `pause` frames or more.
    func startOfSound(at frame: Int64, above level: Float, notBefore bound: Int64, pause: Int64) -> Int64 {
        var start = frame
        var probe = frame - 1
        let bound = max(bound, oldestFrame)
        while probe >= bound, start - probe < pause {
            if self.level(at: probe) > level { start = probe }
            probe -= 1
        }
        return start
    }
}
