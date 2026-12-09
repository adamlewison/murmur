// The General page: what the shortcuts do, feedback while you talk, permissions and login.

import AVFoundation
import ServiceManagement
import SwiftUI

struct GeneralPane: View {
    @ObservedObject var settings: AppSettings
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var accessibility = AXIsProcessTrusted()
    @State private var loginError: String?

    private let recheck = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                ShortcutRow(keys: ["Right ⌥"], title: "Hold to talk",
                            detail: "Let go and the text appears wherever your cursor is.")
                ShortcutRow(keys: ["Right ⌥"], title: "Tap to start, tap again to finish",
                            detail: "Hands-free, for longer thoughts. Esc cancels.")
                ShortcutRow(keys: ["⌃", "⌥", "V"], title: "Paste the last one again",
                            detail: "For when the text landed in the wrong place.")
            } header: {
                VStack(alignment: .leading, spacing: 18) {
                    AppHeader().pageHeaderInForm()
                    Text("Shortcuts")
                }
            }

            Section("While you talk") {
                Toggle(isOn: $settings.prefs.showPill) {
                    TitledLabel(title: "Show the listening pill",
                                detail: "A small bar at the bottom of the screen with a live sound meter.")
                }
                Toggle(isOn: $settings.prefs.playSounds) {
                    TitledLabel(title: "Play sounds", detail: "A soft tick when Murmur starts listening.")
                }
                Toggle(isOn: $settings.prefs.keepHistory) {
                    TitledLabel(title: "Keep a history",
                                detail: "Your last 500 dictations, on this Mac only, so nothing is ever lost.")
                }
            }

            Section("Meetings") {
                LabeledContent {
                    TextField("Your name", text: $settings.prefs.yourName, prompt: Text("e.g. Adam"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 180)
                } label: {
                    TitledLabel(title: "Your name", detail: "How you're labelled in transcripts and notes.")
                }
                Toggle(isOn: $settings.prefs.meetingNotes) {
                    TitledLabel(title: "Summarise each meeting",
                                detail: "A clear title and a summary, written by the AI you set up in Tidy-up.")
                }
            }

            Section {
                PermissionRow(title: "Microphone", detail: "To hear you while you hold the key.",
                              granted: microphone, pane: "Privacy_Microphone")
                PermissionRow(title: "Accessibility", detail: "To notice the shortcut and type the text for you.",
                              granted: accessibility, pane: "Privacy_Accessibility")
                HStack(spacing: 12) {
                    Image(systemName: "speaker.wave.2.circle.fill").font(.title3).foregroundStyle(.blue)
                    TitledLabel(title: "System Audio Recording",
                                detail: "To hear the other side of a call. macOS asks the first time you record one.")
                    Spacer()
                    Button("Open…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                    }
                }
            } header: {
                Text("Permissions")
            }

            Section {
                Toggle(isOn: Binding(get: { opensAtLogin }, set: setOpensAtLogin)) {
                    TitledLabel(title: "Open Murmur when you log in", detail: "So it's always in the menu bar, ready.")
                }
                if let loginError {
                    Text(loginError).font(.callout).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .ambientGlow([.gray, .blue, .purple])
        .onReceive(recheck) { _ in
            microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            accessibility = AXIsProcessTrusted()
        }
    }

    private func setOpensAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

private struct ShortcutRow: View {
    let keys: [String]
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { Keycap($0) } }
                .frame(width: 92, alignment: .leading)
            TitledLabel(title: title, detail: detail)
        }
        .padding(.vertical, 2)
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let pane: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)
            TitledLabel(title: title, detail: detail)
            Spacer()
            if granted {
                Text("Allowed").font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Allow…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
                }
            }
        }
    }
}

/// Murmur's own icon, name and version, at the top of General.
struct AppHeader: View {
    var body: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 68, height: 68)
                .shadow(color: .purple.opacity(0.3), radius: 10, y: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text("Murmur").font(.system(size: 30, weight: .bold, design: .rounded))
                Text("Talk instead of typing, in any app, and never take meeting notes again.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
