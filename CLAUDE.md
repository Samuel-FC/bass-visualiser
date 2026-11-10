# CLAUDE.md — Bass visualiser

Native macOS app (Swift 6 / SwiftUI, macOS 14+) that loads an audio file, shows a log-frequency
pitch heatmap of the bass range (E1–E4, MIDI 28–64), auto-transcribes the bassline, turns it into
4-string bass tab (E1 A1 D2 G2) and exports a printable PDF. It replaces the old Sonic Visualiser +
NNLS-Chroma workflow.

## Commands

| Task | Command |
|---|---|
| Debug build | `make build` |
| Unit + app tests (Swift Testing) | `make test` (BassCoreTests: DSP/tab/export, BassVisualiserTests: AppModel editing/undo/autosave) |
| Build + launch a native debug .app | `make run` |
| Universal release .app → `dist/` | `make app` |
| Universal .app + .dmg → `dist/` | `make dmg` (needs `brew install create-dmg`; falls back to hdiutil) |
| Regenerate app icon | `make icon` |
| Format / lint | `make format` / `make lint` |

Always run Swift through `scripts/swiftw` (the Makefile does). Don't call `swift build` or `swift test` directly. See the toolchain notes below.

### Headless analysis (no UI)
`BassVisualiser --analyze=/abs/path/song.wav [--pdf=out.pdf] [--ascii] [--stats] [--notes-csv=notes.csv] [--cutoff=350] [--sensitivity=0.5] [--letter]`
runs the whole pipeline, prints a summary (tempo, note count, timing) and exits (`Support/HeadlessCLI.swift`).
Use the release binary (`scripts/swiftw build -c release --show-bin-path`); debug DSP is ~20× slower.

### Verifying the UI without Screen Recording permission
The app has developer launch flags (`Sources/BassVisualiser/Support/DebugSnapshot.swift`). They render the window into a PNG and then quit. The snapshot waits for the analysis to finish:
```
"dist/Bass visualiser.app/Contents/MacOS/BassVisualiser" --open=/abs/path/song.wav \
    --play-at=6.0 --snapshot-delay=1 --window-size=1400x900 --snapshot=/tmp/shot.png \
    [--play] [--select-note=8] [--zoom=200] [--heatmap=notes] [--tool=draw]
```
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
Sources/BassCore/        Pure logic. Foundation + Accelerate + AVFoundation + CoreGraphics/CoreText only.
  Music/                 Pitch helpers (MIDI ↔ Hz, names)
  Audio/                 AudioLoader (AVAudioFile → mono Float32)
  DSP/                   low-pass, decimation, constant-Q, NNLS harmonic salience, onsets, tempo
  Transcription/         Note model, Viterbi note tracker, AnalysisPipeline
  Tab/                   Tuning, TempoGrid, FretAssigner, Quantizer, TabLayout
  Export/                TabPDFRenderer (Core Graphics PDF + Core Text), ASCIITabRenderer
Sources/BassVisualiser/  SwiftUI app shell
  AppModel.swift         @Observable @MainActor central state (file, analysis, heatmap, grid, notes, zoom)
  AppModel+Editing.swift note edits (snapshot undo via UndoManager), autosave, copy-as-text, PDF export
  Playback/              AVAudioEngine: player → time-pitch (speed) → low-pass EQ (bass solo) → mixer
  Views/Timeline/        ruler + heatmap + tab as tiles in one horizontal ScrollView (LazyHStack)
  Rendering/             Theme (colours, heatmap colour scale), heatmap CGImage builder
  Views/NoteInspector    selected-note bar (pitch, string/fret choices, lock, audition, delete)
  Support/               DebugSnapshot (dev flags), HeadlessCLI (--analyze)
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
- Pipeline order: `AudioLoader` → `BassPreprocessor` (Butterworth 8th-order LPF @ cutoff, decimate to ~2.76 kHz) → `ConstantQTransform` (111 bins, ~11.6 ms hop) → `HarmonicSalience` (NNLS over note templates + flat noise atom + kick-drum atoms) → `OnsetDetector` (bass flux ≤ cutoff + 50 Hz, lag 2; full-band flux for tempo) → `TempoEstimator` → `NoteTracker` (Viterbi) → `FretAssigner` → `TempoGrid.suggested`.
- `NoteTracker` is bass-aware because real mixes put vocals and keys below the 350 Hz cut-off:
  - A hard `highestNote` ceiling (default G3).
  - A soft prior above `typicalCeiling` (C3).
  - The "lowest voice" rule, which applies only against competitors above C3. Inside the register it would promote kicks.
  - A bass-range-only silence reference.
  - Salience median smoothing.
  - `cleanup`, which drops notes with velocity × min(1, dur/250 ms) below a threshold.
- Accuracy is regression-tested on two synthetic full mixes in `Tests/BassCoreTests/RealisticMix.swift` (kick/snare/hats, a louder vocal-like melody, keys, a known bass line), with the note-level F-measure in `NoteScore`. When tuning, sweep settings across *both* mixes and the clean riff, because a change that helps one can hurt another (e.g. kick atoms + onset snap 0.15 was the best overall trade-off).
- Real songs have no ground truth. Use `--analyze=… --stats` (register histogram, note-length distribution, share above C3) as the plausibility check. The reference file used so far is "Rachel Purcell – Keep Going" (in the user's Downloads, not in the repo).
- `PlaybackController` must tolerate no audio output device (CI), so check `hasOutputDevice` before touching the engine graph.
- Third-party dependencies need explicit approval. The app currently has none.
- Commit only when asked. Release by pushing a tag `vX.Y.Z`. The workflow builds, tests, packages and publishes the DMG.
