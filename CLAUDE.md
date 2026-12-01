# CLAUDE.md — Bass visualiser

Native macOS app (Swift 6 / SwiftUI, macOS 14+) that loads an audio file (or downloads one from a YouTube link with yt-dlp), shows a log-frequency
pitch heatmap of the bass range (E1–E4, MIDI 28–64), auto-transcribes the bassline, turns it into
4-string bass tab (E1 A1 D2 G2) and exports a printable PDF. It replaces the old Sonic Visualiser +
NNLS-Chroma workflow.

## Commands

| Task | Command |
|---|---|
| Debug build | `make build` |
| Unit + app tests (Swift Testing) | `make test` (BassCoreTests: DSP/tab/export/downloads, BassVisualiserTests: AppModel editing/undo/autosave/downloads). `BV_NETWORK_TESTS=1 scripts/swiftw test --filter MediaDownload` also installs the real yt-dlp and downloads a 19 s public video |
| Build + launch a native debug .app | `make run` |
| Universal release .app → `dist/` | `make app` |
| Universal .app + .dmg → `dist/` | `make dmg` (needs `brew install create-dmg`; falls back to hdiutil) |
| Regenerate app icon | `make icon` |
| Format / lint | `make format` / `make lint` |

Always run Swift through `scripts/swiftw` (the Makefile does). Don't call `swift build` or `swift test` directly. See the toolchain notes below.

### Headless analysis (no UI)
`BassVisualiser --analyze=/abs/path/song.mp3 [--pdf=out.pdf] [--ascii] [--stats] [--notes-csv=notes.csv] [--compare-tab=ref.tab]`
`[--separate | --no-separate] [--no-chords] [--fingering=lowest|position|thick] [--cutoff=350] [--sensitivity=0.5] [--letter] [--verbose]`
`[--transpose=-2]`
runs the whole pipeline, prints a summary and exits (`Support/HeadlessCLI.swift`).
- `--analyze='https://youtu.be/…'` downloads the link with yt-dlp first, into `--download-dir=<path>` or the download folder from Settings. Quote URLs in zsh (`?` globs).
- `--separate` downloads the HTDemucs model if it's missing. Separation is used whenever the model is installed, unless `--no-separate`.
- `--compare-tab` prints the scorecard against a reference ASCII tab (see below).
- `--stats` adds tuning, the chord count, a register histogram and the note-length distribution.
- `--transpose=<semitones>` writes the CSV, PDF and ASCII tab (and chords) in another key and prints how many notes moved an octave. `--compare-tab` and `--stats` still use the detected key.

Use the release binary (`.build/arm64-apple-macosx/release/BassVisualiser` after `scripts/swiftw build -c release --product BassVisualiser`). Debug DSP is about 20× slower.

### Measuring against a published tab (the real accuracy target)
`TestAudio/hypotheticals.reftab` (gitignored, so a copyrighted transcription never lands in the repo) is the user's published tab for Lake Street Dive "Hypotheticals" (`~/Downloads/Lake Street Dive - Hypotheticals.mp3`). It's typed in ASCII and has a `# riff-bars: 1-7` line.

