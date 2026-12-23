import SwiftUI

@main
struct SampleCatcherApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Sample Catcher", id: "main") {
            MainView(model: model)
                .onAppear { delegate.opened(model) }
        }
        .defaultSize(width: 520, height: 740)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Recording") {
                Button(model.isListening ? "Stop" : "Start") { model.isListening ? model.stop() : model.start() }
                    .keyboardShortcut("r")
                    .disabled(model.source == nil)
                Button("Finish This Sample Now") { model.finishSample() }
                    .keyboardShortcut(".")
                    .disabled(!model.isRecording)
                Toggle("Mute \(model.sourceName)", isOn: $model.isMuted)
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Button("Show Samples in Finder") { model.showFolder() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?

    func opened(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        model.opened()
    }

    func applicationDidBecomeActive(_ notification: Notification) { model?.forgetMissingFiles() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Saves the sample being recorded before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.isListening else { return .terminateNow }
        model.stop { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}
