import RecorderCore
import SwiftUI

/// The recorder's display, like the one on a hardware sampler. Unlit when off,
/// green while listening, red while recording.
struct DisplayView: View {
    let model: AppModel

    /// Size of one of the display's pixels. Drawn with four real ones, so there is room for a gap.
    private let dot = 2.0
    private let detail = 4

    var body: some View {
        let contents = self.contents
        GeometryReader { space in
            let bitmap = LCDScreen.draw(contents, width: Int(space.size.width / dot), height: Int(space.size.height / dot))
            if let image = bitmap.image(detail: detail, colors: light) {
                Image(decorative: image, scale: Double(detail) / dot)
            }
        }
        .frame(height: 66 * dot)
        .clipShape(.rect(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(.black.opacity(0.3)))
        .padding(10)
        .background(Color(white: 0.13), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
        .accessibilityElement()
        .accessibilityLabel(contents.message)
        .accessibilityValue(contents.reading)
    }

    private var light: LCDColors {
        guard model.connection == .running else { return .unlit }
        return model.status.state == .recording ? .red : .green
    }

    private var contents: LCDScreen.Contents {
        let status = model.status
        switch model.connection {
        case .off: return .init(message: model.source == nil ? "Choose an app" : "Press start")
        case .connecting: return .init(message: model.isMacOSAsking ? "Waiting for your answer" : "Connecting")
        case .waitingForApp: return .init(message: "Waiting for \(model.sourceName)")
        case .noPermission: return .init(message: "No permission")
        case .needsRelaunch, .failed: return .init(message: "Not connected")
        case .running: break
        }
        let level = Decibels.of(status.level)
        var contents = LCDScreen.Contents(message: "", reading: level > -100 ? "\(Int(level.rounded())) dB" : "", scope: status.scope)
        switch status.state {
        case .listening: contents.message = model.recording.trigger == .midiKey ? "Play a key" : "Listening"
        case .waitingForSound: contents.message = "Key pressed"
        case .untilQuiet: contents.message = "Waiting for silence"
        case .recording:
            contents.message = "Recording"
            contents.reading = String(format: "%.1f s", status.elapsed)
            // The bar only appears once the sound is really over, not between two waves of a deep bass.
            contents.silence = status.quietFor > 0.05 ? status.quietFor / model.recording.stopAfter : 0
        }
        return contents
    }
}

extension LCDColors {
    static let unlit = LCDColors(ink: 0x39403A, clear: 0x828C7A, gap: 0x87917F)
    static let green = LCDColors(ink: 0x26330F, clear: 0xBFD14C, gap: 0xC9DA5C)
    static let red = LCDColors(ink: 0x3A0A02, clear: 0xFF7F50, gap: 0xFF8D62)
}

private extension LCDBitmap {
    func image(detail: Int, colors: LCDColors) -> CGImage? {
        let pixels = enlarged(by: detail, colors: colors)
        guard !pixels.isEmpty, let provider = CGDataProvider(data: pixels.withUnsafeBytes { Data($0) } as CFData) else { return nil }
        return CGImage(width: width * detail, height: height * detail, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * detail * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
