import RecorderCore
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Picker("Start with", selection: $model.recording.trigger) {
                Text("A MIDI key").tag(StartTrigger.midiKey)
                Text("Any sound").tag(StartTrigger.anySound)
            }
            .help(model.recording.trigger == .midiKey
                ? "Records the sound that follows a key on \(keyboards)."
                : "Records whenever \(model.sourceName) makes a sound. For apps without a MIDI keyboard.")

            Picker("Keep before the sound", selection: $model.recording.leadIn) {
                ForEach([0, 0.2, 0.5, 1], id: \.self) { Text(seconds($0)) }
            }
            .help("How much of the time before the sound is in the file")

            Picker("Stop after silence of", selection: $model.recording.stopAfter) {
                ForEach([0.2, 0.5, 1, 2], id: \.self) { Text(seconds($0)) }
            }
            .help("How long it has to be silent before the recording ends. That silence stays in the file.")

            Picker("Silence means", selection: $model.recording.silence) {
                Text("Absolute silence").tag(SilenceLevel.absolute)
                Divider()
                Text("Quieter than −90 dB").tag(SilenceLevel.minus90)
                Text("Quieter than −75 dB").tag(SilenceLevel.minus75)
                Text("Quieter than −60 dB").tag(SilenceLevel.minus60)
                Text("Quieter than −45 dB").tag(SilenceLevel.minus45)
            }
            .pickerStyle(.menu)
            .fixedSize()
            .help("Some instruments and effects never get completely silent. Choose a level above their noise then.")

            LabeledContent("Save as") {
                HStack(spacing: 6) {
                    Picker("Format", selection: $model.output.format) {
                        Text("16-bit WAV").tag(SampleFormat.int16)
                        Text("24-bit WAV").tag(SampleFormat.int24)
                        Text("32-bit float WAV").tag(SampleFormat.float32)
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    Text("in")
                    Button { model.chooseFolder() } label: {
                        Label(model.output.folder.lastPathComponent, systemImage: "folder")
                    }
                    .help(model.output.folder.path)
                }
            }

            LabeledContent("Name") {
                HStack(spacing: 6) {
                    TextField("Name", text: $model.output.prefix, prompt: Text("Optional text"))
                        .labelsHidden()
                        .frame(width: 130)
                    TimelineView(.periodic(from: .now, by: 1)) { moment in
                        Text(FileNaming.timeStamp(moment.date) + ".wav").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .help("The time the sound began: hour, minute, second and millisecond")
                }
            }
        }
        .formStyle(.columns)
        .pickerStyle(.segmented)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var keyboards: String {
        guard let keyboards = model.keyboards, !keyboards.isEmpty else { return "a MIDI keyboard" }
        return keyboards.formatted()
    }

    private func seconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) + " s" }
}
