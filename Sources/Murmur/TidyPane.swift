// The Tidy-up page: the AI that turns what you said into what you'd have typed.
// On/off, provider and key, model, a style per app, your own preferences, and a box to try it.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct TidyPane: View {
    @ObservedObject var settings: AppSettings
    @State private var keySaved = false

    private var provider: TidyProvider { settings.prefs.provider }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.prefs.tidyEnabled) {
                    TitledLabel(title: "Tidy up what you dictate", detail: "In the style you pick for each app, below. Meetings are summarised with the same AI.")
                }
                if settings.prefs.tidyEnabled && !keySaved {
                    Label("Add your \(provider.title) API key below to start.", systemImage: "key")
                        .foregroundStyle(.orange)
                }
            } header: {
                PageHeader(symbol: "sparkles", tint: .purple, title: "Tidy-up",
                           subtitle: "Takes out the ums and false starts, applies your corrections (“Tuesday, no, Wednesday”), fixes punctuation, and writes in the right style for each app.")
                    .pageHeaderInForm()
            } footer: {
                Label("Only the text is sent to \(provider.title), never your audio. If the AI is slow or unavailable, Murmur pastes your words as spoken.",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section("Provider") {
                HStack(spacing: 10) {
                    ForEach(TidyProvider.allCases) { option in
                        ProviderCard(provider: option, model: option == .openAI ? settings.prefs.openAIModel : settings.prefs.anthropicModel,
                                     selected: option == provider) {
                            settings.prefs.provider = option
                        }
                    }
                }
                .padding(.vertical, 4)
                KeyRow(provider: provider, saved: $keySaved).id(provider)
                ModelRow(settings: settings)
            }

            Section {
                Picker(selection: $settings.prefs.defaultStyle) {
                    ForEach(TidyStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                } label: {
                    TitledLabel(title: "Everywhere else", detail: settings.prefs.defaultStyle.summary)
                }
                AppStylesList(settings: settings)
            } header: {
                Text("Styles")
            } footer: {
                Text("Murmur checks which app you're talking into. “As spoken” skips the AI there, which suits terminals and code editors.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Section {
                Toggle(isOn: $settings.prefs.britishSpelling) {
                    TitledLabel(title: "British spelling", detail: "organise, colour, centre")
                }
                VStack(alignment: .leading, spacing: 6) {
                    TitledLabel(title: "Anything else it should know",
                                detail: "Plain English, e.g. “Write kg, not kilograms” or “Never use exclamation marks”.")
                    TextEditor(text: $settings.prefs.extraInstructions)
                        .font(.body)
                        .frame(minHeight: 54)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.08)))
                }
                .padding(.vertical, 2)
            } header: {
                Text("Your preferences")
            }

            Section {
                TryIt(settings: settings)
            } header: {
                Text("Try it")
            } footer: {
                Text("Type or paste something the way you'd say it, then tidy it with your current settings.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .ambientGlow([.purple, .pink, .indigo])
    }
}

// MARK: - Provider

private struct ProviderCard: View {
    let provider: TidyProvider
    let model: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: provider.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.title).fontWeight(.semibold)
                    Text(model).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(hovering ? 0.04 : 0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The API key: a field to paste one, or a "saved in your Keychain" line with Replace and Remove.
private struct KeyRow: View {
    let provider: TidyProvider
    @Binding var saved: Bool
    @State private var key = ""
    @State private var replacing = false

    var body: some View {
        Group {
            if saved && !replacing {
                HStack(spacing: 10) {
                    Image(systemName: "key.fill").foregroundStyle(.green)
                    TitledLabel(title: "API key", detail: "Saved in your Keychain.")
                    Spacer()
                    Button("Replace") { replacing = true }
                    Button("Remove", role: .destructive) {
                        Keychain.delete(provider.rawValue)
                        saved = false
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SecureField("API key", text: $key, prompt: Text("Paste your \(provider.title) API key (\(provider.keyPlaceholder))"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(save)
                        Button("Save", action: save)
                            .keyboardShortcut(.defaultAction)
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if replacing { Button("Cancel") { replacing = false; key = "" } }
                    }
                    Link(destination: provider.keysPage) {
                        Label("Get a key from \(provider.title)", systemImage: "arrow.up.right.square")
                    }
                    .font(.callout)
                }
            }
        }
        .onAppear { saved = Keychain.read(provider.rawValue) != nil }
    }

    private func save() {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, Keychain.save(trimmed, for: provider.rawValue) else { return }
        key = ""
        replacing = false
        saved = true
    }
}

private struct ModelRow: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        HStack {
            TitledLabel(title: "Model", detail: "Small, fast models suit this well.")
            Spacer()
            TextField("Model", text: $settings.prefs.tidyModel)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 190)
            Menu {
                ForEach(settings.prefs.provider.suggestedModels, id: \.self) { model in
                    Button(model) { settings.prefs.tidyModel = model }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Suggested models")
        }
    }
}

// MARK: - Styles per app

private struct AppStylesList: View {
    @ObservedObject var settings: AppSettings

    /// Apps with a style that are installed on this Mac; the rest stay saved but out of sight.
    private var shown: [Binding<AppStyle>] {
        $settings.prefs.appStyles.filter { isInstalled(bundleID: $0.wrappedValue.bundleID) }
    }

    var body: some View {
        ForEach(shown) { $entry in
            HStack(spacing: 10) {
                Image(nsImage: appIcon(bundleID: entry.bundleID))
                    .resizable()
                    .frame(width: 24, height: 24)
                Text(entry.name)
                Spacer()
                Picker(entry.name, selection: $entry.style) {
                    ForEach(TidyStyle.allCases) { style in
                        Label(style.title, systemImage: style.symbol).tag(style)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Button {
                    withAnimation { settings.prefs.appStyles.removeAll { $0.bundleID == entry.bundleID } }
                } label: {
                    Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Use “Everywhere else” for \(entry.name)")
            }
        }
        AddAppMenu(settings: settings)
    }
}

private struct AddAppMenu: View {
    @ObservedObject var settings: AppSettings

    private var openApps: [NSRunningApplication] {
        let listed = Set(settings.prefs.appStyles.map(\.bundleID))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .filter { !listed.contains($0.bundleIdentifier!) }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    var body: some View {
        Menu {
            Section("Open now") {
                ForEach(openApps, id: \.processIdentifier) { app in
                    Button(app.localizedName ?? app.bundleIdentifier!) {
                        add(bundleID: app.bundleIdentifier!, name: app.localizedName ?? app.bundleIdentifier!)
                    }
                }
            }
            Divider()
            Button("Choose from Applications…", action: choose)
        } label: {
            Label("Add an app", systemImage: "plus.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func add(bundleID: String, name: String) {
        guard !settings.prefs.appStyles.contains(where: { $0.bundleID == bundleID }) else { return }
        withAnimation { settings.prefs.appStyles.append(AppStyle(bundleID: bundleID, name: name, style: .standard)) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        add(bundleID: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }
}

// MARK: - Try it

private struct TryIt: View {
    @ObservedObject var settings: AppSettings
    @State private var input = "um so can you tell priya that the uh design review is moving to tuesday, no, wednesday, and we still need the slides the budget and the demo"
    @State private var style = TidyStyle.standard
    @State private var output: String?
    @State private var failure: String?
    @State private var busy = false
    @State private var took: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $input)
                .font(.body)
                .frame(minHeight: 60)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.08)))

            HStack {
                Picker("Style", selection: $style) {
                    ForEach(TidyStyle.allCases.filter { $0 != .asSpoken }) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(action: run) {
                    Label("Tidy", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .disabled(busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let output {
                VStack(alignment: .leading, spacing: 6) {
                    Text(output)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Text(String(format: "%.1f s · %@", took, settings.prefs.tidyModel))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(output, forType: .string)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.purple.opacity(0.07))
                )
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.purple.opacity(0.25)))
                .transition(.opacity)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private func run() {
        busy = true
        failure = nil
        let started = Date()
        Task {
            do {
                let tidied = try await Tidier.tidy(input, style: style, prefs: settings.prefs, vocabulary: readVocabulary())
                took = Date().timeIntervalSince(started)
                withAnimation { output = tidied }
            } catch {
                output = nil
                failure = error.localizedDescription
            }
            busy = false
        }
    }
}
