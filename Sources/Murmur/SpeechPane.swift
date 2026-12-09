// The Speech page: which Whisper model turns your voice into text, and your vocabulary.

import SwiftUI

struct SpeechPane: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var library: ModelLibrary

    var body: some View {
        Form {
            Section {
                ForEach(library.all) { model in
                    ModelRow(model: model, settings: settings, library: library)
                }
            } header: {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeader(symbol: "waveform", tint: .blue, title: "Speech",
                               subtitle: "The model that turns your voice into text, right here on your Mac, and the words it should know.")
                        .pageHeaderInForm()
                    Text("Speech model")
                }
            } footer: {
                Label("Runs on your Mac's graphics chip. Your voice never leaves this Mac.", systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                VocabularyEditor()
            } header: {
                Text("Vocabulary")
            } footer: {
                Text("Names and words Murmur should spell your way. Whisper is nudged towards them, and the AI tidy-up uses them too.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .ambientGlow([.blue, .cyan, .indigo])
        .onAppear { library.refresh() }
    }
}

private struct ModelRow: View {
    let model: WhisperModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var library: ModelLibrary
    @State private var confirmingDelete = false

    private var isInstalled: Bool { library.installed.contains(model.file) }
    private var isActive: Bool { settings.prefs.whisperModel == model.file && isInstalled }
    private var progress: Double? { library.downloading[model.file] }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isActive ? "checkmark.circle.fill" : isInstalled ? "circle" : "arrow.down.circle")
                .font(.title2)
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary.opacity(isInstalled ? 0.6 : 0.4))
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(model.title).fontWeight(.medium)
                    if model.recommended { Tag("Recommended", tint: .blue) }
                    if isActive { Tag("In use", tint: .green) }
                }
                Text(model.summary).font(.callout).foregroundStyle(.secondary)
                if let progress {
                    HStack(spacing: 8) {
                        ProgressView(value: progress).frame(maxWidth: 220)
                        Text("\(Int(progress * Double(model.megabytes))) of \(model.megabytes) MB")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                if let failure = library.failures[model.file] {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Spacer(minLength: 12)
            actions
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { if isInstalled { settings.prefs.whisperModel = model.file } }
        .confirmationDialog("Delete \(model.title)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) { library.delete(model) }
        } message: {
            Text(model.megabytes > 0 ? "This frees \(model.megabytes) MB. You can download it again any time." : "You can add it again any time.")
        }
    }

    @ViewBuilder private var actions: some View {
        if progress != nil {
            Button("Cancel") { library.cancel(model) }
        } else if !isInstalled {
            Button {
                library.download(model)
            } label: {
                Text("Download · \(model.megabytes) MB")
            }
        } else {
            HStack(spacing: 8) {
                if !isActive {
                    Button("Use") { settings.prefs.whisperModel = model.file }
                }
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.url]) }
                    Button("Delete…", role: .destructive) { confirmingDelete = true }
                        .disabled(isActive)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }
}

/// Your words as removable chips, with a field to add more. Edits vocabulary.txt directly.
private struct VocabularyEditor: View {
    @State private var words = readVocabulary()
    @State private var newWord = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if words.isEmpty {
                Text("No words yet.").foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(words, id: \.self) { word in
                        WordChip(word: word) {
                            removeFromVocabulary(word)
                            withAnimation(.easeOut(duration: 0.15)) { words = readVocabulary() }
                        }
                    }
                }
            }
            HStack {
                TextField("Add a word", text: $newWord, prompt: Text("Add a name or word, e.g. Priya"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(.vertical, 4)
    }

    private func add() {
        addToVocabulary(newWord)
        newWord = ""
        withAnimation(.easeOut(duration: 0.15)) { words = readVocabulary() }
        fieldFocused = true
    }
}

private struct WordChip: View {
    let word: String
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Text(word)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(hovering ? Color.primary.opacity(0.6) : Color.secondary.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help("Remove \(word)")
        }
        .font(.callout)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.accentColor.opacity(hovering ? 0.16 : 0.1)))
        .onHover { hovering = $0 }
    }
}
