// Murmur: hold right Option, speak, let go, and what you said is typed where your cursor is.
// Whisper (whisper.cpp) turns speech into text on this Mac; an optional AI step tidies it per app.
//
// Meetings: record a call, a conversation or your own thinking aloud, and get a transcript with
// speakers and AI-written notes (Meeting*.swift, SpeakerFinder.swift, NotesWriter.swift).
//
// Test mode, no microphone or permissions needed:
//   Murmur --mcp   (an MCP server so Claude can read your meetings; see MCPServer.swift)
//   Murmur --transcribe clip.wav [--model ggml-large-v3-turbo-q5_0.bin]   (every installed model when --model is left out)
// Links, for Shortcuts, Raycast or testing (open "murmur://…"):
//   murmur://meeting/start?kind=call|room|solo   murmur://meeting/stop   murmur://meetings
//   murmur://meeting/open[?id=<uuid>]   murmur://meeting/summarise[?id=<uuid>]   (the latest meeting when no id)
//   murmur://meeting/import?kind=room|solo&path=/path/to/recording.m4a

import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine

private let rightOptionKeyCode: UInt16 = 61
private let rightOptionDeviceMask: UInt = 0x40 // NX_DEVICERALTKEYMASK: right Option alone, not left
private let escapeKeyCode: UInt16 = 53
private let tapSeconds: TimeInterval = 0.35 // a press shorter than this is a tap: stay listening until the next one