`TabParser` reads it and `TabComparison.compareAllPhases` scores generated tabs with these metrics:
- bar F1 (slot + pitch, against each bar's best-matching reference bar)
- pitch-only F1
- exact and good bars
- fingering placement agreement
- a rhythm-independent riff search
- the bar-1 shift that would align best, which separates downbeat errors from note errors

History: bar F1 26% → 61%, good bars 0 → 40, exact bars 0 → 25, tempo 109 → 164 BPM. Re-run it after any analysis change, together with the synthetic mixes.

### Verifying the UI without Screen Recording permission
The app has developer launch flags (`Sources/BassVisualiser/Support/DebugSnapshot.swift`). They render the window into a PNG and then quit. The snapshot waits for the analysis to finish:
```
"dist/Bass visualiser.app/Contents/MacOS/BassVisualiser" --open=/abs/path/song.wav \
    --play-at=6.0 --snapshot-delay=1 --window-size=1400x900 --snapshot=/tmp/shot.png \
    [--play] [--select-note=8] [--select-at=47] [--zoom=200] [--heatmap=notes|chroma] [--source=bass] [--tool=draw] [--transpose=-2]
```
`--open=` also takes an http(s) link (downloaded into the configured folder first; the snapshot waits for it).
Sheets and the Settings scene aren't part of the main window, so `--snapshot-panel=settings|url|update` renders the Settings pane,
the YouTube URL sheet or the update sheet in a window of its own (with `--url-text=…`, `--download-state=running|failed`,
`--simulate-missing-tools`, `--update-state=available|downloading|installing|uptodate|manual|failed`, `--settings-tab=updates`).
`--install-update` checks GitHub, installs the latest release into the running bundle without asking or relaunching, then quits:
the end-to-end test of the updater, on a scratch copy (`VERSION=0.1.9 ARCHS=arm64 DIST=<scratch> scripts/build_app.sh`).
Use only `--key=value` tokens. AppKit treats a bare path argument as a file to open at launch, and then SwiftUI never creates the main window.
Starting playback before the window exists also prevents it from appearing, which is why `--play` waits for the window.
Synthetic test audio (`synth_bassline.*`, `long_bassline.wav` + `*_truth.csv` ground truth) lives in `TestAudio/` (gitignored).
Liquid Glass materials, such as the selected segment of the toolbar picker, don't render in `cacheDisplay` snapshots.

## Toolchain notes (important)
- **This machine has no Xcode. It has only the Command Line Tools** (Swift 6.3, macOS 26.5 SDK). Never use `xcodebuild` or an `.xcodeproj`. SwiftPM (`Package.swift`) is the only build definition.
- The CLT install has stale `PackageDescription` `*.private.swiftinterface` files, which break manifest linking. `scripts/swiftw` works around this with a cleaned copy in `.build/toolchain-fix` (via `SWIFTPM_CUSTOM_LIBS_DIR`). It also adds the `-F`/rpath flags that Swift Testing needs under the CLT. With Xcode selected (CI), `swiftw` is a pass-through.
- XCTest is unavailable under the CLT, so **tests use Swift Testing** (`import Testing`, `@Test`, `#expect`).
- CI (`.github/workflows/release.yml`) runs on `macos-26` with Xcode 26 (Swift 6.2). Keep `swift-tools-version: 6.0` and don't use language features newer than Swift 6.2.
- `Package.swift` must keep the explicit `swiftLanguageModes: [.v6]` argument. Without it, the deprecated initializer is chosen and fails to link with the CLT.
- Universal binaries come from building each `--triple` (`arm64-apple-macosx14.0`, `x86_64-apple-macosx14.0`) and merging them with `lipo`. `scripts/build_app.sh` then assembles the bundle from `packaging/Info.plist`, `AppIcon.icns` and the entitlements, and codesigns it (ad-hoc unless `SIGN_IDENTITY` is set).

## Architecture
```
Sources/BassCore/        Pure logic. Foundation, Accelerate, AVFoundation, CoreML, CryptoKit, CoreGraphics/CoreText only.
  Music/                 Pitch helpers (MIDI ↔ Hz, names)
  Audio/                 AudioLoader (mono, or stereo resampled via AVAudioConverter; WAV writing)
  Separation/            HTDemucs Core ML: ModelStore (pinned HF download, SHA-256, ditto unzip, compile),
                         StemSeparator (Demucs-style chunking with overlap-add), StemCache, SeparationService
  Download/              ProcessRunner (async Process, line streaming, cancel = terminate), ToolLocator (yt-dlp/ffmpeg/deno),
                         MediaDownloader (yt-dlp → .m4a in a folder), YTDLPInstaller (managed standalone yt-dlp)
  Update/                AppVersion (semver-ish compare), GitHubReleaseFeed (releases/latest → AvailableUpdate),
                         UpdateInstaller (download + SHA-256, hdiutil mount, ditto to a hidden staging dir, validate, swap script)
  DSP/                   low-pass, decimation, constant-Q, NNLS harmonic salience, onsets (band-limited),
                         tempo (meter-aware tatum), TuningEstimator
  Harmony/               ChordLabel, ChordEstimator (Chordino-style chroma → templates → Viterbi; downbeat from changes)
  Transcription/         Note model, NoteTracker (Viterbi + onset-interval voting + sub-octave check), AnalysisPipeline
  Tab/                   Tuning, TempoGrid, FretAssigner (fingering styles), Quantizer, TabLayout (8th/16th grid, chords),
                         Transposition (song key changes with octave folding, ChordLabel.transposed),
                         TabParser + TabComparison (scoring against published tabs)
  Export/                TabPDFRenderer (Core Graphics PDF + Core Text, chord symbols), ASCIITabRenderer
Sources/BassVisualiser/  SwiftUI app shell
  AppModel.swift         @Observable @MainActor central state (file, analysis, heatmap, grid, notes, zoom)
  AppModel+Editing.swift note edits (snapshot undo via UndoManager), song transposition, autosave, copy-as-text, PDF export
  AppModel+Download.swift download preferences (UserDefaults), tool status, URL download → open(url:), yt-dlp install/update
  Playback/              AVAudioEngine: player → time-pitch (speed + transposition) → low-pass EQ (bass solo) → mixer
  Views/Timeline/        ruler + chord lane + heatmap (Spectrum / Notes / Chroma) + tab as tiles in one ScrollView
  Rendering/             Theme (colours, heatmap colour scale), heatmap CGImage builder
  Views/NoteInspector    selected-note bar (pitch, string/fret choices, lock, audition, delete)
  Views/URLImportSheet   "Open YouTube URL…" sheet (⇧⌘O, toolbar link button, empty state, sidebar, dropped web links)
  Views/SettingsView     Settings scene (⌘,): download folder, yt-dlp location/version/install/update, ffmpeg & deno status
  Views/UpdateSheet      update prompt (release notes, Install and Relaunch / Remind Me Later / Skip), progress, up to date, errors
  Support/               DebugSnapshot (dev flags), HeadlessCLI (--analyze), UpdateController (model.updater: checks, install, prefs)
Tests/BassCoreTests/     Swift Testing suites using synthetic signals (incl. end-to-end transcription accuracy)
Tests/BassVisualiserTests/ AppModel editing/undo/autosave tests (@testable import of the executable target)
scripts/                 swiftw, build_app.sh, build_dmg.sh, make_icon.(sh|swift)
packaging/               Info.plist, entitlements, AppIcon.icns
```

## Conventions
- **BassCore never imports SwiftUI or AppKit.** Its types are `Sendable` value types so analysis can run off the main actor. DSP uses Accelerate (vDSP / BLAS) rather than hand-written loops in hot paths.
- UI state is `@Observable @MainActor`. Views get `AppModel` from the environment. `AVAudioEngine` stays on the main actor.
- Every timeline layer maps coordinates through `TimelineGeometry` (time ↔ x, MIDI ↔ y) and `TabStaffMetrics` (string ↔ y). Never hard-code positions. Tiles draw only their own time range, plus a small margin for labels that cross tile edges.
- The bass range is `Pitch.bassRange` (28…64). Strings are indexed low → high (0 = E). The tab shows string 0 at the bottom.
- `TempoGrid.bpm` counts beats of `beatUnit` per minute. The finest grid is the 16th note.
- New DSP or transcription code gets a Swift Testing test driven by a synthetic signal with a known answer (sine, harmonic tone, click track, plucked line).
- Note edits go through `AppModel.editNotes(_:_:)`, or `beginInteractiveEdit` / `updateNote` / `endInteractiveEdit` for drags. That makes each user action exactly one undo step and re-fingers the unlocked notes. Never mutate `notes` directly from views.
- **Transposition** (Key − / + in the transport bar, ⌥⌘↑ / ⌥⌘↓, ⌥⌘0 = original key, range ±12):
  - `AppModel.transposition` is semitones from the recording. `notes` are always written in that key (what the player plays), so views,
    tab and export need no special cases. Change it only with `setTransposition` / `transposeSong(by:)`: one undo step that swaps notes
    and key together (every undo snapshot carries the key it was taken in).
  - `Transposition.retarget` moves notes between keys. A note that would leave `playableRange` (below the low E, above E4) is written an
    octave up/down and `Note.octaveShift` records it, so going back to 0 restores every note exactly. Locked fingerings keep their string
    when the shifted fret exists.
  - Derived from the analysis at display time: `AppModel.chords` (transposed labels), the Spectrum/Notes heatmap (image drawn
    `transposition` rows higher in `HeatmapTile`) and the Chroma image (rebuilt with rotated pitch classes). Audio: `PlaybackController.pitchCents`.
  - The key is saved per song in `SavedTranscript.transposition` (a transposed song always keeps a saved transcript; it's read in `open`
    so playback is right before the analysis finishes). Re-analysis and Revert to Detected Notes keep the key.
  - `Note.octaveShift` and `SavedTranscript.transposition` decode as optional, so transcripts saved by older builds still load.
- **Pipeline order:**
  0. `MediaDownloader` (only for web links: yt-dlp → audio file in the download folder, then opened like any file)
  1. `AudioLoader`
  2. `SeparationService` (when the model is installed and `separateBass` is on), giving the bass, drums and without-bass stems
  3. `BassPreprocessor` (8th-order Butterworth low-pass at the cutoff, decimate to about 2.76 kHz)
  4. `ConstantQTransform` (111 bins, about 11.6 ms hop)
  5. `HarmonicSalience` (NNLS over note templates plus a flat noise atom and kick-drum atoms)
  6. `OnsetDetector` (bass flux up to cutoff + 50 Hz with lag 2; drums or full-band flux for tempo)
  7. `TempoEstimator`
  8. A provisional grid
  9. `ChordEstimator` (on 8th-note segments; its changes pick bar 1)
  10. `NoteTracker` (Viterbi, onset-interval voting, chord guidance, sub-octave check)
  11. `FretAssigner` (style from settings)
  12. `withBarOneBefore`
- **Lessons from real recordings** (each one is covered by `Tests/BassCoreTests/RealWorldTests.swift`):
  - **Sub-octave doubling.** Modern mixes often double the bass with a sine an octave below. That made notes read an octave low even in the separated stem. It's fixed in `NoteTracker.correctSubOctaves`: a note moves up an octave when it has no odd harmonics, a strong octave, and the octave has its own overtones.
  - **3:2 tempo trap.** With steady 8th-note hats every multiple of the 8th autocorrelates equally, so tempo is meter-aware (2 or 4 tatums per beat preferred). Half/double tempo stays ambiguous, which is what the ×2/÷2 buttons are for.
  - **Syncopated bass.** A syncopated bass line can't decide on-beat vs off-beat. With a drums stem the beat phase comes from the drums (`trustBeatPhase`).
  - **Anticipated chord changes.** Bands push chord changes an 8th early ("4+"), so chords are estimated per 8th, and an off-beat change counts for the following beat.
  - **Octave ghosts.** These come from long low-frequency windows plus kick leakage, and are why notes are built by onset-interval voting rather than raw Viterbi segments.
  - **Tuning.** Both reference songs are within about 1 cent of A440. Tuning is only reported (`--stats`), never compensated.
- `NoteTracker` is bass-aware because real mixes put vocals and keys below the 350 Hz cut-off:
  - A hard `highestNote` ceiling (default G3).
  - A soft prior above `typicalCeiling` (C3).
  - The "lowest voice" rule, which applies only against competitors above C3. Inside the register it would promote kicks.
  - A bass-range-only silence reference.
  - Salience median smoothing.
  - `cleanup`, which drops notes with velocity × min(1, dur/250 ms) below a threshold.
- Accuracy is regression-tested on two synthetic full mixes in `Tests/BassCoreTests/RealisticMix.swift` (kick/snare/hats, a louder vocal-like melody, keys, a known bass line), with the note-level F-measure in `NoteScore`. When tuning, sweep settings across *both* mixes and the clean riff, because a change that helps one can hurt another (e.g. kick atoms + onset snap 0.15 was the best overall trade-off).
- Real songs without a reference tab have no ground truth. Use `--analyze=… --stats` (register histogram, note-length distribution, share above C3) as the plausibility check. The user's real test files are "Rachel Purcell – Keep Going" and Lake Street Dive "Hypotheticals" (in ~/Downloads, never in the repo).
- **Separation:**
  - The HTDemucs Core ML model (MIT, about 287 MB zip, pinned Hugging Face revision) is downloaded on first use into `~/Library/Application Support/Bass visualiser/Models`.
  - Stems are cached per file in `…/Stems/<key>/` (about 125 MB per song; File › Clear Cached Stems).
  - Tests never need the real model, because `StemModel` is a protocol and `RealWorldTests` uses a pass-through stub.
- **Web downloads (yt-dlp):**
  - The app isn't sandboxed, so it runs yt-dlp with `Process`. A Finder-launched app's PATH is only `/usr/bin:/bin:…`, so `ToolLocator` searches
    `/opt/homebrew/bin`, `/usr/local/bin`, `/opt/local/bin`, `~/.local/bin`, `~/bin` and PATH, then the managed copy in
    `~/Library/Application Support/Bass visualiser/Tools/`. A custom path from Settings is exclusive (invalid = not found). Child processes get a
    PATH that covers all of these, because yt-dlp needs **deno** (YouTube JS challenges) and **ffmpeg** (conversion to M4A).
  - Our arguments make yt-dlp print `bv-title <id> <title>`, `bv-progress <done> <total> <estimate>` and `bv-file <path>` on stdout (also for an
    already-downloaded file); `ERROR:` lines arrive on stderr. Always `--no-playlist`; format `bestaudio[ext=m4a]`, converted to M4A when ffmpeg exists.
  - "Download yt-dlp" installs the latest `yt-dlp_macos` release from GitHub, verified against that release's `SHA2-256SUMS` (deliberately not
    pinned: YouTube breaks old versions within weeks). The managed copy self-updates with `yt-dlp -U`; Homebrew installs are left to brew.
  - Preferences live in UserDefaults (`downloadFolderPath`, default `~/Music/Bass visualiser`; `ytDlpPath`). `AppModel` takes injected
    `UserDefaults` and a `ToolLocator` so tests never touch the real ones.
  - Tests never use the network or the real yt-dlp: they write a fake `yt-dlp` shell script that prints the `bv-…` lines (see `MediaDownloadTests`).
