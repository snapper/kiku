# kiku

A native macOS app that transcribes audio and video files, works out **who said what**, and lets you
**chat with your recordings**, one at a time, a folder at a time, or across your whole library.
Everything runs on your Mac. No audio, transcript or question ever leaves it.

Your transcripts are also available outside the app:

- **Markdown copies:** a live copy of every transcript, mirroring your folders.
- **Local MCP server:** Claude Desktop, Claude Code or any other MCP client on your Mac can search and read your recordings.

| Step | What runs | Where |
|---|---|---|
| Speech-to-text with word timings | NVIDIA Parakeet Ultra (default, most accurate) or Phonon-2 (fast English) via [FluidAudio](https://github.com/FluidInference/FluidAudio) | Core ML on the Neural Engine |
| Custom vocabulary | CTC keyword spotting + rescoring (Parakeet CTC 110M) | Core ML |
| Speaker diarization | pyannote Community-1 (segmentation + WeSpeaker embeddings + VBx clustering) via FluidAudio | Core ML on the Neural Engine |
| Word ↔ speaker alignment | `SpeakerAligner.swift` | Swift |
| Chat | Apple Foundation Models (the Apple Intelligence on-device LLM) + on-device retrieval (NaturalLanguage embeddings) | On-device |

## Features

- Drag and drop audio or video files onto the window or the Dock icon (WAV, MP3, M4A, FLAC, AIFF, CAF, MP4, MOV…). Files are queued and processed one after another.
- Speakers are detected automatically. You can also set an exact speaker count, or tune how readily voices are separated.
- Transcript lines are colour-coded by speaker, with a talk-time bar and a percentage for each speaker.
- Fix diarization mistakes quickly:
  - Click a speaker to rename them ("Speaker 1" → "Jason").
  - Right-click a speaker and choose **Merge Into** when one person was split in two.
  - Right-click any line and choose **Change Speaker**. Use **+** to add a new speaker.
- **Watch folder:** turn it on in Settings → Watch folder (default `~/Documents/kiku Inbox`). While kiku is open, audio and video files saved there are transcribed automatically and moved into its `Transcribed` subfolder, which transcripts play from. Files still being written are left until their size stops changing. Point Audio Hijack's output there, or save Plaud downloads there, and choose which kiku folder new recordings are filed into.
- **Streaming-safe mode** (Settings, on by default): while a microphone or camera is in use, the GPU is busy, or the Mac is hot or in Low Power Mode, kiku holds watch-folder transcription and background chat notes, then catches up afterwards. Transcription runs at a lower priority, and speech recognition and speaker separation stay on the CPU and Neural Engine so the GPU is left to OBS and other live video apps. Files you add yourself, chat and AI coaching still run when you ask.
- Rename a recording: double-click its title, right-click it in the sidebar, or use Share → Rename Recording….
- Click any timestamp to play the original audio from that point. Search across the transcript.
- Export to TXT, Markdown (with a speaker stats table), SRT, WebVTT (with speaker voice tags) or JSON (word-level timings).
- **Folders:**
  - Create, rename and delete folders. Deleting a folder keeps its recordings, which move to Unfiled.
  - Drag recordings between folders in the sidebar, or use **Move to** from the right-click menu or the toolbar.
  - Files you add while a folder (or a recording in it) is selected go into that folder.
- **Chat at three levels:**
  - one recording, in a side panel;
  - a folder, which chats across every recording in it;
  - **Ask All Recordings**, in the sidebar.

  Answers cite recording titles and timestamps. Chats and transcripts are saved in `~/Library/Application Support/kiku`.
- **Accessible:**
  - Full VoiceOver support: labelled controls, a "Play from here" action on each transcript line, spoken talk-time stats, and an announcement when a chat answer arrives.
  - Live Markdown copies of every transcript (see below).
  - **Copy Transcript** in the toolbar.

### How chat fits a long meeting into a small on-device model

Apple's on-device model has a context window of about 4K tokens, so `ChatEngine` never sends a long transcript in full:

1. **Short material** (one short recording) is sent verbatim.
2. **Specific questions** ("what did Sam say about pricing?") retrieve the most relevant passages. Passages are ranked with a hybrid score: IDF keyword overlap plus NaturalLanguage sentence-embedding similarity. Speaker names and timestamps are kept on every line.
3. **Broad questions** ("summarize", "action items", "what did we decide") use map-reduce:
   - The model writes notes for each section of the transcript.
   - If needed, it condenses those notes further.
   - It answers from the notes.
   - The notes are cached with the transcript, so later broad questions are quick. Renaming or merging speakers clears the cache.
   - kiku writes these notes in the background after transcribing (and when you open an older recording), so even the first broad question is quick. It pauses while you chat. Turn it off in Settings → Chat.

Answers appear as they're written, and use greedy decoding, so the same question over the same material gives the same answer.

## Trends across a folder

Open a folder and switch to **Trends** to see how things are changing across its recordings, in the order they were recorded.

**You, session by session:** one small chart per measure, with the target band for the folder's main session type shaded in:

| Measure | Better is |
|---|---|
| Talk share | lower (against the session type's target) |
| Pace | inside the target range |
| Questions per 10 minutes | higher |
| Longest stretch talking | shorter |
| Filler words per 100 | fewer |
| Times you cut in | fewer |
| Tone | more positive |

- Each chart has a verdict: improving, getting worse, or steady. It compares your later sessions with your earlier ones and ignores changes too small to matter.
- Hover a point for that session's title, date and value; click it to open the recording.

**Participation:** a table of each person's share of talk time in every recording. People are followed by voice where kiku recognises them (see Voice signatures), otherwise by name. kiku flags anyone who has gone noticeably quieter, or started speaking up more, in the last couple of sessions.

**Highlights** summarise what's improving, what's slipping, and anyone going quiet. **Export Trends Report (.md)** saves it all as Markdown, and the MCP tool `get_trends` gives Claude Desktop or Claude Code the same report.

**Recording dates:** kiku uses the date a session was *recorded*, not when it was transcribed:
1. A date in the filename, if there is one. Plaud and Audio Hijack usually add one, e.g. `2026-11-03 10_15_23.mp3`.
2. Otherwise, the earlier of the audio file's created and modified dates.

Older transcripts get their recording date filled in automatically on first launch.

## Voice signatures (People)

kiku can recognise people by their voice across recordings.

**How it learns:** when you name a speaker, kiku saves that speaker's voiceprint under that person in **People** (in the sidebar). FluidAudio builds the voiceprint from clean speech only, leaving out crosstalk and short interjections.

**How it recognises:** in new recordings, unnamed speakers are compared with everyone in People by cosine distance between voiceprints:

| Match | What kiku does |
|---|---|
| Under 0.45, clearly closer than anyone else | Names the speaker automatically and shows a waveform icon on the speaker chip |
| Under 0.60 | Suggests a name with a "?" and a dashed outline. Click the chip to answer *Is it?* Yes / No |
| Further away | Leaves the speaker unnamed |

**Corrections:** renaming a wrongly matched speaker moves the voiceprint to the right person, and confirming a match adds another sample. Matching improves as you use it.

**You:** "This is me" marks your voice as yours, so Insights finds you in future recordings even if your name isn't set.

**Older recordings:** recordings made before 0.7 have no voiceprints. Use **Share → Re-transcribe** once, and everyone you'd already named in that recording is learned.

**Managing people:** under **People** you can rename someone everywhere at once, mark yourself, open their recordings, or **Forget Voice**. Forgetting deletes their voiceprints, including the copies stored with transcripts. Names in transcripts stay.

**Privacy:** voiceprints are biometric data.
- They live only in `~/Library/Application Support/kiku`. They never appear in exports, Markdown copies or MCP responses.
- Automatic recognition can be turned off in Settings.
- Only name people who are happy to be recognised. For sessions with students or clients, get their consent first.

## Insights and coaching

Every recording has an **Insights** tab next to the transcript (use the switch in the toolbar). Everything is computed on your Mac.

- **At a glance:** duration, share of time spent talking, how evenly talk time was shared (0–100), questions, interruptions and speaker changes per minute.
- **Coaching:** what went well, what to work on, and what's worth noting. Points cite timestamps you can click to hear the moment. The coaching is rule-based, judged against the session type's benchmarks:

  | Session type | Who's coached | Main benchmarks |
  |---|---|---|
  | General | everyone, lightly | pace 120–170 wpm, monologues under 3 min |
  | Presentation / talk | the presenter (you, or whoever spoke most) | pace 120–160 wpm, filler words, hedging |
  | Workshop / teaching | you as facilitator | your talk share under 40%, 3+ questions per 10 min, check in every 2 min, even participation |
  | Coaching / 1:1 | you as coach | your talk share under 35%, 4+ questions per 10 min, monologues under 90 s |
  | Client / sales call | you | your talk share under 45%, 2+ questions per 10 min |
  | Team meeting | the group | balance, quiet voices, interruptions |

- **Charts:** talk time by speaker, a timeline of who spoke when (hover to see who was speaking, click to play from that point), and tone over time.
- **Hot topics:** the phrases that came up most, weighted towards ones that are distinctive for this session compared with your other recordings. Click a topic to find it in the transcript. Right-click (or use the ⋯ button) to **hide** it in this recording or everywhere, or **rename** how it's shown (say, a client's name as “Client A”). Manage hidden and renamed topics in Settings → Hot topics. This only changes hot topics, in the app, exported insights and the MCP server; the words still appear in the transcript, chat and AI debrief.

- **Demo copies:** list word replacements in Settings → Demo copies (e.g. `Rowan = Casey`), then use Share → Make Demo Copy (or right-click a recording in the sidebar). kiku duplicates the recording with the words replaced in the title, speaker names, transcript, topics, chat and exports. The original is untouched, and the audio still says the original words. Delete the copy when you're done.
- **Speaker table:** share, turns, longest turn, pace, questions, filler words, interruptions and tone for each speaker.

**AI coaching (Apple Intelligence, on-device):** on macOS 26 or later with Apple Intelligence turned on, two more things are available. Both are cached with the recording and flagged *out of date* if you later change speakers or the session type.

- **AI debrief:** click **Write My Debrief** at the top of Insights for:
  - a short personal summary of how the session went;
  - two or three things that went well;
  - two or three things to work on, each with an example of what to say instead;
  - one thing to try next time.

  How it stays grounded:
  - The model only sees the metrics, the observations above, and short transcript excerpts around the key moments, kept within its small context window.
  - It fills in a fixed structure (Apple's guided generation), so its answers arrive already organised.
  - Any quote it gives is checked against the transcript, and dropped if it isn't really there.
  - Timestamps are clickable.
- **Mood by section:** under the tone chart, **Label Moods with AI** reads each part of the session and labels it *enthusiasm*, *agreement*, *neutral*, *confusion*, *concern* or *frustration*, with a one-line reason. Each label shows an icon and text, so meaning never depends on colour alone.

The Insights report, and the MCP `get_insights` tool, include the debrief and moods once they've been generated.

**Setting it up:**
- **Session type:** set a default per folder in the folder view, and override it for a single recording from the menu in its header.
- **This is me:** click your speaker and turn on **This is me**. Or set **Settings → You → Your name**, and kiku recognises you as the speaker with that name.

**Limitations:**
- Counts come from the transcript, and Parakeet sometimes drops "um"/"uh", so filler counts are a lower bound.
- An interruption means someone starting within 0.3 s of another speaker who hadn't finished their sentence.
- Tone is Apple's on-device sentiment score of the wording. It's a rough signal, not a reading of how people felt.

Use **Share → Export Insights Report (.md)** to save the whole analysis as Markdown.

## Accessible transcripts (Markdown copies)

By default kiku keeps a plain-text copy of every transcript in `~/Documents/kiku`. You can change the location, or turn this off, in Settings.

```
~/Documents/kiku/
  Client ACME/
    Kickoff.md
    Pricing review.md
  Weekly standup 2026-11-03.md        <- unfiled
```

- Each file starts with YAML front matter (title, id, date, duration, folder, speakers, source file), followed by a speaker stats table and the transcript.
- The copies stay in sync with renames, speaker edits, folder moves and deletions.
- Only files the app wrote itself, which it tracks in a hidden manifest, are ever changed or deleted. Your own notes in that folder are safe.
- Because they are plain files, Spotlight, Obsidian, grep and backup tools can all read them.

## Local MCP server

The app bundle includes `kiku-mcp`, a **read-only** Model Context Protocol server that runs over stdio:

- It reads the same library the app writes, fresh on every call.
- It makes no network connections.
- It only runs when an MCP client launches it.
- It does the same job as a cloud connector such as Plaud's, but entirely on your Mac.

| Tool | What it does |
|---|---|
| `list_folders` | Folders, with recording counts and total duration |
| `list_recordings` | Recordings (newest first), filterable by folder or by a title/speaker substring |
| `search_transcripts` | The most relevant speaker-attributed passages for a question or topic, in one folder or across all recordings |
| `get_transcript` | Full `[m:ss] Speaker: text` transcript of one recording. Supports a time window and pagination for long recordings |
| `get_insights` | Session analytics and coaching for one recording, as described in *Insights and coaching* |
| `get_trends` | How you and each participant changed across a folder's recordings (see *Trends across a folder*) |
| `get_recording_info` | Date, duration, folder, source file, talk time per speaker, plus any summary already generated in the app |

**Setup:** open **Settings → MCP server** in the app, which has copy buttons for both of these.

For **Claude Desktop**, add this to `~/Library/Application Support/Claude/claude_desktop_config.json`, then restart Claude Desktop:

```json
{
  "mcpServers": {
    "kiku": {
      "command": "/Applications/kiku.app/Contents/MacOS/kiku-mcp"
    }
  }
}
```

For **Claude Code**:

```bash
claude mcp add kiku -- /Applications/kiku.app/Contents/MacOS/kiku-mcp
```

To check the server outside any client, run `scripts/mcp-smoke-test.sh`. It sends `initialize`, `tools/list` and a couple of tool calls, then prints the responses. To point the app and the server at a different library, set `KIKU_LIBRARY`.

> When Claude Desktop or Claude Code answers through MCP, the excerpts it fetches are sent to Claude in the cloud, the same as any other connector. For a fully offline experience, use the in-app chat.

## Upgrading from SpeakerScribe

kiku was called SpeakerScribe before version 0.5. The first time kiku launches, it moves your data across once:

- **Transcripts, folders and chats:** `~/Library/Application Support/SpeakerScribe` → `~/Library/Application Support/kiku`.
- **Markdown copies:** `~/Documents/SpeakerScribe` → `~/Documents/kiku`, but only if you kept the default location. A folder you chose yourself stays where it is.
- **Settings**, including your custom vocabulary.

Nothing is merged or overwritten: if kiku already has data, the old copy is left untouched.

**After upgrading:**
- Delete the old `SpeakerScribe.app`.
- The MCP server is now `kiku-mcp` and its config name is `kiku`. Update Claude Desktop or Claude Code using the copy buttons in **Settings → MCP server**.

## Requirements

- An Apple silicon Mac.
- macOS 14 or later for transcription and diarization.
- macOS 26 (Tahoe) or later with Apple Intelligence turned on for chat. On older systems the app still works, and the chat panel explains why it's unavailable.
- Xcode 26 to build with chat support. Older Xcode versions still build the app, with chat compiled out.
- About 1 GB of disk space for models. They download once from Hugging Face on first run, then work offline.

## Build & run

```bash
git clone https://github.com/snapper/kiku.git && cd kiku
./build-app.sh --install  # builds, installs to /Applications/kiku.app and launches it
```

To run the unit tests (alignment, editing, export, Markdown mirror, MCP tools), use `swift test`.

You can also run `open Package.swift` to work in Xcode, then press ⌘R. For quick iteration from the terminal, use `swift run -c release`. Use release builds when you process real files, because debug builds of the ML pipeline are much slower.

The first transcription takes longer because the models download and compile. After that, an hour of audio typically takes well under a minute on an M-series Mac.

## Project layout

```
Sources/
  KikuCore/     Shared, ML-free, unit-tested
    Transcript.swift       Transcript / Speaker / Utterance / Folder / ChatMessage types
    Transcript+Editing     rename / merge / reassign speakers
    SpeakerAligner         words + diarization spans -> speaker turns
    Retriever              hybrid keyword + embedding passage search
    Exporter               TXT / Markdown (front matter) / SRT / VTT / JSON
    MarkdownMirror         live .md copies with a manifest
    Library, LibraryTools  on-disk library + the queries behind the MCP tools
  Kiku/          The app
    App/                   entry point, AppModel (job queue, settings), AudioPlayer
    Pipeline/              AudioLoader, TranscriptionEngine (FluidAudio ASR + diarization)
    Chat/                  ChatEngine (context strategy + Apple Foundation Models)
    Models/                TranscriptStore (persistence, folders, mirror sync)
    Views/                 sidebar with folders, transcript, folder view, chat, settings
  kiku-mcp/      stdio MCP server (JSON-RPC), uses KikuCore
Tests/KikuCoreTests/
```

**App icon.** The master is `Resources/Icon/kiku-icon.svg`, direction A3 "Voices bloom": twelve folded-paper petals in the tincrane colours on a white tile (matching noren), one colour group per speaker.
- `build-app.sh` compiles the PNGs in `Resources/AppIcon.iconset` into the app's `.icns`.
- After editing the SVG, regenerate the PNGs with `node scripts/render-icon.mjs`. This needs Playwright.

## Custom vocabulary

Most mistakes in meeting transcripts are names, companies and jargon. There are three sources of vocabulary:

- **Global terms** in Settings.
- **Per-folder terms**: open a folder and click **Vocabulary…**. Use this for client names, products and codenames.
- **Speaker names** you have set anywhere in your library. This is on by default.

Use one term per line. You can list common mishearings after `=`:

```
Tincrane = tin crane, tin-crane
Kubernetes
```

**How it works:**
- FluidAudio checks each term against what was actually said, so it corrects words based on the audio rather than doing blind find-and-replace.
- The corrected words are then mapped back onto the original word timings, so speaker attribution is unaffected.
- The badge in the transcript header lists every correction that was made.
- Terms shorter than 3 characters are ignored.

**Existing recordings:** use **Share → Re-transcribe with Current Settings** on a recording, or **Save & Re-transcribe Folder** in a folder's vocabulary sheet. The recording keeps its title, folder and chat, and speaker names are carried over by matching speakers on time overlap.

## Log file

kiku writes a log to `~/Library/Logs/kiku/kiku.log`. Open it with **Help → Show kiku Log**, or from **Settings → Storage**.

- **What's in it:** each step and how long it took (transcription stages, every on-device model call, chat steps, Insights and Trends), plus warnings such as a section refused by Apple's safety filter.
- **What's not in it:** transcript text. It records only sizes, counts and timings.
- **Size:** when it passes 5 MB it rolls over, and the previous file is kept as `kiku.old.log`.

## Apple's safety filter

Apple's on-device model checks its input and sometimes refuses with "Detected content likely to be unsafe", even for ordinary meetings.

- Chat and mood labels use Apple's more permissive setting for transforming the user's own text. If a section is still refused, it's marked **Not labelled**, or left out of chat notes, and the rest carries on.
- The structured AI debrief can't use that setting. If Apple refuses it, kiku falls back to a plain-text debrief.

## Tuning tips

- **One person shows up as two speakers:** merge them in the UI, or raise *Speaker separation* toward "Fewer" in Settings.
- **Two people are merged into one speaker:** lower the slider toward "More", or set the exact number of speakers.
- **Model choice:** keep **Parakeet Ultra** (the default). It is the most accurate model FluidAudio offers, on English as well as other languages:

  | Model | Word error rate, 1-hour earnings calls |
  |---|---|
  | Parakeet Ultra | 13.5% |
  | Parakeet v3 | 16.5% |
  | Phonon-2 | 17.2% |

  Choose **Phonon-2** only if speed matters more than accuracy. It is English-only and needs macOS 15.
- **macOS 14:** the app works around an Apple Core ML bug that is known to crash diarization on macOS 14 ([FluidAudio#878](https://github.com/FluidInference/FluidAudio/issues/878)). If you still see crashes, macOS 15+ fixes it.
