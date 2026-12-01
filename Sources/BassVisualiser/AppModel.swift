import AppKit
import BassCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Central app state. One instance per app (single-window workflow).
@MainActor
@Observable
final class AppModel {
    // MARK: File
    private(set) var audioURL: URL?
    var errorMessage: String?

    // MARK: Playback
    let playback = PlaybackController()

    // MARK: Updates
    let updater: UpdateController

    // MARK: Analysis
    enum AnalysisState: Equatable {
        case idle
        case running(fraction: Double, stage: String)
        case failed(String)
        case done
    }

    private(set) var analysisState: AnalysisState = .idle
    private(set) var analysis: AnalysisResult?
    var settings = AnalysisSettings()
    @ObservationIgnored private var analysisWork: Task<AnalysisResult, Error>?

    var isAnalyzing: Bool {
        if case .running = analysisState { return true }
        return false
    }

    // MARK: Heatmap display
    enum HeatmapMode: String, CaseIterable, Identifiable {
        case spectrum = "Spectrum"
        case salience = "Notes"
        /// NNLS-style bass chromagram: 12 pitch classes, octave-folded.
        case bassChroma = "Chroma"
        var id: String { rawValue }
    }

    var heatmapMode: HeatmapMode = .spectrum { didSet { rebuildHeatmap() } }
    /// dB added to the heatmap before colour mapping.
    var heatmapGain: Double = 0 { didSet { rebuildHeatmap() } }
    /// Visible dynamic range in dB (smaller = more contrast).
    var heatmapRange: Double = 32 { didSet { rebuildHeatmap() } }
    private(set) var heatmapImage: CGImage?
    /// Seconds per heatmap column.
    private(set) var heatmapHop: Double = 0.0116
    var showNotes = true

    // MARK: Musical grid & transcription
    var grid = TempoGrid() { didSet { if grid != oldValue { transcriptDidChange() } } }
    var tuning = Tuning.standardBass
    /// Semitones the song is moved from the recording: audio, notes, chords, heatmap and tab all follow.
    /// `notes` are always written in this key. Change it with `setTransposition` (one undo step).
    var transposition = 0 {
        didSet {
            guard transposition != oldValue else { return }
            playback.pitchCents = Float(transposition * 100)
            if heatmapMode == .bassChroma { rebuildHeatmap() }
        }
    }
    var notes: [Note] = []
    var selectedNoteID: Note.ID?
    @ObservationIgnored private var tapTimes: [Date] = []

    // MARK: Editing state (see AppModel+Editing.swift)
    var tool: EditTool = .select
    @ObservationIgnored let undoManager = UndoManager()
    /// Bumped on every undo-stack change so menu titles/enabled states refresh.
    var undoRevision = 0
    @ObservationIgnored var interactiveSnapshot: [Note]?
    /// True once the user changed notes or the grid (enables autosave).
    var isTranscriptEdited = false
    /// Set when edits from a previous session were restored on open.
    var restoredSavedEdits: Date?
    @ObservationIgnored let transcriptStore: TranscriptStore
    @ObservationIgnored let separation = SeparationService()
    private(set) var separationModelInstalled = false
    private(set) var modelDownloadProgress: Double?
    @ObservationIgnored var autosaveTask: Task<Void, Never>?
    @ObservationIgnored var isApplyingAnalysis = false
    var lastExportURL: URL?

    // MARK: Web downloads (see AppModel+Download.swift)
    @ObservationIgnored let defaults: UserDefaults
    /// Search directories and managed tools dir; the user's yt-dlp override is applied on top.
    @ObservationIgnored let baseToolLocator: ToolLocator
    /// Where downloaded audio is saved (persisted).
    var downloadFolder: URL {
        didSet { DownloadPreferences.setFolder(downloadFolder, in: defaults) }
    }
    /// A user-chosen yt-dlp executable (persisted); nil = automatic detection.
    var ytDlpOverride: URL? {
        didSet {
            DownloadPreferences.setYtDlpOverride(ytDlpOverride, in: defaults)
            refreshTools(checkVersion: true)
        }
    }
    var tools = ToolStatus()
    var downloadState: DownloadState = .idle
    @ObservationIgnored var downloadTask: Task<Void, Never>?
    var ytDlpInstallProgress: Double?
    var isUpdatingYtDlp = false
    /// Result or error of the last yt-dlp install/update, shown in Settings and the URL sheet.
    var toolMessage: String?
    var showURLImport = false
    var urlImportText = ""