- **In-app updates:**
  - The repo is public, so `GitHubReleaseFeed` reads `api.github.com/repos/Samuel-FC/bass-visualiser/releases/latest` without a token and picks
    the `BassVisualiser-<version>.dmg` + `.dmg.sha256` assets the release workflow publishes. Drafts and prereleases (`v1.0.0-beta.1`) are never offered.
  - Checks: automatically on launch at most once a day (silent unless there's a newer, non-skipped version; never with dev flags), App menu ›
    Check for Updates…, Settings › Updates › Check Now. Prefs in UserDefaults: `checkForUpdatesAutomatically`, `lastUpdateCheck`, `skippedUpdateVersion`.
  - Install: download → verify the SHA-256 → mount read-only → `ditto` the app into `.bassvis-update-<uuid>/` next to the installed app (same
    volume) → check bundle ID, version and `codesign --verify --deep --strict` → save edits → quit. A detached `/bin/sh` swap script
    (`posix_spawn` with `POSIX_SPAWN_SETSID`, so it outlives the app) waits for the pid, renames old → hidden backup and new → in place
    (restoring the backup on failure), then reopens the app. URLSession downloads carry no quarantine flag, so no Gatekeeper prompt.
  - If the app can't replace itself (App Translocation, or its folder isn't writable) it opens the verified DMG in Finder instead.
  - Updates are only enabled when running from an `.app` bundle (`swift run` and tests have no version to compare).
- `PlaybackController` must tolerate no audio output device (CI), so check `hasOutputDevice` before touching the engine graph.
- The playback graph is built only by `PlaybackController.connectGraph`, with every link at the file's format. Never connect with `format: nil`:
  the time-pitch unit then keeps a 44.1 kHz output without resampling, and 48 kHz files play ~8 % slow and ~1.5 semitones flat
  (`PlaybackSpeedTests` renders the graph offline at 44.1/48/96 kHz).
- Third-party dependencies need explicit approval. The app currently has no package dependencies. The HTDemucs model is a downloaded data file (MIT), not code.
  yt-dlp (and optionally ffmpeg/deno) is an external tool the user installs, or that the app downloads on request (approved); it's never bundled.
- Commit only when asked. Release by pushing an **annotated** tag `vX.Y.Z` whose message body is the release notes (`git tag -a v0.3.0 -F notes.txt`,
  subject line first, then the "What's new" list). The workflow builds, tests, packages and publishes the DMG, and puts the tag message above an
  `<!-- install-notes -->` marker in the release body: the in-app updater shows only what's above the marker.
