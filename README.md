# SpeakerScribe

A native macOS app that transcribes audio and video files, works out **who said what**, and lets you
**chat with your recordings**. Everything runs on your Mac. No audio, transcript or question ever leaves it.

| Step | What runs | Where |
|---|---|---|
| Speech-to-text with word timings | NVIDIA Parakeet (Ultra multilingual, or v2 English) via [FluidAudio](https://github.com/FluidInference/FluidAudio) | Core ML on the Neural Engine |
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
- Click any timestamp to play the original audio from that point. Search across the transcript.
- Export to TXT, Markdown (with a speaker stats table), SRT, WebVTT (with speaker voice tags) or JSON (word-level timings).
- Chat with one recording (in a side panel) or with **All Recordings** (in the sidebar). Answers cite timestamps. Chats and transcripts are saved in `~/Library/Application Support/SpeakerScribe`.

### How chat fits a long meeting into a small on-device model

Apple's on-device model has a context window of about 4K tokens, so `ChatEngine` never sends a long transcript in full:

1. **Short material** (one short recording) is sent verbatim.
2. **Specific questions** ("what did Sam say about pricing?") retrieve the most relevant passages. Passages are ranked with a hybrid score: IDF keyword overlap plus NaturalLanguage sentence-embedding similarity. Speaker names and timestamps are kept on every line.
3. **Broad questions** ("summarize", "action items", "what did we decide") use map-reduce:
   - The model writes notes for each section of the transcript.
   - If needed, it condenses those notes further.
   - It answers from the notes.
   - The notes are cached with the transcript, so later broad questions are instant. Renaming or merging speakers clears the cache.

## Requirements

- An Apple silicon Mac.
- macOS 14 or later for transcription and diarization.
- macOS 26 (Tahoe) or later with Apple Intelligence turned on for chat. On older systems the app still works, and the chat panel explains why it's unavailable.
- Xcode 26 to build with chat support. Older Xcode versions still build the app, with chat compiled out.
- About 1 GB of disk space for models. They download once from Hugging Face on first run, then work offline.

## Build & run

```bash
git clone <this repo> && cd SpeakerScribe
./build-app.sh            # builds build/SpeakerScribe.app (release, ad-hoc signed)
open build/SpeakerScribe.app
```

You can also run `open Package.swift` to work in Xcode, then press ⌘R. For quick iteration from the terminal, use `swift run -c release`. Use release builds when you process real files, because debug builds of the ML pipeline are much slower.

The first transcription takes longer because the models download and compile. After that, an hour of audio typically takes well under a minute on an M-series Mac.

## Project layout

```
Sources/SpeakerScribe/
  App/        SpeakerScribeApp (entry, AppDelegate), AppModel (job queue + settings), AudioPlayer
  Pipeline/   AudioLoader (any file -> 16 kHz mono), TranscriptionEngine (ASR + diarization), SpeakerAligner
  Chat/       ChatEngine (context strategy + Foundation Models backend), Retriever (hybrid search)
  Models/     Transcript types, editing ops (rename/merge/reassign), TranscriptStore (JSON persistence)
  Export/     TXT / Markdown / SRT / VTT / JSON
  Views/      Sidebar, transcript, chat, settings
```

## Tuning tips

- **One person shows up as two speakers:** merge them in the UI, or raise *Speaker separation* toward "Fewer" in Settings.
- **Two people are merged into one speaker:** lower the slider toward "More", or set the exact number of speakers.
- **English-only audio:** pick *English only* in Settings. Parakeet v2 has better recall on English.
- **macOS 14:** the app works around an Apple Core ML bug that is known to crash diarization on macOS 14 ([FluidAudio#878](https://github.com/FluidInference/FluidAudio/issues/878)). If you still see crashes, macOS 15+ fixes it.
