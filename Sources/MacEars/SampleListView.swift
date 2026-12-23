import RecorderCore
import SwiftUI

struct SampleListView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Samples").font(.headline)
                if !model.samples.isEmpty { Text(model.samples.count, format: .number).foregroundStyle(.secondary) }
                Spacer()
                Button("Show in Finder") { model.showFolder() }.buttonStyle(.link)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if model.samples.isEmpty {
                ContentUnavailableView {
                    Label("No samples yet", systemImage: "waveform")
                } description: {
                    Text("Press Start and play. Every sound becomes a file of its own, named after the time you played it.")
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.samples) { sample in
                            SampleRow(sample: sample, model: model)
                            Divider().padding(.leading, 20)
                        }
                    }
                    .animation(.snappy, value: model.samples.map(\.id))
                }
            }
        }
        .background {
            // Behind everything, so it never takes a click away from a name.
            Color(nsColor: .textBackgroundColor).onTapGesture { endEditing() }
        }
        .alert("The name wasn’t changed", isPresented: Binding { model.renameError != nil } set: { if !$0 { model.renameError = nil } }) {
        } message: {
            Text(model.renameError ?? "")
        }
    }
}

struct SampleRow: View {
    let sample: RecordedSample
    let model: AppModel
    @State private var isHovered = false
    @State private var isRenaming = false

    private var isPlaying: Bool { model.player.sample == sample.id }

    var body: some View {
        HStack(spacing: 12) {
            Button { model.player.toggle(sample.id, sample.url) } label: {
                Image(systemName: isPlaying ? "stop.fill" : "play.fill").frame(width: 18, height: 28).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isPlaying ? "Stop" : "Play")

            TimelineView(.animation(paused: !isPlaying)) { _ in
                WaveformView(bars: sample.waveform, progress: isPlaying ? model.player.progress : 0)
            }
            .frame(width: 96, height: 28)
            .contentShape(.rect)
            .onDrag { NSItemProvider(object: sample.url as NSURL) }
            .help("Drag this into \(model.sourceName), the Finder or any other app")

            VStack(alignment: .leading, spacing: 1) {
                NameField(name: sample.name, isEditing: $isRenaming) { model.rename(sample, to: $0) }
                HStack(spacing: 4) {
                    Text(details).foregroundStyle(.secondary)
                    if let problem { Label(problem.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem.help) }
                }
                .font(.caption)
                .lineLimit(1)
                .padding(.leading, 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button { model.showInFinder(sample) } label: { Image(systemName: "magnifyingglass") }
                .help("Show in Finder")
                .opacity(isHovered ? 1 : 0)
            Button { model.moveToTrash(sample) } label: { Image(systemName: "trash") }
                .help("Move to Trash")
                .opacity(isHovered ? 1 : 0)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background {
            Rectangle().fill(Color.primary.opacity(isHovered ? 0.05 : 0.0001)).onTapGesture { endEditing() }
        }
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Rename") { isRenaming = true }
            Button("Show in Finder") { model.showInFinder(sample) }
            Button("Move to Trash") { model.moveToTrash(sample) }
        }
    }

    private var details: String {
        var parts = [sample.duration.formatted(.number.precision(.fractionLength(2))) + " s"]
        if !sample.notes.isEmpty { parts.insert(sample.notes.map(model.noteName).joined(separator: " "), at: 0) }
        if let delay = sample.keyToSound { parts.append("\(Int((delay * 1000).rounded())) ms after the key") }
        return parts.joined(separator: "  ·  ")
    }

    private var problem: (text: String, help: String)? {
        if sample.dropouts > 0 {
            return ("Gaps", "Your Mac was too busy and sound went missing. Record this one again.")
        } else if sample.isClipped {
            return ("Too loud", "The loudest parts are cut off. Turn \(model.sourceName) down, or save as 32-bit float.")
        } else if sample.ending == .tooLong {
            return ("Cut off", "It never got silent, so it was saved after ten minutes.")
        }
        return nil
    }
}

/// Looks like text. Editing starts with everything selected, as in the Finder:
/// click, type, press Return.
struct NameField: View {
    let name: String
    @Binding var isEditing: Bool
    let rename: (String) -> Void

    @State private var draft = ""
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if isEditing {
                TextField("Name", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .onAppear {
                        draft = name
                        isFocused = true
                    }
                    .onSubmit { finish(saving: true) }
                    .onExitCommand { finish(saving: false) }
                    .onChange(of: isFocused) { if !isFocused { finish(saving: true) } }
            } else {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentShape(.rect)
                    .onTapGesture { isEditing = true }
                    .help("Click to rename")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Renames this sample")
            }
        }
        .fontWeight(.medium)
        .monospacedDigit()
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(isEditing ? Color(nsColor: .textBackgroundColor) : .primary.opacity(isHovered ? 0.08 : 0), in: .rect(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor.opacity(isEditing ? 1 : 0), lineWidth: 1.5))
        .onHover { isHovered = $0 }
    }

    private func finish(saving: Bool) {
        guard isEditing else { return }
        isEditing = false
        if saving, draft != name { rename(draft) }
    }
}

struct WaveformView: View {
    let bars: [Float]
    /// How far playback is, 0…1.
    var progress: Double = 0

    var body: some View {
        Canvas { context, size in
            guard !bars.isEmpty else { return }
            let step = size.width / CGFloat(bars.count)
            for (i, level) in bars.enumerated() {
                // The square root keeps quiet tails visible, as on the display.
                let height = max(1, CGFloat(min(1, level)).squareRoot() * size.height)
                let bar = CGRect(x: CGFloat(i) * step, y: (size.height - height) / 2, width: max(1, step - 0.5), height: height)
                let isPlayed = Double(i) / Double(bars.count) < progress
                context.fill(Path(bar), with: isPlayed ? .color(.accentColor) : .style(.secondary))
            }
        }
        .accessibilityHidden(true)
    }
}