    // MARK: View state
    /// Horizontal zoom of the timeline.
    var pixelsPerSecond: Double = 120
    static let zoomRange: ClosedRange<Double> = 20...800
    var rulerShowsBars = false
    var showGrid = true
    var followPlayhead = true

    init(
        transcriptStore: TranscriptStore = TranscriptStore(),
        defaults: UserDefaults = .standard,
        toolLocator: ToolLocator = ToolLocator(),
        updater: UpdateController? = nil
    ) {
        self.transcriptStore = transcriptStore
        self.defaults = defaults
        self.updater = updater ?? UpdateController(defaults: defaults)
        baseToolLocator = toolLocator
        downloadFolder = DownloadPreferences.folder(in: defaults)
        ytDlpOverride = DownloadPreferences.ytDlpOverride(in: defaults)
        separationModelInstalled = separation.isModelInstalled
        refreshTools()
        // Installing an update quits the app: save pending note edits first.
        self.updater.prepareForRelaunch = { [weak self] in self?.saveTranscriptNow() }
    }

    var title: String {
        audioURL?.deletingPathExtension().lastPathComponent ?? "Bass visualiser"
    }

    var hasAudio: Bool { audioURL != nil }
    var canExport: Bool { !notes.isEmpty }

    static let supportedTypes: [UTType] = {
        var types: [UTType] = [.mp3, .wav, .mpeg4Audio, .aiff]
        if let flac = UTType(filenameExtension: "flac") { types.append(flac) }
        return types
    }()

    // MARK: - Opening files

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Audio File"
        panel.allowedContentTypes = Self.supportedTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    func open(url: URL) {
        saveTranscriptNow()
        do {
            try playback.load(url: url)
        } catch {
            errorMessage = "Couldn’t open “\(url.lastPathComponent)”: \(error.localizedDescription)"
            return
        }
        isApplyingAnalysis = true
        audioURL = url
        notes = []
        selectedNoteID = nil
        grid = TempoGrid()
        // The song's key is known before the analysis finishes, so playback is right from the start.
        transposition = transcriptStore.load(for: url)?.transposition ?? 0
        analysis = nil
        heatmapImage = nil
        isTranscriptEdited = false
        restoredSavedEdits = nil
        undoManager.removeAllActions()
        undoRevision += 1
        isApplyingAnalysis = false
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        analyze(restoringSavedEdits: true)
    }

    /// Accepts drops from Finder (audio files) and browsers (web links, which are downloaded);
    /// returns true if the drop was used.
    @discardableResult
    func handleDrop(_ urls: [URL]) -> Bool {
        if let url = urls.first(where: { $0.isFileURL && Self.isSupported($0) }) {
            open(url: url)
            return true
        }
        if let link = urls.first(where: { MediaDownloader.isWebURL($0.absoluteString) }) {
            presentURLImport(link.absoluteString)
            downloadAndOpen(link.absoluteString)
            return true
        }
        return false
    }

    static func isSupported(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return supportedTypes.contains { type.conforms(to: $0) }
    }

    // MARK: - Analysis

    /// (Re)runs the full analysis on a background thread. When `restoringSavedEdits` is true and the
    /// user edited this file before, the saved notes/grid replace the fresh detection.
    func analyze(restoringSavedEdits: Bool = false) {
        guard let url = audioURL else { return }
        analysisWork?.cancel()
        let settings = self.settings
        let tuning = self.tuning
        let separation = settings.separateBass && separationModelInstalled ? self.separation : nil
        analysisState = .running(fraction: 0, stage: "Starting")
        playbackSource = .mix

        let work = Task.detached(priority: .userInitiated) { [weak self] in
            try AnalysisPipeline.analyze(url: url, settings: settings, tuning: tuning, separation: separation) { progress in
                Task { @MainActor in self?.report(progress) }
            }
        }
        analysisWork = work

        Task { @MainActor [weak self] in
            do {
                let result = try await work.value
                guard let self, self.analysisWork == work, self.audioURL == url else { return }
                self.apply(result, restoringSavedEdits: restoringSavedEdits)
            } catch is CancellationError {
                // Superseded by a newer analysis.
            } catch {
                guard let self, self.analysisWork == work else { return }
                self.analysisState = .failed(error.localizedDescription)
            }
        }
    }

