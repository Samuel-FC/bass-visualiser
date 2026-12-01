import AppKit
import BassCore

/// Note editing, undo/redo, autosave, clipboard and PDF export.
extension AppModel {
    enum EditTool: String, CaseIterable, Identifiable {
        case select = "Select"
        case draw = "Draw"
        var id: String { rawValue }
        var symbol: String { self == .select ? "cursorarrow" : "pencil" }
    }

    var selectedNote: Note? {
        guard let id = selectedNoteID else { return nil }
        return notes.first { $0.id == id }
    }

    var editableMidiRange: ClosedRange<Int> { Pitch.bassRange }

    // MARK: - Undoable edits

    /// Applies `change` to the notes as one undoable step, then re-fingers unlocked notes.
    func editNotes(_ actionName: String, _ change: (inout [Note]) -> Void) {
        let before = notes
        change(&notes)
        commitEdit(actionName, previous: before)
    }

    /// Re-fingers the notes and registers one undo step back to `previous` (notes and the key they were in).
    private func commitEdit(_ actionName: String, previous: [Note], previousTransposition: Int? = nil) {
        let previousTransposition = previousTransposition ?? transposition
        notes = FretAssigner(tuning: tuning, style: settings.fingering).assign(notes)
        guard notes != previous || transposition != previousTransposition else { return }
        registerUndo(actionName, previous: previous, previousTransposition: previousTransposition)
        transcriptDidChange()
    }

