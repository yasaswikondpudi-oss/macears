import Foundation

/// Writes a stereo WAV file piece by piece.
public final class WavWriter {
    public let url: URL
    public private(set) var frames = 0

    private let format: SampleFormat
    private let sampleRate: Int
    private let file: FileHandle
    private var buffer = Data()
    private var isOpen = true

    public init(url: URL, sampleRate: Double, format: SampleFormat) throws {
        self.url = url
        self.format = format
        self.sampleRate = Int(sampleRate.rounded())
        try Data().write(to: url)
        file = try FileHandle(forWritingTo: url)
        try file.write(contentsOf: header())
    }

    deinit { try? file.close() }

    public func append(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) throws {
        guard count > 0 else { return }
        buffer.removeAll(keepingCapacity: true)
        buffer.reserveCapacity(count * 2 * format.bytesPerSample)
        for i in 0..<count {
            encode(left[i])
            encode(right[i])
        }
        try file.write(contentsOf: buffer)
        frames += count
    }

    /// Completes the header and closes the file.
    public func close() throws {
        guard isOpen else { return }
        isOpen = false
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header())
        try file.close()
    }

    @inline(__always)
    private func encode(_ sample: Float) {
        switch format {
        case .float32:
            withUnsafeBytes(of: sample.bitPattern.littleEndian) { buffer.append(contentsOf: $0) }
        case .int24:
            // Whole steps of 2^-23, the way Core Audio converts, so 24-bit sound comes out identical.
            let value = Int32(max(-8_388_608, min(8_388_607, (sample * 8_388_608).rounded(.toNearestOrEven))))
            buffer.append(UInt8(truncatingIfNeeded: value))
            buffer.append(UInt8(truncatingIfNeeded: value >> 8))
            buffer.append(UInt8(truncatingIfNeeded: value >> 16))
        case .int16:
            let value = Int16(max(-32_768, min(32_767, (sample * 32_768).rounded(.toNearestOrEven))))
            withUnsafeBytes(of: value.littleEndian) { buffer.append(contentsOf: $0) }
        }
    }

    private func header() -> Data {
        let frameBytes = 2 * format.bytesPerSample
        let dataBytes = frames * frameBytes
        let isFloat = format == .float32

        var chunks = Data()
        chunks.append(ascii: "WAVE")
        chunks.append(ascii: "fmt ")
        chunks.append(UInt32(16))
        chunks.append(UInt16(isFloat ? 3 : 1))
        chunks.append(UInt16(2))
        chunks.append(UInt32(sampleRate))
        chunks.append(UInt32(sampleRate * frameBytes))
        chunks.append(UInt16(frameBytes))
        chunks.append(UInt16(format.bytesPerSample * 8))
        if isFloat {
            // Required for anything that isn't plain integer sound.
            chunks.append(ascii: "fact")
            chunks.append(UInt32(4))
            chunks.append(UInt32(frames))
        }
        chunks.append(ascii: "data")
        chunks.append(UInt32(dataBytes))

        var header = Data()
        header.append(ascii: "RIFF")
        header.append(UInt32(chunks.count + dataBytes))
        header.append(chunks)
        return header
    }
}

private extension Data {
    mutating func append(ascii text: String) { append(contentsOf: Array(text.utf8)) }
    mutating func append<T: FixedWidthInteger>(_ value: T) {
        append(contentsOf: Swift.withUnsafeBytes(of: value.littleEndian) { Array($0) })
    }
}
