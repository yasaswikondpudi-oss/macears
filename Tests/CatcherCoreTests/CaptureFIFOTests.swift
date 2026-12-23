import CaptureFIFO
import XCTest

final class CaptureFIFOTests: XCTestCase {
    private func write(_ fifo: OpaquePointer, _ streams: [(samples: [Float], channels: Int)], sampleTime: Double = 0) -> Bool {
        var sources: [capture_source] = []
        var pointers: [UnsafeMutablePointer<Float>] = []
        for stream in streams {
            let copy = UnsafeMutablePointer<Float>.allocate(capacity: max(1, stream.samples.count))
            copy.initialize(from: stream.samples, count: stream.samples.count)
            pointers.append(copy)
            sources.append(capture_source(samples: copy, channels: UInt32(stream.channels),
                                          frames: UInt32(stream.samples.count / stream.channels)))
        }
        defer { pointers.forEach { $0.deallocate() } }
        return capture_fifo_write(fifo, sources, UInt32(sources.count), 7, sampleTime, 3)
    }

    private func read(_ fifo: OpaquePointer) -> (left: [Float], right: [Float], block: capture_block)? {
        var block = capture_block()
        guard capture_fifo_peek(fifo, &block) else { return nil }
        var left = [Float](repeating: 9, count: Int(block.frames)), right = left
        capture_fifo_read(fifo, &left, &right)
        return (left, right, block)
    }

    func testStereoComesOutUntouched() {
        let fifo = capture_fifo_create(64, 4)!
        defer { capture_fifo_destroy(fifo) }
        XCTAssertTrue(write(fifo, [([0.1, -0.2, 0.3, -0.4], 2)], sampleTime: 42))
        let result = read(fifo)!
        XCTAssertEqual(result.left, [0.1, 0.3])
        XCTAssertEqual(result.right, [-0.2, -0.4])
        XCTAssertEqual(result.block.sampleTime, 42)
        XCTAssertEqual(result.block.hostTime, 7)
        XCTAssertNil(read(fifo))
    }

    func testMonoGoesToBothSides() {
        let fifo = capture_fifo_create(64, 4)!
        defer { capture_fifo_destroy(fifo) }
        _ = write(fifo, [([0.5, -0.5], 1)])
        let result = read(fifo)!
        XCTAssertEqual(result.left, [0.5, -0.5])
        XCTAssertEqual(result.right, [0.5, -0.5])
    }

    func testAnyOutputPairOfABigInterfaceKeepsItsFullLevel() {
        // An app playing into outputs 3-4 of an 8-channel interface.
        let fifo = capture_fifo_create(64, 4)!
        defer { capture_fifo_destroy(fifo) }
        _ = write(fifo, [([0, 0, 0.7, -0.6, 0, 0, 0, 0], 8)])
        XCTAssertEqual(read(fifo)!.left, [0.7])
        // The same interface as four stereo streams, then as eight mono ones.
        _ = write(fifo, [([0, 0], 2), ([0.7, -0.6], 2), ([0, 0], 2), ([0, 0], 2)])
        let stereoStreams = read(fifo)!
        XCTAssertEqual(stereoStreams.left + stereoStreams.right, [0.7, -0.6])
        _ = write(fifo, (0..<8).map { ([$0 == 2 ? 0.7 : $0 == 3 ? -0.6 : 0], 1) })
        let monoStreams = read(fifo)!
        XCTAssertEqual(monoStreams.left + monoStreams.right, [0.7, -0.6])
    }

    func testFullQueueDropsTheNewBlockAndCountsIt() {
        let fifo = capture_fifo_create(4, 8)!
        defer { capture_fifo_destroy(fifo) }
        XCTAssertTrue(write(fifo, [([1, 1, 2, 2, 3, 3], 2)]))
        XCTAssertFalse(write(fifo, [([4, 4, 5, 5], 2)]))
        XCTAssertEqual(capture_fifo_dropped(fifo), 1)
        XCTAssertEqual(capture_fifo_callbacks(fifo), 2, "macOS did call twice, so the watchdog must stay calm")
        XCTAssertEqual(read(fifo)!.left, [1, 2, 3])
        XCTAssertTrue(write(fifo, [([4, 4, 5, 5], 2)]))      // wraps around the end of the memory
        XCTAssertEqual(read(fifo)!.left, [4, 5])
    }

    func testTwoThreadsNeverMixUpASingleSample() {
        // One thread writes a counting signal in odd-sized blocks as fast as it can,
        // the other reads it back. Any race would break the count.
        nonisolated(unsafe) let fifo = capture_fifo_create(10_007, 101)!
        defer { capture_fifo_destroy(fifo) }
        let total = 400_000
        let writer = Thread {
            var next = 0, size = 1
            while next < total {
                let count = min(size, total - next)
                var samples = [Float](repeating: 0, count: count * 2)
                for i in 0..<count {
                    samples[2 * i] = Float((next + i) % 1_000_003)
                    samples[2 * i + 1] = -samples[2 * i]
                }
                let sent = samples.withUnsafeBufferPointer { pointer -> Bool in
                    var source = capture_source(samples: pointer.baseAddress, channels: 2, frames: UInt32(count))
                    return capture_fifo_write(fifo, &source, 1, 0, Double(next), 3)
                }
                if sent { next += count; size = size % 997 + 1 } else { sched_yield() }
            }
        }
        writer.start()
        var expected = 0
        let deadline = Date().addingTimeInterval(30)
        while expected < total, Date() < deadline {
            guard let (left, right, block) = read(fifo) else { sched_yield(); continue }
            guard block.sampleTime == Double(expected) else { return XCTFail("block out of order at \(expected)") }
            for i in 0..<left.count where left[i] != Float((expected + i) % 1_000_003) || right[i] != -left[i] {
                return XCTFail("wrong sample at \(expected + i)")
            }
            expected += left.count
        }
        XCTAssertEqual(expected, total)
    }
}
