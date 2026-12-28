<div align="center">

<img src="docs/images/icon.png" width="128" alt="Murmur icon">

# Murmur

### Talk instead of typing. Never take meeting notes again. 🎙️✨

A Mac app for **dictation in any app** and **meeting transcripts with speakers told apart**.
The speech recognition runs **on your Mac**. Your audio never leaves it.

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?style=for-the-badge&logo=apple&logoColor=white)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=for-the-badge&logo=swift&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%2B-8A2BE2?style=for-the-badge)
![Local first](https://img.shields.io/badge/audio-stays%20on%20your%20Mac-2EA44F?style=for-the-badge)
![MIT](https://img.shields.io/badge/license-MIT-FFB000?style=for-the-badge)

<img src="docs/images/home.png" width="760" alt="Murmur's window: every meeting in the sidebar, and a page to start a call, a meeting in the room, or notes to yourself">

</div>

---

## 🌈 What it does

<table>
<tr>
<td width="50%" valign="top">

### 🗣️ Dictate anywhere
Hold **right ⌥**, talk, then let go. Your words are typed wherever your cursor is: Mail, Slack, your editor, anywhere.
Or tap it once to start and again to stop, for longer thoughts.

- ⚡ Whisper runs warm on your Mac's GPU. A sentence comes back in well under a second.
- 📖 **Your vocabulary** makes sure names come out spelled your way.
- 🧹 **Optional AI tidy-up** removes the ums, applies corrections like *"Tuesday, no, Wednesday"*, and writes in the right style for each app.
- 🕰️ **Dictations** keeps everything you've dictated. **⌃⌥V** pastes the last one again.

</td>
<td width="50%" valign="top">

### 👥 Meetings, written down for you
Start a meeting, have it, press Stop. Murmur gives you:

- 📝 **The whole conversation**, with each speaker labelled.
- 🏷️ **A good title** that says what it was actually about.
- ✨ **A short summary**: what mattered, what was agreed, who's doing what.
- ✍️ **Your own notes**: jot things down beside the live transcript, or afterwards. The summary takes them into account.
- 🧩 **Combine meetings**: a meeting that carried on later becomes **one meeting in parts** (Part 1, Part 2…). Each part keeps its own transcript and recording, and you can separate them again.
- 📋 **Copy for Claude**: the summary, your notes and the full transcript as Markdown, ready to paste into Claude Code (⇧⌘C).
- 🔎 **Search every meeting** from the sidebar: titles, summaries, notes and everything said.
- ▶️ **Click any time** in the transcript to hear that moment again. The player shows who was talking when, in each person's colour.

</td>
</tr>
</table>

### Three kinds of meeting, plus your Voice Memos

| | Kind | What Murmur hears |
|---|---|---|
| 💙 | **Call** | Teams, Zoom, Meet, a phone call on your Mac. It records **your microphone and the call's sound** separately, so you're always labelled as you. The echo of the call that your microphone picks up is removed. |
| 💚 | **In the room** | Someone at your desk, or a meeting in the office. One microphone, several people. Murmur **tells the voices apart**. |
| 🧡 | **Just me** | Think out loud and get a clean write-up. |
| 🎧 | **Add a recording** | Drop a **Voice Memo** from your iPhone (or any `.m4a`, `.mp3` or `.wav`) anywhere on the page. It's transcribed as if you'd recorded it in the app. |

<div align="center">

<img src="docs/images/live.png" width="760" alt="A call being recorded, with live waveforms and the transcript appearing as people talk">

*While you record, the transcript appears live. A small bar floats over your call with the time and a Stop button:*

<img src="docs/images/bar.png" width="320" alt="The floating meeting bar">

<img src="docs/images/processing.png" width="760" alt="After Stop: transcribing, telling voices apart, summarising">

<img src="docs/images/meeting.png" width="760" alt="A finished meeting: title, summary, speakers and transcript">

</div>

---

## 🧠 How it works

```mermaid
flowchart LR
    A["🎙️ Your microphone"] --> C["✂️ Cut into utterances"]
    B["🔊 The call's sound<br/>(Core Audio tap)"] --> C
    C --> D["🗣️ Whisper<br/>on your GPU"]
    D --> E["👥 Who spoke when<br/>FluidAudio · Neural Engine"]
    E --> F["🧹 Echo removed,<br/>turns merged"]
    F --> G["✨ Title + summary<br/>(optional AI)"]
    G --> H["📋 Copy for Claude"]

    style A fill:#3B82F6,color:#fff,stroke:none
    style B fill:#A855F7,color:#fff,stroke:none
    style C fill:#F59E0B,color:#fff,stroke:none
    style D fill:#10B981,color:#fff,stroke:none
    style E fill:#EC4899,color:#fff,stroke:none
    style F fill:#06B6D4,color:#fff,stroke:none
    style G fill:#8B5CF6,color:#fff,stroke:none
    style H fill:#EF4444,color:#fff,stroke:none
```

| Piece | What it uses |
|---|---|
| 🗣️ Speech to text | [whisper.cpp](https://github.com/ggml-org/whisper.cpp) (`whisper-server`) with `large-v3-turbo`, kept loaded so it never waits |
| 👥 Telling voices apart | NVIDIA's [Nemotron 3 Diarization](https://huggingface.co/FluidInference/nemotron-3-diarization-coreml), run on your Mac through [FluidAudio](https://github.com/FluidInference/FluidAudio): up to 8 people, about a second per meeting (190 MB model, downloaded once) |
| 🔊 Hearing a call | A macOS Core Audio process tap. No virtual audio driver to install |
| ✨ Titles, summaries, tidy-up | **Optional.** OpenAI or Anthropic, with your own key, kept in the Keychain. **Only text is ever sent, never audio** |
| 🎨 The app | SwiftUI and AppKit, one Swift package, no Xcode project |

---

## 🚀 Set it up

You'll need a Mac with **Apple Silicon** running **macOS 15 or later**, **Xcode** (for its Swift toolchain), and **[Homebrew](https://brew.sh)**.

**1. Get the code and the speech engine** 📦

```sh
git clone https://github.com/adamlewison/murmur.git
cd murmur
brew install whisper-cpp
```

**2. Download a speech model** 🧠 (about 550 MB; you can also do this later from the app's **Speech** page)

```sh
mkdir -p ~/Library/Application\ Support/Murmur
curl -L -o ~/Library/Application\ Support/Murmur/ggml-large-v3-turbo-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
```

**3. Build and install** 🔨

```sh
scripts/make-signing-cert.sh   # once per Mac: a local certificate, so macOS remembers your permissions across updates
./update.sh                    # builds Murmur, installs it to ~/Applications/Murmur.app and opens it
```

**4. Say yes to macOS** ✅

| Permission | Why |
|---|---|
| 🎤 **Microphone** | To hear you |
| ♿ **Accessibility** | To notice the right ⌥ key and type the text for you |
| 🔊 **System Audio Recording** | Only for **calls**, to hear the other side. macOS asks the first time you start one |

**5. (Optional) Add an AI key** 🔑 Open **Tidy-up**, choose OpenAI or Anthropic and paste your key.
That turns on tidied dictation, plus a title and summary for every meeting. Without a key, everything else still works.

> 💡 After you change the code, run `./update.sh` again. It's the same app, so your permissions, settings and history all carry over.
> It won't restart Murmur while a meeting is recording.

---

## ⌨️ Cheat sheet

| Keys | Does |
|---|---|
| **Hold right ⌥** | Talk, let go, and the text appears |
| **Tap right ⌥**, tap again | Hands-free dictation (**Esc** cancels) |
| **⌃⌥V** | Paste the last dictation again |
| **⌘N** · **⇧⌘N** · **⌥⌘N** | New call · meeting in the room · notes to self |
| **⌘O** | Add a recording |
| **⌘↩** | Stop and summarise |
| **⇧⌘C** | Copy a meeting for Claude |
| **⌘F** | Find in a meeting's transcript |
| **⌘1–5** | Switch pages |

Murmur can also be driven by URL, which is handy for Shortcuts, Raycast or Stream Deck:

```sh
open "murmur://meeting/start?kind=call"     # or room, solo
open "murmur://meeting/stop"
open "murmur://meeting/import?kind=room&path=/path/to/memo.m4a"
open "murmur://meeting/open"                # the latest meeting
open "murmur://meeting/process?id=<id>"     # transcribe a meeting again and find the voices
```

## 🤖 Let Claude read your meetings (MCP)

Murmur includes an [MCP](https://modelcontextprotocol.io) server, so Claude can work with your meetings and notes itself:
*"What did we agree about the launch date last week?"*, *"Find every call where pricing came up"*,
*"Add the next steps to my notes on Tuesday's meeting"*, *"Combine this morning's two calls with the agency"*.

**Claude Code** (all your projects):

```sh
claude mcp add murmur --scope user -- ~/Applications/Murmur.app/Contents/MacOS/Murmur --mcp
```

**Claude Desktop**: add this to `~/Library/Application Support/Claude/claude_desktop_config.json`, with your home folder in the path:

```json
{ "mcpServers": { "murmur": { "command": "/Users/you/Applications/Murmur.app/Contents/MacOS/Murmur", "args": ["--mcp"] } } }
```

| Tool | What Claude can do |
|---|---|
| 🔎 `search_meetings` | Find words across every title, summary and transcript, and see the lines that matched, with who said them and when |
| 📅 `list_meetings` | Browse by date range, kind (call, room, notes to self) or words in the title or summary |
| 📖 `get_meeting` | Read one meeting in full: summary, your notes and the whole transcript, part by part (or `latest`) |
| ✍️ `write_notes` | Write or add to your notes on a meeting (or on one part) |
| 🏷️ `rename_meeting` | Give a meeting a better title |
| 🧩 `combine_meetings` | Combine meetings into one with a part for each. Murmur then writes a title and summary of the whole |
| ✂️ `separate_meeting` | Split a combined meeting back into its parts |

Changes appear in the Murmur window straight away. Claude can't touch a meeting while it's being recorded or written up,
and nothing it does deletes a recording: combining only groups meetings, and separating undoes it.

## 🗂️ Where your things live

Everything stays in `~/Library/Application Support/Murmur/`:

```
Murmur/
├── ggml-*.bin            🧠 speech models
├── vocabulary.txt        📖 your words, one per line
├── history.json          🕰️ your last 500 dictations
├── Speaker models/       👥 voice models (downloaded once)
└── Meetings/<id>/
    ├── meeting.json      📝 title, summary, your notes, speakers, transcript (or, if combined, its parts)
    ├── mic.wav           🎙️ your microphone
    └── call.wav          🔊 the call (calls only)
```

If Murmur stops in the middle of a meeting, the recording is kept, and the meeting offers **Finish It**.
The speech server's log is at `~/Library/Logs/Murmur-whisper.log`.

---

## 🤝 Contributing

Contributions are very welcome, from typo fixes to whole new features! 💜

1. 🍴 **Fork** the repo and create a branch: `git checkout -b my-idea`
2. 🔨 **Build and run** with `./update.sh`, and use your change for real for a bit.
   To try something on a copy of your data, point Murmur at another folder: `MURMUR_DATA=/tmp/murmur-test .build/release/Murmur --mcp`
3. ✅ **Check** that dictation and a short meeting still work end to end
4. 📬 **Open a pull request** saying what changed and why, with a screenshot if it's something you can see

A few things that keep Murmur feeling like Murmur:

- 🔒 **Audio stays on the Mac.** Anything that sends audio anywhere won't be merged. Text may go to an AI only when the user has added a key.
- 🧸 **Simple beats clever.** Plain words in the interface ("Telling voices apart", not "Running diarization").
- ✨ **Smooth and a bit delightful.** Animate changes, use the shared pieces in `Design.swift` (`PageHeader`, `surface()`, `CapsuleButtonStyle`, `GlossyIcon`…), and check light and dark mode.
- 🧩 **One file per idea.** Each file starts with a comment saying what it's for. Keep it that way.

**Good first issues** 🌱: a dark-mode pass over the screenshots, more export formats, a meeting search box, Intel Mac support, or translations.

Found a bug? [Open an issue](https://github.com/adamlewison/murmur/issues) with what you did, what you expected, and what happened. Logs and a short recording are extra helpful (leave out anything private).

### 🗺️ Find your way around

| File | What's in it |
|---|---|
| `main.swift` | The app: menu bar icon, hotkey, menus, `murmur://` links |
| `Audio.swift` · `Pill.swift` | Recording dictation and the listening pill |
| `Engines.swift` · `Models.swift` | Running whisper-server and managing speech models |
| `Tidy.swift` · `TidyPane.swift` | AI tidy-up and its settings |
| `MeetingAudio.swift` | Microphone and call capture, utterance cutting, WAV files |
| `MeetingRecorder.swift` | Recording a meeting and turning it into a transcript |
| `SpeakerFinder.swift` | Telling voices apart |
| `NotesWriter.swift` | The title and summary |
| `MeetingsPane.swift` · `MeetingBar.swift` | The meetings screens and the floating bar |
| `MCPServer.swift` | The MCP server Claude uses to read meetings (`Murmur --mcp`) |
| `Design.swift` · `Window.swift` | Shared look and the main window |

---

## 🙏 Thanks

Built on the shoulders of [whisper.cpp](https://github.com/ggml-org/whisper.cpp), [OpenAI Whisper](https://github.com/openai/whisper)
and [FluidAudio](https://github.com/FluidInference/FluidAudio). 🫶

## 📄 License

[MIT](LICENSE). Do lovely things with it. 🌟
