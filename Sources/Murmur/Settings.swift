// Everything you can change in Murmur's window, saved in UserDefaults as one JSON blob.
// API keys are not here: they live in the Keychain (Keychain.swift).

import AppKit

/// How the AI tidies text for a given app.
enum TidyStyle: String, Codable, CaseIterable, Identifiable {
    case standard, casual, formal, asSpoken

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .casual: "Casual"
        case .formal: "Formal"
        case .asSpoken: "As spoken"
        }
    }

    var summary: String {
        switch self {
        case .standard: "Clean and natural, the way you'd type it."
        case .casual: "Relaxed and short, for chats."
        case .formal: "Polished full sentences, for email."
        case .asSpoken: "No AI. Whisper's words, untouched."
        }
    }

    var symbol: String {
        switch self {
        case .standard: "text.alignleft"
        case .casual: "bubble.left.and.bubble.right"
        case .formal: "envelope"
        case .asSpoken: "waveform"
        }
    }

    /// The line the AI gets about tone; nil for `.asSpoken`, which skips the AI.
    var instruction: String? {
        switch self {
        case .standard: "Style: clear and natural, as the speaker would type it themselves."
        case .casual: "Style: a relaxed chat message. Keep it informal and short; contractions are fine."
        case .formal: "Style: polished, professional writing for an email. Full sentences and correct grammar, keeping the speaker's wording."
        case .asSpoken: nil
        }
    }
}

/// Who tidies the text.
enum TidyProvider: String, Codable, CaseIterable, Identifiable {
    case openAI, anthropic

    var id: String { rawValue }
    var title: String { self == .openAI ? "OpenAI" : "Anthropic" }
    var defaultModel: String { self == .openAI ? "gpt-6-luna" : "claude-haiku-5-5" }
    var suggestedModels: [String] {
        self == .openAI ? ["gpt-6-luna"] : ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"]
    }
    var keyPlaceholder: String { self == .openAI ? "sk-…" : "sk-ant-…" }
    var keysPage: URL {
        URL(string: self == .openAI ? "https://platform.openai.com/api-keys" : "https://platform.claude.com/settings/keys")!
    }
    var symbol: String { self == .openAI ? "circle.hexagongrid" : "asterisk" }
}

/// A style chosen for one app, e.g. { bundleID: "com.tinyspeck.slackmacgap", name: "Slack", style: .casual }.
struct AppStyle: Codable, Identifiable, Hashable {
    let bundleID: String
    let name: String
    var style: TidyStyle
    var id: String { bundleID }
}

struct Preferences: Codable, Equatable {
    var whisperModel = "ggml-large-v3-turbo-q5_0.bin"
    var playSounds = true
    var showPill = true
    var keepHistory = true

    var tidyEnabled = false
    var provider = TidyProvider.openAI
    var openAIModel = TidyProvider.openAI.defaultModel
    var anthropicModel = TidyProvider.anthropic.defaultModel
    var defaultStyle = TidyStyle.standard
    var appStyles = Preferences.starterAppStyles
    var britishSpelling = true
    var extraInstructions = ""

    /// Your name in meeting transcripts and notes; your Mac account's first name to start with.
    var yourName = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    /// Give each meeting a title and a summary with the tidy-up's AI provider.
    var meetingNotes = true

    init() {}

    /// Reads saved preferences, keeping the default for anything saved before it existed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        let d = Preferences()
        whisperModel = read(.whisperModel, d.whisperModel)
        playSounds = read(.playSounds, d.playSounds)
        showPill = read(.showPill, d.showPill)
        keepHistory = read(.keepHistory, d.keepHistory)
        tidyEnabled = read(.tidyEnabled, d.tidyEnabled)
        provider = read(.provider, d.provider)
        openAIModel = read(.openAIModel, d.openAIModel)
        anthropicModel = read(.anthropicModel, d.anthropicModel)
        defaultStyle = read(.defaultStyle, d.defaultStyle)
        appStyles = read(.appStyles, d.appStyles)
        britishSpelling = read(.britishSpelling, d.britishSpelling)
        extraInstructions = read(.extraInstructions, d.extraInstructions)
        yourName = read(.yourName, d.yourName)
        meetingNotes = read(.meetingNotes, d.meetingNotes)
    }

    /// Sensible starting styles: chat apps casual, mail formal, terminals and editors untouched.
    static let starterAppStyles: [AppStyle] = [
        AppStyle(bundleID: "com.apple.MobileSMS", name: "Messages", style: .casual),
        AppStyle(bundleID: "net.whatsapp.WhatsApp", name: "WhatsApp", style: .casual),
        AppStyle(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", style: .casual),
        AppStyle(bundleID: "com.apple.mail", name: "Mail", style: .formal),
        AppStyle(bundleID: "com.microsoft.Outlook", name: "Outlook", style: .formal),
        AppStyle(bundleID: "com.apple.Terminal", name: "Terminal", style: .asSpoken),
        AppStyle(bundleID: "com.googlecode.iterm2", name: "iTerm", style: .asSpoken),
        AppStyle(bundleID: "com.mitchellh.ghostty", name: "Ghostty", style: .asSpoken),
        AppStyle(bundleID: "dev.warp.Warp-Stable", name: "Warp", style: .asSpoken),
        AppStyle(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code", style: .asSpoken),
        AppStyle(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor", style: .asSpoken),
        AppStyle(bundleID: "com.apple.dt.Xcode", name: "Xcode", style: .asSpoken),
    ]

    var tidyModel: String {
        get { provider == .openAI ? openAIModel : anthropicModel }
        set { if provider == .openAI { openAIModel = newValue } else { anthropicModel = newValue } }
    }

    /// The style for the app with this bundle ID, or the default style when it has none.
    func style(for bundleID: String?) -> TidyStyle {
        appStyles.first { $0.bundleID == bundleID }?.style ?? defaultStyle
    }
}

/// The one shared copy of Murmur's preferences. Every change is saved straight away.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private static let key = "preferences"

    @Published var prefs: Preferences {
        didSet { if prefs != oldValue { save() } }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Preferences.self, from: data) {
            prefs = saved
        } else {
            var fresh = Preferences()
            // Carry over the Whisper model picked before this window existed.
            if let old = UserDefaults.standard.string(forKey: "model") {
                fresh.whisperModel = old.replacingOccurrences(of: "whisper:", with: "")
            }
            prefs = fresh
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// An installed app's icon, or a generic app icon when it isn't installed.
func appIcon(bundleID: String) -> NSImage {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
        return NSWorkspace.shared.icon(forFile: url.path)
    }
    return NSWorkspace.shared.icon(for: .application)
}

func isInstalled(bundleID: String) -> Bool {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
}