    private func report(_ progress: AnalysisProgress) {
        guard isAnalyzing else { return }
        analysisState = .running(fraction: progress.fraction, stage: progress.stage)
    }

    private func apply(_ result: AnalysisResult, restoringSavedEdits: Bool) {
        isApplyingAnalysis = true
        defer { isApplyingAnalysis = false }
        analysis = result
        selectedNoteID = nil
        let fingering = FretAssigner(tuning: tuning, style: settings.fingering)
        if restoringSavedEdits, let url = audioURL, let saved = transcriptStore.load(for: url) {
            // Saved notes are written in the saved key; follow a transposition changed during the analysis.
            notes = fingering.assign(Transposition.retarget(saved.notes, from: saved.transposition, to: transposition, tuning: tuning))
            grid = saved.grid
            isTranscriptEdited = true
            restoredSavedEdits = saved.savedAt
            if saved.transposition != transposition { saveTranscriptNow() }
        } else {
            if let url = audioURL, isTranscriptEdited { transcriptStore.remove(for: url) }
            notes = transposition == 0
                ? result.notes
                : fingering.assign(Transposition.retarget(result.notes, from: 0, to: transposition, tuning: tuning))
            grid = result.grid
            restoredSavedEdits = nil
            undoManager.removeAllActions()
            undoRevision += 1
            // A transposed song stays in its key: saving it is what remembers the key for next time.
            isTranscriptEdited = transposition != 0
            saveTranscriptNow()
        }
        rebuildHeatmap()
        analysisState = .done
    }

    func rebuildHeatmap() {
        guard let analysis else {
            heatmapImage = nil
            return
        }
        let spectrogram: PitchSpectrogram = switch heatmapMode {
        case .spectrum: analysis.spectrogram
        case .salience: analysis.salience
        case .bassChroma: Self.bassChroma(of: analysis.salience, transposedBy: transposition)
        }
        let reference = spectrogram.quantile(0.995)
        heatmapHop = spectrogram.hopDuration
        heatmapImage = HeatmapImage.make(
            from: spectrogram,
            reference: max(reference, 1e-9),
            gainDB: heatmapGain,
            rangeDB: heatmapRange
        )
    }

    /// Folds note salience (one bin per semitone) into 12 pitch classes, C at the bottom, moved up
    /// `semitones` (the pitch views shift their image instead; chroma rows wrap around).
    static func bassChroma(of salience: PitchSpectrogram, transposedBy semitones: Int = 0) -> PitchSpectrogram {
        var values = [Float](repeating: 0, count: salience.frameCount * 12)
        for frame in 0..<salience.frameCount {
            for bin in 0..<salience.binCount {
                let pc = (((Int(salience.binMidi[bin].rounded()) + semitones) % 12) + 12) % 12
                values[frame * 12 + pc] += salience.values[frame * salience.binCount + bin]
            }
        }
        return PitchSpectrogram(frameCount: salience.frameCount, binCount: 12, values: values, hopDuration: salience.hopDuration, binMidi: (0..<12).map(Double.init))
    }

    // MARK: - Stem separation & playback source

    enum PlaybackSource: String, CaseIterable, Identifiable {
        case mix = "Mix"
        case bass = "Bass"
        case withoutBass = "No bass"
        var id: String { rawValue }
    }

    var stems: StemFiles? { analysis?.stems }

    /// Detected chords in the current key.
    var chords: [ChordLabel] {
        let detected = analysis?.chords ?? []
        return transposition == 0 ? detected : detected.map { $0.transposed(by: transposition) }
    }

    /// Chords as shown in the chord lane (flickers under a beat dropped).
    var displayChords: [ChordLabel] {
        ChordLabel.forDisplay(chords, minimumDuration: grid.secondsPerBeat)
    }

