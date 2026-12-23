import CatcherCore
import SwiftUI

/// Something the user should know, and what to do about it. One at a time, the
/// most important first.
struct Notice {
    var symbol: String
    var text: String
    var action: (label: String, run: @MainActor () -> Void)?

    @MainActor init?(_ model: AppModel) {
        let app = model.sourceName
        if let error = model.writeError {
            self.init("externaldrive.badge.exclamationmark", "The last sample couldn’t be saved in “\(model.output.folder.lastPathComponent)”. \(error)",
                      ("Choose Folder…", model.chooseFolder))
            return
        }
        switch model.connection {
        case .connecting where model.isMacOSAsking:
            self.init("hand.raised", "macOS is asking whether Sample Catcher may record other apps. Choose Allow.")
        case .noPermission:
            self.init("hand.raised", "macOS doesn’t let Sample Catcher record other apps yet. In System Settings, turn it on under System Audio Recording Only.",
                      ("Open System Settings", model.openPrivacySettings))
        case .needsRelaunch:
            self.init("hand.raised", "macOS stopped waiting for your answer. Reopen Sample Catcher, press Start and choose Allow.",
                      ("Reopen", model.relaunch))
        case .waitingForApp where !model.isSourceOpen:
            self.init("app.dashed", "\(app) isn’t open.", ("Open \(app)", model.openSource))
        case .waitingForApp:
            self.init("app.dashed", "\(app) hasn’t used any audio yet. Recording starts as soon as it does.")
        case .failed(let reason):
            self.init("exclamationmark.triangle", "\(app) can’t be recorded right now. Trying again. (\(reason))")
        case .running:
            if let hiss = model.hiss, let level = SilenceLevel.above(decibels: hiss) {
                self.init("waveform.path", "A faint noise at \(hiss) dB keeps this sample from ending.", ("Treat It as Silence", {
                    model.recording.silence = level
                }))
            } else if let note = model.silentKey {
                self.init("pianokeys", "\(model.noteName(note)) was pressed, but no sound came from \(app).")
            } else {
                fallthrough
            }
        default:
            guard model.recording.trigger == .midiKey, model.keyboards == [] else { return nil }
            self.init("pianokeys", "No MIDI keyboard is connected.", ("Start with Any Sound", { model.recording.trigger = .anySound }))
        }
    }

    private init(_ symbol: String, _ text: String, _ action: (label: String, run: @MainActor () -> Void)? = nil) {
        self.symbol = symbol
        self.text = text
        self.action = action
    }
}

struct NoticeView: View {
    let notice: Notice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: notice.symbol).font(.title3).foregroundStyle(.orange)
            Text(notice.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if let action = notice.action { Button(action.label, action: action.run).fixedSize() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.orange.opacity(0.1), in: .rect(cornerRadius: 8))
    }
}

private extension SilenceLevel {
    /// The strictest setting that treats a noise this loud as silence.
    static func above(decibels: Int) -> SilenceLevel? {
        allCases.first { Decibels.of($0.amplitude) >= Double(decibels) + 3 }
    }
}
