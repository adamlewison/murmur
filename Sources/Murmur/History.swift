// Every dictation, kept on this Mac in history.json, the History page that shows them,
// and the system-wide ⌃⌥V shortcut that pastes the last one again.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// One dictation, e.g. { text: "Tell Priya it's live.", raw: "um tell priya it's live", tidiedWith: "gpt-6-luna",
/// date: 2026-12-09 10:41, app: "Slack" }. `raw` and `tidiedWith` are nil when the AI didn't touch it;
/// `app` is the app it was typed into, nil if macOS didn't say.
struct Dictation: Codable, Identifiable, Hashable {
    var id = UUID()
    let text: String
    var raw: String?
    var tidiedWith: String?
    let date: Date
    let app: String?
}

/// The newest 500 dictations, newest first, saved after every change.
@MainActor
final class History: ObservableObject {
    static let shared = History()
    private static let limit = 500
    private let file: URL

    @Published private(set) var items: [Dictation] = []

    /// `file` is where the list is kept; previews pass their own.
    init(file: URL = Paths.support.appendingPathComponent("history.json")) {
        self.file = file
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: file), let saved = try? decoder.decode([Dictation].self, from: data) {
            items = saved
        }
    }

    func add(_ dictation: Dictation) {
        items.insert(dictation, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func delete(_ dictation: Dictation) {
        items.removeAll { $0.id == dictation.id }
        save()
    }

    func clear() {
        items = []
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .prettyPrinted
        try? encoder.encode(items).write(to: file, options: .atomic)
    }
}

// MARK: - History page

struct HistoryPane: View {
    @ObservedObject var history: History
    @ObservedObject var settings: AppSettings
    @State private var search = ""
    @State private var copied: Dictation.ID?
    @State private var confirmingClear = false

    private var shown: [Dictation] {
        guard !search.isEmpty else { return history.items }
        return history.items.filter {
            $0.text.localizedCaseInsensitiveContains(search) || ($0.raw ?? "").localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                PageHeader(symbol: "clock.fill", tint: .orange, title: "History",
                           subtitle: "Everything you've dictated, kept on this Mac, so nothing is ever lost.")
                if !settings.prefs.keepHistory {
                    ContentUnavailableView {
                        Label("History is off", systemImage: "clock.badge.xmark")
                    } description: {
                        Text("Murmur isn't keeping your dictations.")
                    } actions: {
                        Button("Turn On History") { settings.prefs.keepHistory = true }
                            .buttonStyle(CapsuleButtonStyle())
                    }
                    .padding(.top, 30)
                } else if shown.isEmpty {
                    ContentUnavailableView(
                        history.items.isEmpty ? "Nothing yet" : "No matches",
                        systemImage: history.items.isEmpty ? "waveform" : "magnifyingglass",
                        description: Text(history.items.isEmpty
                            ? "Everything you dictate shows up here."
                            : "Nothing you've said contains “\(search)”."))
                        .padding(.top, 30)
                } else {
                    ForEach(days, id: \.day) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(dayTitle(group.day))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                            LazyVStack(spacing: 2) {
                                ForEach(group.items) { item in
                                    HistoryRow(item: item, copied: copied == item.id) { copy(item) }
                                        .contextMenu {
                                            Button("Copy") { copy(item) }
                                            if let raw = item.raw { Button("Copy what you said") { copy(raw, id: item.id) } }
                                            Divider()
                                            Button("Delete", role: .destructive) { withAnimation(.smooth) { history.delete(item) } }
                                        }
                                }
                            }
                            .surface(radius: 16, padding: 6)
                        }
                    }
                }
            }
            .padding(.horizontal, 34)
            .padding(.top, 30)
            .padding(.bottom, 40)
            .frame(maxWidth: 940)
            .frame(maxWidth: .infinity)
        }
        .ambientGlow([.orange, .yellow, .pink])
        .searchable(text: $search, placement: .toolbar, prompt: "Search history")
        .toolbar {
            ToolbarItem {
                Button(role: .destructive) { confirmingClear = true } label: {
                    Label("Clear history", systemImage: "trash")
                }
                .help("Delete every dictation")
                .disabled(history.items.isEmpty)
            }
        }
        .confirmationDialog("Delete all \(history.items.count) dictations?", isPresented: $confirmingClear) {
            Button("Delete all", role: .destructive) { history.clear() }
        } message: {
            Text("This can't be undone.")
        }
    }

    private var days: [(day: Date, items: [Dictation])] {
        let grouped = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0]!.sorted { $0.date > $1.date }) }
    }

    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func copy(_ item: Dictation) { copy(item.text, id: item.id) }

    private func copy(_ text: String, id: Dictation.ID) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = id
    }
}

private struct HistoryRow: View {
    let item: Dictation
    let copied: Bool
    let onCopy: () -> Void
    @State private var showingOriginal = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showingOriginal, let raw = item.raw {
                Text(raw)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.purple.opacity(0.07)))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            HStack(spacing: 6) {
                if let app = item.app {
                    Image(nsImage: appIcon(named: app)).resizable().frame(width: 14, height: 14)
                    Text(app)
                    Text("·")
                }
                Text(item.date.formatted(date: .omitted, time: .shortened))
                if item.raw != nil {
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { showingOriginal.toggle() }
                    } label: {
                        Label(showingOriginal ? "Hide what you said" : "Tidied · show what you said", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.purple)
                }
                Spacer()
                Button(action: onCopy) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? Color.green : Color.accentColor)
                .opacity(hovering || copied ? 1 : 0)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(hovering ? Color.primary.opacity(0.04) : .clear))
        .onHover { over in withAnimation(.easeOut(duration: 0.12)) { hovering = over } }
    }
}

/// The icon of a running or installed app by its name, e.g. "Slack"; a generic app icon otherwise.
@MainActor
private func appIcon(named name: String) -> NSImage {
    if let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }), let icon = running.icon {
        return icon
    }
    for folder in ["/Applications", "/System/Applications", "/Applications/Utilities"] {
        let path = "\(folder)/\(name).app"
        if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
    }
    return NSWorkspace.shared.icon(for: .application)
}

// MARK: - Global shortcut

/// A system-wide keyboard shortcut (e.g. ⌃⌥V) that runs `action` from any app. The key press is
/// consumed, so the app in front never sees it. Needs no permission. One per app.
@MainActor
final class GlobalShortcut {
    private static var action: (() -> Void)?
    private var ref: EventHotKeyRef?

    /// `key` is a virtual key code (kVK_ANSI_V); `modifiers` combines Carbon's controlKey, optionKey, cmdKey…
    init(key: Int, modifiers: Int, action: @escaping () -> Void) {
        Self.action = action
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalShortcut.action?() } }
            return noErr
        }, 1, &pressed, nil, nil)
        RegisterEventHotKey(UInt32(key), UInt32(modifiers), EventHotKeyID(signature: 0x4D524D52, id: 1), // "MRMR"
                            GetApplicationEventTarget(), 0, &ref)
    }
}
