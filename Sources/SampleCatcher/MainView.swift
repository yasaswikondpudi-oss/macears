import MacAudio
import SwiftUI

struct MainView: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                DisplayView(model: model)
                TransportView(model: model)
                if let notice = Notice(model) { NoticeView(notice: notice) }
                SettingsView(model: model)
            }
            .padding(20)
            Divider()
            SampleListView(model: model)
        }
        .frame(minWidth: 480, minHeight: 640)
        // Otherwise the first text field would start out being edited.
        .onAppear { DispatchQueue.main.async { endEditing() } }
    }
}

@MainActor func endEditing() { NSApp.keyWindow?.makeFirstResponder(nil) }

/// Which app, whether it can be heard, and the one big button.
struct TransportView: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            AppPicker(model: model)
            Spacer(minLength: 0)
            Toggle(isOn: $model.isMuted) {
                Label("Mute", systemImage: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .toggleStyle(.button)
            .help("Silences \(model.sourceName) while Sample Catcher is listening. Recordings aren’t affected.")
            Button { model.isListening ? model.stop() : model.start() } label: {
                Text(model.isListening ? "Stop" : "Start").frame(minWidth: 64)
            }
            .buttonStyle(.borderedProminent)
            .tint(model.isListening ? .gray : .accentColor)
            .disabled(model.source == nil)
            .help(model.isListening ? "Stop listening (⌘R)" : "Start listening (⌘R)")
        }
        .controlSize(.large)
    }
}

struct AppPicker: View {
    @Bindable var model: AppModel

    var body: some View {
        Menu {
            Picker("App", selection: $model.source) {
                ForEach(choices) { app in
                    Label { Text(app.name) } icon: { Image(nsImage: icon(app.url)) }.tag(Optional(app))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Choose Another App…") { model.chooseApp() }
        } label: {
            if let source = model.source {
                Label { Text(source.name) } icon: { Image(nsImage: icon(source.url)) }
            } else {
                Text("Choose an App")
            }
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .help("The app to record")
    }

    /// All open apps, and the chosen one even if it is closed.
    private var choices: [SourceApp] {
        guard let source = model.source, !model.openApps.contains(source) else { return model.openApps }
        return [source] + model.openApps.filter { $0.id != source.id }
    }

    private func icon(_ url: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage ?? NSImage()
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}