    var playbackSource: PlaybackSource = .mix {
        didSet {
            guard playbackSource != oldValue, let audioURL else { return }
            let url: URL = switch playbackSource {
            case .mix: audioURL
            case .bass: stems?.bass ?? audioURL
            case .withoutBass: stems?.withoutBass ?? audioURL
            }
            do {
                try playback.replaceSource(url: url)
            } catch {
                errorMessage = "Couldn’t switch playback: \(error.localizedDescription)"
            }
        }
    }

    /// Disk space used by cached stems (bytes).
    var stemCacheSize: Int64 { separation.cache.diskUsage() }

    func clearStemCache() {
        do {
            try separation.cache.removeAll()
            if playbackSource != .mix { playbackSource = .mix }
            analysis?.stems = nil
        } catch {
            errorMessage = "Couldn’t clear the stem cache: \(error.localizedDescription)"
        }
    }

    func refreshSeparationStatus() {
        separationModelInstalled = separation.isModelInstalled
    }

    /// Downloads and installs the HTDemucs model, then re-analyses the open file with separation.
    func installSeparationModel() {
        guard modelDownloadProgress == nil else { return }
        modelDownloadProgress = 0
        let separation = self.separation
        Task { @MainActor [weak self] in
            do {
                try await separation.installModel { fraction in
                    Task { @MainActor in self?.modelDownloadProgress = fraction }
                }
                self?.modelDownloadProgress = nil
                self?.refreshSeparationStatus()
                if let self, self.hasAudio, !self.isTranscriptEdited { self.analyze() }
            } catch {
                self?.modelDownloadProgress = nil
                self?.errorMessage = "Couldn’t install the separation model: \(error.localizedDescription)"
            }
        }
    }

    /// True when analysis settings changed since the last analysis (fingering doesn't count: it
    /// applies immediately).
    var settingsNeedReanalysis: Bool {
        guard var used = analysis?.settings else { return false }
        used.fingering = settings.fingering
        return used != settings
    }

    // MARK: - Fingering

    var fingeringStyle: FingeringStyle {
        get { settings.fingering }
        set {
            settings.fingering = newValue
            notes = FretAssigner(tuning: tuning, style: newValue).assign(notes)
        }
    }

    // MARK: - Tempo

    var detectedBPM: Double? { analysis?.tempo?.bpm }

    func scaleTempo(by factor: Double) {
        grid.bpm = min(max(grid.bpm * factor, TempoGrid.bpmRange.lowerBound), TempoGrid.bpmRange.upperBound)
    }

    func resetTempoToDetected() {
        guard let analysis else { return }
        grid = analysis.grid
    }

    /// Tap tempo: averages the intervals of recent taps (a pause > 2 s starts over).
    func tapTempo() {
        let now = Date()
        if let last = tapTimes.last, now.timeIntervalSince(last) > 2 { tapTimes.removeAll() }
        tapTimes.append(now)
        tapTimes = Array(tapTimes.suffix(8))
        guard tapTimes.count >= 2 else { return }
        let span = tapTimes.last!.timeIntervalSince(tapTimes.first!)
        let bpm = 60 / (span / Double(tapTimes.count - 1))
        grid.bpm = min(max((bpm * 10).rounded() / 10, TempoGrid.bpmRange.lowerBound), TempoGrid.bpmRange.upperBound)
    }

    func setDownbeatToPlayhead() {
        grid.downbeat = playback.liveTime()
    }

    /// Moves bar 1 to `time`, snapping to a detected bass onset within `snapTolerance` seconds.
    func moveDownbeat(to time: Double, snapTolerance: Double) {
        var target = max(0, time)
        if let onset = analysis?.bassOnsets.min(by: { abs($0 - target) < abs($1 - target) }),
           abs(onset - target) <= snapTolerance {
            target = onset
        }
        grid.downbeat = target
    }

    // MARK: - Notes

    /// Notes intersecting `range` (seconds), widened by `margin` so labels near tile edges are drawn by both tiles.
    func notes(overlapping range: ClosedRange<Double>, margin: Double = 0) -> [Note] {
        let lower = range.lowerBound - margin
        let upper = range.upperBound + margin
        return notes.filter { $0.end >= lower && $0.start <= upper }
    }

    // MARK: - Zoom

    func zoom(by factor: Double) {
        pixelsPerSecond = min(max(pixelsPerSecond * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

}