@MainActor
final class App: NSObject, NSApplicationDelegate {
    enum State { case idle, recording, transcribing }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let recorder = Recorder()
    private let settings = AppSettings.shared
    private let history = History.shared
    private lazy var pill = Pill()
    private let meetings = MeetingRecorder.shared
    private lazy var meetingBar = MeetingBar(
        stop: { [weak self] in self?.meetings.stop() },
        open: { id in
            MeetingStore.shared.open = id // nil: the one being recorded
            MurmurWindow.shared.show(.meetings)
        }
    )
    private var engine: Engine?
    private var engineModel: WhisperModel?
    private var state = State.idle { didSet { render() } }
    private var loading = false { didSet { render() } } // while the model loads
    private var problem: String? { didSet { render() } }
    private var lastText: String?
    private var lastTiming: String?
    private var handsFree = false // listening after a tap, until the next tap
    private var pressedAt = Date()
    private var pasteLastShortcut: GlobalShortcut?
    private var watching: Set<AnyCancellable> = []
    private let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)

    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        createVocabularyIfMissing()
        lastText = history.items.first?.text
        recorder.onLevel = { [weak self] level in self?.pill.level(level) }
        pasteLastShortcut = GlobalShortcut(key: kVK_ANSI_V, modifiers: controlKey | optionKey) { [weak self] in
            self?.pasteLast()
        }
        WhisperEngine.stopLeftovers()

        // Load the chosen Whisper model now, and again whenever it's changed or a model is downloaded.
        settings.$prefs.map(\.whisperModel).removeDuplicates()
            .combineLatest(ModelLibrary.shared.$installed)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.loadModelIfChanged() } }
            .store(in: &watching)
        meetings.engine = { [weak self] in self?.engine }
        meetings.$live.sink { [weak self] live in
            guard let self else { return }
            if let live {
                meetingBar.recording(live)
            } else if MeetingStore.shared.meetings.first?.isWorking == true {
                meetingBar.working("Summarising your meeting…")
            }
            DispatchQueue.main.async { self.render() }
        }
        .store(in: &watching)
        meetings.onFinished = { [weak self] meeting in
            guard let self else { return }
            meetingBar.ready(meeting)
            if settings.prefs.playSounds { NSSound(named: "Glass")?.play() }
        }

        settings.$prefs.sink { [weak self] prefs in
            self?.pill.enabled = prefs.showPill
            DispatchQueue.main.async { self?.render() } // after the change has landed
        }
        .store(in: &watching)

        // Asked to stop (`pkill Murmur`, a restart, logging out): quit properly, so a meeting being
        // recorded is saved, not cut off.
        signal(SIGTERM, SIG_IGN)
        terminationSignal.setEventHandler { NSApp.terminate(nil) }
        terminationSignal.resume()

        buildMainMenu()
        // Claude changed a meeting through `Murmur --mcp`: show it, and write a summary if it asked for one.
        DistributedNotificationCenter.default().addObserver(forName: MeetingFiles.changed, object: nil, queue: .main) { note in
            let summarise = (note.object as? String).flatMap(UUID.init(uuidString:))
            MainActor.assumeIsolated {
                MeetingStore.shared.reload()
                if let summarise { Task { await MeetingRecorder.shared.rewriteNotes(summarise) } }
            }
        }
        // Opened by you: show the window. Started at login, or restarted by update.sh: stay out of the way.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if !atLogin, !CommandLine.arguments.contains("--quiet") { MurmurWindow.shared.show(.meetings) }

        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        watchHotkeyOnceTrusted()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if meetings.live != nil { meetings.stopForQuit() }
        engine?.unload()
    }

    /// murmur:// links: start, stop, import or re-run a meeting, or open the Meetings page.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme == "murmur" {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let value = { (name: String) in query.first { $0.name == name }?.value }
            let kind = value("kind").flatMap(MeetingKind.init(rawValue:)) ?? .call
            switch (url.host ?? "") + url.path {
            case "meeting/start": startMeeting(kind)
            case "meeting/stop": meetings.stop()
            case "meeting/summarise":
                if let id = value("id").flatMap(UUID.init(uuidString:)) ?? MeetingStore.shared.meetings.first?.id {
                    Task { await meetings.rewriteNotes(id) }
                }
            case "meeting/process": // transcribe again from the recording, find the voices, summarise
                if let id = value("id").flatMap(UUID.init(uuidString:)) {
                    Task { await meetings.process(id) }
                }
            case "meeting/open":
                MeetingStore.shared.open = value("id").flatMap(UUID.init(uuidString:)) ?? MeetingStore.shared.meetings.first?.id
                MurmurWindow.shared.show(.meetings)
            case "meeting/import":
                guard let path = value("path") else { continue }
                Task {
                    do {
                        let id = try await meetings.importRecording(URL(fileURLWithPath: path), kind: kind == .call ? .room : kind)
                        MeetingStore.shared.open = id
                        MurmurWindow.shared.show(.meetings)
                    } catch {
                        pill.say("Couldn't read that recording")
                    }
                }
            default: MurmurWindow.shared.show(.meetings)
            }
        }
    }

    /// Opening Murmur again while it's running (Spotlight, Finder, `open -a Murmur`) shows its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MurmurWindow.shared.show()
        return false
    }

    // MARK: Speech model

    /// Starts whisper-server with the chosen model, or the first installed one if that's missing.
    private func loadModelIfChanged() {
        let library = ModelLibrary.shared
        let wanted = settings.prefs.whisperModel
        let file = library.installed.contains(wanted) ? wanted : library.all.first { library.installed.contains($0.file) }?.file
        guard let file else {
            engine?.unload()
            engine = nil
            engineModel = nil
            problem = "No speech model yet. Open Murmur › Speech to download one."
            return
        }
        guard file != engineModel?.file else { return }
        engine?.unload()
        let model = WhisperModel.named(file)
        let engine = WhisperEngine(model: model.url)
        self.engine = engine
        engineModel = model
        problem = nil
        loading = true
        Task {
            do {
                try await engine.prepare()
            } catch {
                if self.engine === engine { problem = "Couldn't load \(model.title): \(error.localizedDescription)" }
            }
            if self.engine === engine { loading = false }
        }
    }

    // MARK: Hotkey

    /// Hotkey events and pasting both need Accessibility. Until it's granted, check every second.
    private func watchHotkeyOnceTrusted() {
        if AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) {
            installMonitors()
            return
        }
        problem = "Allow Murmur in Settings › Privacy › Accessibility"
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard AXIsProcessTrusted(), let self else { return }
                timer.invalidate()
                self.problem = nil
                self.installMonitors()
            }
        }
    }

    private func installMonitors() {
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
        }
        NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
            MainActor.assumeIsolated { self?.handle(e) }
            return e
        }
    }

    /// Right ⌥ works two ways. Hold it: listens until you let go. Tap it: listens until you tap again.
    /// Another key while ⌥ is held means it was a shortcut, so that recording is dropped; while
    /// listening hands-free, only Esc drops it.
    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged where event.keyCode == rightOptionKeyCode:
            let isDown = event.modifierFlags.rawValue & rightOptionDeviceMask != 0
            switch (isDown, state, handsFree) {
            case (true, .idle, _):
                pressedAt = Date()
                begin()
            case (true, .recording, true):
                finish()
            case (false, .recording, false):
                if Date().timeIntervalSince(pressedAt) < tapSeconds {
                    handsFree = true
                    pill.listening(handsFree: true)
                    render()
                } else {
                    finish()
                }
            default:
                break
            }
        case .keyDown where state == .recording && (!handsFree || event.keyCode == escapeKeyCode):
            cancelRecording()
        default:
            break
        }
    }

    private func cancelRecording() {
        _ = recorder.stop()
        handsFree = false
        pill.hide()
        state = .idle
    }

    // MARK: Dictation

    private func begin() {
        guard engine != nil else {
            NSSound.beep()
            MurmurWindow.shared.show(.speech)
            return
        }
        do {
            try recorder.start()
            state = .recording
            pill.listening(handsFree: false)
            if settings.prefs.playSounds { NSSound(named: "Tink")?.play() }
        } catch {
            problem = MurmurError.microphone.errorDescription
            pill.say("Couldn't use the microphone")
        }
    }

    /// Stops listening, then: Whisper → AI tidy-up in this app's style (if on) → history → paste.
    /// If the tidy-up fails for any reason, Whisper's words are pasted as they are.
    private func finish() {
        handsFree = false
        guard let audio = recorder.stop(), let engine, let model = engineModel else {
            pill.hide() // too short or silent: nothing to do
            state = .idle
            return
        }
        state = .transcribing
        pill.transcribing()
        let target = NSWorkspace.shared.frontmostApplication
        Task {
            defer { state = .idle }
            do {
                let started = Date()
                let vocabulary = readVocabulary()
                let raw = cleanTranscript(try await engine.transcribe(audio, vocabulary: vocabulary))
                var timing = String(format: "Last took %.1f s · %@", Date().timeIntervalSince(started), model.title)
                problem = nil
                guard !raw.isEmpty else { pill.say("Didn't catch that"); return }

                var dictation = Dictation(text: raw, date: Date(), app: target?.localizedName)
                let prefs = settings.prefs
                let style = prefs.style(for: target?.bundleIdentifier)
                var tidyFailed = false
                if prefs.tidyEnabled, style != .asSpoken {
                    pill.tidying()
                    let tidyStarted = Date()
                    do {
                        let tidied = try await Tidier.tidy(raw, style: style, prefs: prefs, vocabulary: vocabulary)
                        dictation = Dictation(text: tidied, raw: raw, tidiedWith: prefs.tidyModel, date: Date(), app: target?.localizedName)
                        timing += String(format: " + %.1f s tidy-up", Date().timeIntervalSince(tidyStarted))
                    } catch {
                        tidyFailed = true
                        problem = "Tidy-up failed: \(error.localizedDescription)"
                    }
                }
                lastTiming = timing
                if tidyFailed { pill.say("Pasted as spoken: the tidy-up failed") } else { pill.hide() }
                lastText = dictation.text
                if prefs.keepHistory { history.add(dictation) }
                Paster.insert(dictation.text)
            } catch {
                problem = "Transcription failed: \(error.localizedDescription)"
                pill.say("Couldn't transcribe. See the menu.")
                if settings.prefs.playSounds { NSSound(named: "Basso")?.play() }
            }
        }
    }

    /// Pastes the last dictation again into whatever app is in front (⌃⌥V, or from the menu).
    @objc private func pasteLast() {
        if state == .recording { cancelRecording() } // ⌃⌥V's own ⌥ press started one
        guard let lastText else { NSSound.beep(); return }
        Paster.insert(lastText)
    }

    // MARK: Menu bar

    private func render() {
        let (symbol, tint): (String, NSColor?) = switch state {
        case .recording: ("mic.fill", .systemRed)
        case .idle where meetings.live != nil: ("record.circle.fill", .systemRed)
        case .transcribing: ("ellipsis.circle", nil)
        case .idle where problem != nil: ("exclamationmark.triangle", nil)
        case .idle where loading: ("hourglass", nil)
        case .idle: ("waveform", nil)
        }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Murmur")
        statusItem.button?.contentTintColor = tint

        let menu = NSMenu()
        menu.addItem(withTitle: headline(), action: nil, keyEquivalent: "")
        if let lastTiming { menu.addItem(withTitle: lastTiming, action: nil, keyEquivalent: "") }
        menu.addItem(.separator())

        if let live = meetings.live {
            menu.addItem(item("Stop Meeting and Write Notes", #selector(stopMeeting)))
            menu.addItem(item("Show “\(live.title)”", #selector(showMeetings)))
        } else {
            let start = NSMenuItem(title: "New Meeting", action: nil, keyEquivalent: "")
            let kinds = NSMenu()
            for kind in MeetingKind.allCases {
                let entry = item(kind.title, #selector(startMeetingFromMenu(_:)))
                entry.representedObject = kind.rawValue
                entry.image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)
                kinds.addItem(entry)
            }
            kinds.addItem(.separator())
            kinds.addItem(item("Add a Recording…", #selector(addRecording)))
            start.submenu = kinds
            menu.addItem(start)
        }
        menu.addItem(item("Meetings…", #selector(showMeetings)))
        menu.addItem(.separator())

        let tidy = item("Tidy up with AI", #selector(toggleTidy))
        tidy.state = settings.prefs.tidyEnabled ? .on : .off
        menu.addItem(tidy)
        let pasteLast = item("Paste last again", #selector(pasteLast))
        pasteLast.keyEquivalent = "v"
        pasteLast.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(pasteLast)
        menu.addItem(item("Dictations…", #selector(showHistory)))
        let settingsItem = item("Settings…", #selector(showSettings))
        settingsItem.keyEquivalent = ","
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(item("Quit Murmur", #selector(NSApplication.terminate(_:)), target: NSApp))
        statusItem.menu = menu
    }

    private func headline() -> String {
        if let problem { return problem }
        if loading, let engineModel { return "Loading \(engineModel.title)…" }
        if state == .recording, handsFree { return "Listening — tap right ⌥ to finish, Esc to cancel" }
        return "Hold right ⌥ to talk, or tap it to start and stop"
    }

    private func item(_ title: String, _ action: Selector, target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target ?? self
        return item
    }

    @objc private func toggleTidy() { settings.prefs.tidyEnabled.toggle() }

    // MARK: Main menu (the app's menus at the top of the screen when its window is in front)

    private func buildMainMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func entry(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                   target: AnyObject? = nil, tag: String? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            item.representedObject = tag
            return item
        }
        let me = self as AnyObject

        _ = menu("Murmur", [
            entry("About Murmur", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp),
            .separator(),
            entry("Settings…", #selector(showSettings), ",", target: me),
            .separator(),
            entry("Hide Murmur", #selector(NSApplication.hide(_:)), "h", target: NSApp),
            entry("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp),
            entry("Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp),
            .separator(),
            entry("Quit Murmur", #selector(NSApplication.terminate(_:)), "q", target: NSApp),
        ])
        _ = menu("File", [
            entry("New Call", #selector(startMeetingFromMenu(_:)), "n", target: me, tag: MeetingKind.call.rawValue),
            entry("New Meeting in the Room", #selector(startMeetingFromMenu(_:)), "n", [.command, .shift], target: me, tag: MeetingKind.room.rawValue),
            entry("New Notes to Self", #selector(startMeetingFromMenu(_:)), "n", [.command, .option], target: me, tag: MeetingKind.solo.rawValue),
            .separator(),
            entry("Add a Recording…", #selector(addRecording), "o", target: me),
            .separator(),
            entry("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = menu("Edit", [
            entry("Undo", Selector(("undo:")), "z"),
            entry("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            entry("Cut", #selector(NSText.cut(_:)), "x"),
            entry("Copy", #selector(NSText.copy(_:)), "c"),
            entry("Paste", #selector(NSText.paste(_:)), "v"),
            entry("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        _ = menu("View", Pane.allCases.enumerated().map { index, pane in
            entry(pane.title, #selector(showPane(_:)), "\(index + 1)", target: me, tag: pane.rawValue)
        })
        let window = menu("Window", [
            entry("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            entry("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            entry("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), target: NSApp),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    @objc private func showPane(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let pane = Pane(rawValue: raw) { MurmurWindow.shared.show(pane) }
    }

    @objc private func addRecording() {
        MurmurWindow.shared.show(.meetings)
        MeetingStore.shared.importRequested = true
    }
    @objc private func showMeetings() {
        if meetings.live != nil { MeetingStore.shared.open = nil } // “Show” the one being recorded
        MurmurWindow.shared.show(.meetings)
    }
    @objc private func stopMeeting() { meetings.stop() }
    @objc private func startMeetingFromMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let kind = MeetingKind(rawValue: raw) { startMeeting(kind) }
    }

    private func startMeeting(_ kind: MeetingKind) {
        do {
            try meetings.start(kind)
            MeetingStore.shared.open = nil
            if settings.prefs.playSounds { NSSound(named: "Tink")?.play() }
        } catch {
            pill.say(error.localizedDescription)
            MurmurWindow.shared.show(.meetings)
        }
    }
    @objc private func showHistory() { MurmurWindow.shared.show(.history) }
    @objc private func showSettings() { MurmurWindow.shared.show(.general) }
}

/// Test mode: transcribes one file with each installed model (or the one named), twice, and prints
/// "<model file>  load <s>  run1 <s>  run2 <s>  <text>". Run 1 includes any first-use warm-up.
@MainActor
func runTranscribeTest(file: URL, modelFile: String?) async {
    WhisperEngine.stopLeftovers()
    let library = ModelLibrary.shared
    for model in library.all where library.installed.contains(model.file) && (modelFile == nil || model.file == modelFile) {
        let engine = WhisperEngine(model: model.url)
        do {
            var started = Date()
            try await engine.prepare()
            var line = String(format: "%@\tload %.1fs", model.file, Date().timeIntervalSince(started))
            var text = ""
            for run in 1...2 {
                started = Date()
                text = cleanTranscript(try await engine.transcribe(file, vocabulary: readVocabulary()))
                line += String(format: "\trun%d %.2fs", run, Date().timeIntervalSince(started))
            }
            print("\(line)\t\(text)")
        } catch {
            print("\(model.file)\tfailed: \(error.localizedDescription)")
        }
        engine.unload()
    }
}

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    if args.contains("--mcp") { MCPServer.run() } // Claude reading your meetings: see MCPServer.swift
    if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {
        let model = args.firstIndex(of: "--model").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        Task {
            await runTranscribeTest(file: URL(fileURLWithPath: args[i + 1]), modelFile: model)
            exit(0)
        }
        RunLoop.main.run()
    }

    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.regular) // in the Dock, with a menu bar, as well as the menu bar icon
    app.run()
}