    /// Undo swaps notes and transposition together: snapshots are written in the key of their time, and
    /// the undo stack restores them in order.
    private func registerUndo(_ actionName: String, previous: [Note], previousTransposition: Int) {
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                let current = model.notes
                let currentTransposition = model.transposition
                model.notes = previous
                model.transposition = previousTransposition
                if let id = model.selectedNoteID, !previous.contains(where: { $0.id == id }) {
                    model.selectedNoteID = nil
                }
                model.registerUndo(actionName, previous: current, previousTransposition: currentTransposition)
                model.transcriptDidChange()
            }
        }
        undoManager.setActionName(actionName)
        undoRevision += 1
    }

    // MARK: - Transposing the song

    /// Moves the whole song (audio, notes, chords, heatmap, tab) up or down by `semitones`.
    func transposeSong(by semitones: Int) {
        setTransposition(transposition + semitones)
    }

    /// Puts the song `semitones` away from the recording's key (clamped to `Transposition.range`) as one undo
    /// step. Notes that would fall off the bass move by an octave; going back restores them exactly.
    func setTransposition(_ semitones: Int) {
        let target = min(max(semitones, Transposition.range.lowerBound), Transposition.range.upperBound)
        guard target != transposition else { return }
        let before = notes
        let beforeTransposition = transposition
        notes = Transposition.retarget(notes, from: transposition, to: target, tuning: tuning)
        transposition = target
        commitEdit(target == 0 ? "Original Key" : "Transpose", previous: before, previousTransposition: beforeTransposition)
    }

    var canTransposeUp: Bool { hasAudio && transposition < Transposition.range.upperBound }
    var canTransposeDown: Bool { hasAudio && transposition > Transposition.range.lowerBound }

    func undo() {
        undoManager.undo()
        undoRevision += 1
    }

    func redo() {
        undoManager.redo()
        undoRevision += 1
    }

    var undoTitle: String { _ = undoRevision; return undoManager.undoMenuItemTitle }
    var redoTitle: String { _ = undoRevision; return undoManager.redoMenuItemTitle }
    var canUndo: Bool { _ = undoRevision; return undoManager.canUndo }
    var canRedo: Bool { _ = undoRevision; return undoManager.canRedo }

    // MARK: - Interactive (drag) edits: one undo step per gesture

    func beginInteractiveEdit() {
        interactiveSnapshot = notes
    }

    func updateNote(_ id: Note.ID, _ change: (inout Note) -> Void) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        change(&notes[index])
    }

    /// Adds a note during an interactive draw (committed by `endInteractiveEdit`).
    func insertDrawnNote(midi: Int, start: Double, end: Double) -> Note.ID {
        let note = Note(midi: midi, start: start, end: end, confidence: 1, velocity: 1)
        notes.append(note)
        selectedNoteID = note.id
        return note.id
    }

    func endInteractiveEdit(_ actionName: String) {
        guard let before = interactiveSnapshot else { return }
        interactiveSnapshot = nil
        notes = notes
            .map { note in
                var note = note
                if note.end < note.start { swap(&note.start, &note.end) }
                note.start = max(0, note.start)
                note.end = max(note.end, note.start + 0.03)
                return note
            }
            .sorted { $0.start < $1.start }
        commitEdit(actionName, previous: before)
    }

    // MARK: - Commands on the selection

    func select(_ id: Note.ID?) {
        selectedNoteID = id
    }

    func deleteSelectedNote() {
        guard let id = selectedNoteID else { return }
        let next = notes.first { $0.start > (selectedNote?.start ?? 0) && $0.id != id }
        editNotes("Delete Note") { $0.removeAll { $0.id == id } }
        selectedNoteID = next?.id
    }

    func transposeSelected(by semitones: Int) {
        guard let note = selectedNote else { return }
        let target = min(max(note.midi + semitones, editableMidiRange.lowerBound), editableMidiRange.upperBound)
        guard target != note.midi else { return }
        editNotes("Change Pitch") { notes in
            guard let i = notes.firstIndex(where: { $0.id == note.id }) else { return }
            notes[i].midi = target
            notes[i].isPositionLocked = false
        }
    }

    /// Moves the selected note to the next string up (+1) or down (−1) that can play its pitch.
    func moveSelectedString(by direction: Int) {
        guard let note = selectedNote else { return }
        let options = tuning.positions(for: note.midi)
        let current = note.position?.string ?? options.first?.string ?? 0
        let candidates = direction > 0
            ? options.filter { $0.string > current }.sorted { $0.string < $1.string }
            : options.filter { $0.string < current }.sorted { $0.string > $1.string }
        guard let target = candidates.first else { NSSound.beep(); return }
        setPosition(target, for: note.id)
    }

    /// Pins a note to a fretboard position (locks it against automatic re-fingering).
    func setPosition(_ position: FretPosition, for id: Note.ID) {
        editNotes("Change String") { notes in
            guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
            notes[i].position = position
            notes[i].isPositionLocked = true
        }
    }

    func moveNote(_ id: Note.ID, toString string: Int) {
        guard let note = notes.first(where: { $0.id == id }),
              let position = tuning.positions(for: note.midi).first(where: { $0.string == string })
        else { NSSound.beep(); return }
        setPosition(position, for: id)
    }

    func toggleLockSelected() {
        guard let note = selectedNote else { return }
        editNotes(note.isPositionLocked ? "Unlock Position" : "Lock Position") { notes in
            guard let i = notes.firstIndex(where: { $0.id == note.id }) else { return }
            notes[i].isPositionLocked.toggle()
        }
    }

    func setSelectedTiming(start: Double? = nil, end: Double? = nil) {
        guard let note = selectedNote else { return }
        editNotes("Change Timing") { notes in
            guard let i = notes.firstIndex(where: { $0.id == note.id }) else { return }
            if let start { notes[i].start = max(0, min(start, notes[i].end - 0.03)) }
            if let end { notes[i].end = max(end, notes[i].start + 0.03) }
        }
    }

    func selectAdjacentNote(_ direction: Int) {
        let sorted = notes.sorted { $0.start < $1.start }
        guard !sorted.isEmpty else { return }
        let target: Note?
        if let current = selectedNote, let index = sorted.firstIndex(where: { $0.id == current.id }) {
            target = sorted.indices.contains(index + direction) ? sorted[index + direction] : nil
        } else {
            let now = playback.liveTime()
            target = direction > 0 ? sorted.first { $0.start >= now } : sorted.last { $0.start <= now }
        }
        guard let target else { return }
        selectedNoteID = target.id
        playback.seek(to: target.start)
    }

    /// Plays just the selected note (from its start to its end).
    func auditionSelected() {
        guard let note = selectedNote else { return }
        playback.playRange(note.start, note.end + 0.05)
    }

    /// Back to the detected notes and grid, in the current key (the transposition is kept).
    func revertToDetected() {
        guard let analysis else { return }
        let detected = Transposition.retarget(analysis.notes, from: 0, to: transposition, tuning: tuning)
        editNotes("Revert to Detected Notes") { $0 = detected }
        grid = analysis.grid
        selectedNoteID = nil
        restoredSavedEdits = nil
        // A transposed song keeps a saved transcript: that's what remembers its key.
        guard transposition == 0 else { return }
        if let url = audioURL { transcriptStore.remove(for: url) }
        isTranscriptEdited = false
    }

    // MARK: - Autosave

    func transcriptDidChange() {
        guard !isApplyingAnalysis, audioURL != nil else { return }
        isTranscriptEdited = true
        autosaveTask?.cancel()
        autosaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.saveTranscriptNow()
        }
    }

    func saveTranscriptNow() {
        guard isTranscriptEdited, let url = audioURL else { return }
        let transcript = SavedTranscript(notes: notes, grid: grid, settings: settings, transposition: transposition)
        do {
            try transcriptStore.save(transcript, for: url)
        } catch {
            NSLog("Bass visualiser: autosave failed: \(error)")
        }
    }

    // MARK: - Export & clipboard

    func makeTabDocument() -> TabDocument {
        TabDocument.make(title: title, notes: notes, grid: grid, tuning: tuning, chords: chords, transposition: transposition)
    }

    func copyTabAsText() {
        let text = ASCIITabRenderer.render(makeTabDocument())
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportTabPDF() {
        guard canExport else { return }
        let panel = NSSavePanel()
        panel.title = "Export Tab PDF"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(title) – Bass Tab.pdf"
        if let directory = audioURL?.deletingLastPathComponent() { panel.directoryURL = directory }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try TabPDFRenderer.write(makeTabDocument(), to: url, style: .forLocale())
            lastExportURL = url
        } catch {
            errorMessage = "Couldn’t write the PDF: \(error.localizedDescription)"
        }
    }
}
