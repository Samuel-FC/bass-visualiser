# Bass visualiser

A lightweight native macOS app for pulling basslines out of recordings and turning them into
clean 4-string bass tablature. It replaces the old Sonic Visualiser + NNLS-Chroma workflow.

- Open `.mp3`, `.wav`, `.m4a`, `.flac` (or `.aiff`) files by drag and drop or ⌘O.
- Log-frequency pitch heatmap of the bass register (E1–E4), with a playback cursor that stays in sync.
- Playback at 25–150 % speed with pitch preserved, plus a "bass solo" low-pass monitor.
- **AI bass separation** (HTDemucs, on-device via Core ML): analyses the isolated bass and drums, and lets you play the mix, the bass alone, or the song without bass.
- Automatic bassline transcription, Chordino-style **chord detection**, and fret placement in three styles: lowest frets, position playing, or prefer E/A strings.
- Tab view aligned to the audio timeline, with chord symbols. **Export Tab PDF** writes full-length tab on an 8th- or 16th-note grid with chords above the bars.

## Using it
1. Open or drop an audio file. Analysis starts automatically. The first time, click **Download Separation Model (287 MB)** in the sidebar; after that each new song is separated once (about 30 s) and then analysed in about a second.
2. Check the heatmap:
   - **Spectrum** shows raw log-frequency energy (3 bins per semitone).
   - **Notes** shows harmonic-aware note salience, like NNLS-Chroma's semitone spectrum.
   - **Chroma** is an NNLS-style bass chromagram (12 pitch classes).

   The chord lane above the heatmap shows the detected chords. Gain and Contrast work like Sonic Visualiser's normalisation.
3. Fix the grid. The detected BPM, ÷2 / ×2, Tap (T), time signature, and the orange bar-1 marker on the ruler (drag it, or use "Set to Playhead").
4. Correct the notes:

| Action | How |
|---|---|
| Select a note | Click it on the heatmap or click its fret number in the tab |
| Move / change pitch | Drag the note on the heatmap |
| Change length | Drag its left/right edge |
| Draw a new note | Draw tool (D) and drag, or ⌥-drag |
| Delete | ⌫ |
| Other string (same pitch) | ↑ / ↓, the position buttons in the note bar, or drag the fret number to another string |
| Transpose | ⌥↑ / ⌥↓ (⇧ for an octave) |
| Previous / next note | ← / → |
| Hear just the note | Return |
| Undo / redo | ⌘Z / ⇧⌘Z |
| Play / pause · speed | Space · speed slider (pitch preserved) · Bass solo (⇧⌘B) |

Edits are autosaved and come back when you reopen the same file. Use **Edit › Revert to Detected Notes** to start over.

5. Export with **Export Tab PDF** (⌘E), or **Copy Tab as Text** (⇧⌘C) for plain-text tab.

Fret choice favours open strings and frets 0–12 and minimises hand shifts. A position you pick yourself is locked (shown in blue).

### Command line
```sh
"Bass visualiser.app/Contents/MacOS/BassVisualiser" --analyze=song.mp3 --pdf=song.pdf --ascii
```

## Requirements
- macOS 14 Sonoma or later (Apple silicon or Intel).
- To build: Swift 6 toolchain. The Command Line Tools are enough; Xcode is optional.

## Building

```sh
make test   # unit tests
make run    # build and launch a debug .app
make dmg    # universal release .app + dist/BassVisualiser-<version>.dmg
```

`make dmg` uses [create-dmg](https://github.com/create-dmg/create-dmg) (`brew install create-dmg`)
when available.

## Releasing
Push a tag such as `v1.0.0`. The GitHub Actions workflow tests, builds the universal app,
packages the DMG and attaches it to a GitHub Release. Signing and notarization run automatically
when the `MACOS_CERTIFICATE_P12` and `NOTARY_*` repository secrets are configured. Otherwise the app
is ad-hoc signed: right-click it and choose **Open** the first time.
