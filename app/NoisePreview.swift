import AVFoundation
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum NoiseReductionMode: String, CaseIterable, Identifiable, Sendable {
    case auto, weak
    var id: String { rawValue }
    var name: String {
        switch self {
        case .auto: "自動"
        case .weak: "弱を試す"
        }
    }
}

enum NoisePreviewChoice: String, Decodable, Sendable {
    case off, weak
    case vpStrong = "vp_strong"
    var name: String {
        switch self {
        case .off: "見送り・原音と同じ"
        case .weak: "弱"
        case .vpStrong: "声を保護して強め"
        }
    }
    var shortName: String {
        switch self {
        case .off: "原音と同じ"
        case .weak: "弱"
        case .vpStrong: "声を保護して強め"
        }
    }
}

struct NoisePreviewFeatures: Decodable, Sendable {
    let valid: Bool
    let activeFrames, totalFrames: Int
    let activeFraction, activeFrameDb: Double?
    let flatHfMedian, flatHfP90, hfFloorDb, hfFloorRelDb, hfMedianRelDb: Double?
    let flat58, flat812, flat1216: Double?
    let flatHfIqr, flatHfGt42, flatHfGt50, subbandFlatMin: Double?
    let hfEnvelopeCorr, hfTimeStdDb, prominenceMed, confidence: Double?
}

struct NoisePreviewEvent: Decodable, Sendable {
    let kind: String
    var progress, duration: Double?
    var message, reason: String?
    var forcedOff: Bool?
    var mode, autoChoice, appliedChoice, path, name: String?
    var intervalStart, trackDuration: Double?
    var intervalFrames, frames, sampleRate, channels: Int?
    var features: NoisePreviewFeatures?
    var lufsBeforeA, lufsBeforeB, tpBeforeA, tpBeforeB: Double?
    var gainA, gainB, targetLufs, lufsAfterA, lufsAfterB, tpAfterA, tpAfterB: Double?
    var lufsSpread, elapsed: Double?
    var hasRawB: Bool?
}

struct NoisePreviewInfo: Sendable {
    let name: String
    let duration: Double
    let frames: Int
}

struct NoisePreviewResultInfo: Sendable {
    let mode: NoiseReductionMode
    let autoChoice, appliedChoice: NoisePreviewChoice
    let reason: String
    let intervalStart: Double
    let intervalFrames: Int
    let trackDuration: Double
    let features: NoisePreviewFeatures
    let lufsBeforeA, lufsBeforeB, tpBeforeA, tpBeforeB: Double
    let gainA, gainB, targetLufs: Double
    let lufsAfterA, lufsAfterB, tpAfterA, tpAfterB, lufsSpread: Double
    let elapsed: Double
}

struct NoisePreviewPayload: Sendable {
    let info: NoisePreviewResultInfo
    let a, b: Data
    let rawB: Data?
}

enum NoisePreviewError: LocalizedError, Sendable {
    case message(String), malformed
    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .malformed: "試聴結果を読み取れませんでした。"
        }
    }
}

enum NoisePreviewJobOutcome: Sendable {
    case ready(NoisePreviewPayload)
    case unanalyzable(reason: String, forcedOff: Bool, autoChoice: NoisePreviewChoice?)
    case cancelled
}

struct NoisePreviewJob: Sendable {
    let engine: URL
    let base: URL
    let request: URL
    let output: URL?
    var marker: URL { request.deletingPathExtension().appendingPathExtension("cancel") }
    static let prefix = "ChikaNoisePreview-"

    init(engine: URL, render: Bool) throws {
        self.engine = engine
        let fm = FileManager.default
        base = fm.temporaryDirectory.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        request = base.appending(path: "request.json")
        if render {
            let folder = base.appending(path: "out", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            output = folder
        } else {
            output = nil
        }
    }

    func cleanup() {
        // Only the directory created by this job is removed.
        try? FileManager.default.removeItem(at: base)
    }

    func cancel() {
        try? Data().write(to: marker)
    }

    private func launch(_ payload: [String: Any],
                        publish: @escaping @MainActor @Sendable (NoisePreviewEvent) -> Void) async throws -> [NoisePreviewEvent] {
        try JSONSerialization.data(withJSONObject: payload).write(to: request, options: .atomic)
        let worker = Process()
        worker.executableURL = engine
        worker.arguments = [request.path]
        worker.environment = ["PATH": "/usr/bin:/bin"]
        let channel = Pipe()
        worker.standardOutput = channel
        worker.standardError = FileHandle.nullDevice
        let (statuses, completion) = AsyncStream<Int32>.makeStream()
        worker.terminationHandler = { process in
            completion.yield(process.terminationStatus)
            completion.finish()
        }
        try worker.run()
        var events: [NoisePreviewEvent] = []
        var ended = false
        for try await line in channel.fileHandleForReading.bytes.lines {
            let event = try JSONDecoder().decode(NoisePreviewEvent.self, from: Data(line.utf8))
            await publish(event)
            if event.kind != "progress" { events.append(event) }
            if event.kind == "done" { ended = true }
        }
        var status = statuses.makeAsyncIterator()
        let exitCode = await status.next()
        guard ended, exitCode == 0 else {
            throw NoisePreviewError.message("試聴を完了できません。アプリの状態と空き容量を確認してください。")
        }
        return events
    }

    func inspect(path: String) async throws -> NoisePreviewInfo {
        defer { cleanup() }
        let events = try await launch(["operation": "noisePreview", "action": "inspect", "path": path]) { _ in }
        if let failed = events.first(where: { $0.kind == "failed" }) {
            throw NoisePreviewError.message(failed.message ?? "音源を確認できませんでした。")
        }
        guard let info = events.first(where: { $0.kind == "info" }),
              let name = info.name, let duration = info.duration, let frames = info.frames else {
            throw NoisePreviewError.malformed
        }
        return NoisePreviewInfo(name: name, duration: duration, frames: frames)
    }

    func render(path: String, center: Double, mode: NoiseReductionMode, rawOutput: Bool = false,
                publish: @escaping @MainActor @Sendable (NoisePreviewEvent) -> Void) async throws -> NoisePreviewJobOutcome {
        defer { cleanup() }
        guard let output else { throw NoisePreviewError.malformed }
        var payload: [String: Any] = [
            "operation": "noisePreview", "action": "render", "path": path, "output": output.path,
            "center": center, "mode": mode.rawValue,
        ]
        if rawOutput { payload["rawOutput"] = true }
        let events = try await launch(payload, publish: publish)
        if events.contains(where: { $0.kind == "stopped" }) { return .cancelled }
        if let failed = events.first(where: { $0.kind == "failed" }) {
            throw NoisePreviewError.message(failed.message ?? "試聴する音源を処理できませんでした。")
        }
        if let bad = events.first(where: { $0.kind == "unanalyzable" }) {
            return .unanalyzable(reason: bad.reason ?? "この区間は解析できません。",
                                 forcedOff: bad.forcedOff ?? false,
                                 autoChoice: bad.autoChoice.flatMap(NoisePreviewChoice.init(rawValue:)))
        }
        guard let ready = events.first(where: { $0.kind == "ready" }),
              let modeValue = ready.mode.flatMap(NoiseReductionMode.init(rawValue:)),
              let auto = ready.autoChoice.flatMap(NoisePreviewChoice.init(rawValue:)),
              let applied = ready.appliedChoice.flatMap(NoisePreviewChoice.init(rawValue:)),
              let intervalStart = ready.intervalStart, let intervalFrames = ready.intervalFrames,
              let trackDuration = ready.trackDuration, let features = ready.features,
              let lufsBeforeA = ready.lufsBeforeA, let lufsBeforeB = ready.lufsBeforeB,
              let tpBeforeA = ready.tpBeforeA, let tpBeforeB = ready.tpBeforeB,
              let gainA = ready.gainA, let gainB = ready.gainB, let targetLufs = ready.targetLufs,
              let lufsAfterA = ready.lufsAfterA, let lufsAfterB = ready.lufsAfterB,
              let tpAfterA = ready.tpAfterA, let tpAfterB = ready.tpAfterB,
              let lufsSpread = ready.lufsSpread, let elapsed = ready.elapsed else {
            throw NoisePreviewError.malformed
        }
        let fm = FileManager.default
        let aURL = output.appending(path: "a.f32")
        let bURL = output.appending(path: "b.f32")
        guard let a = fm.contents(atPath: aURL.path), let b = fm.contents(atPath: bURL.path),
              a.count == intervalFrames * 8, b.count == intervalFrames * 8 else {
            throw NoisePreviewError.message("試聴用の音声を読み込めませんでした。")
        }
        let rawB: Data?
        if rawOutput && (ready.hasRawB ?? false) {
            guard let data = fm.contents(atPath: output.appending(path: "braw.f32").path),
                  data.count == intervalFrames * 8 else {
                throw NoisePreviewError.message("照合用の音声を読み込めませんでした。")
            }
            rawB = data
        } else {
            rawB = nil
        }
        let info = NoisePreviewResultInfo(mode: modeValue, autoChoice: auto, appliedChoice: applied,
                                          reason: ready.reason ?? "", intervalStart: intervalStart,
                                          intervalFrames: intervalFrames, trackDuration: trackDuration,
                                          features: features, lufsBeforeA: lufsBeforeA, lufsBeforeB: lufsBeforeB,
                                          tpBeforeA: tpBeforeA, tpBeforeB: tpBeforeB, gainA: gainA, gainB: gainB,
                                          targetLufs: targetLufs, lufsAfterA: lufsAfterA, lufsAfterB: lufsAfterB,
                                          tpAfterA: tpAfterA, tpAfterB: tpAfterB, lufsSpread: lufsSpread,
                                          elapsed: elapsed)
        return .ready(NoisePreviewPayload(info: info, a: a, b: b, rawB: rawB))
    }
}

// Two-track, preview-only playback. Loudness gains are baked into the PCM by
// the engine and both mixer tracks stay at unity; the user volume is common.
final class PreviewAudioSet: @unchecked Sendable {
    let buffers: [AVAudioPCMBuffer]
    let mix: OpaquePointer
    let frames: Int

    init(payload: NoisePreviewPayload) throws {
        let frames = payload.info.intervalFrames
        guard frames > 0, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                     channels: 2, interleaved: false),
              let a = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
            throw AudioFailure.memory
        }
        a.frameLength = AVAudioFrameCount(frames)
        b.frameLength = AVAudioFrameCount(frames)
        guard let aData = a.floatChannelData, let bData = b.floatChannelData else { throw AudioFailure.memory }
        try Self.fill(payload.a, frames: frames, channels: aData)
        try Self.fill(payload.b, frames: frames, channels: bData)
        guard let handle = mixCreate(Int32(frames)) else { throw AudioFailure.memory }
        buffers = [a, b]
        mix = handle
        mixSetTrack(handle, 0, aData[0], aData[1], 1.0)
        mixSetTrack(handle, 1, bData[0], bData[1], 1.0)
        self.frames = frames
    }

    private static func fill(_ data: Data, frames: Int, channels: UnsafePointer<UnsafeMutablePointer<Float>>) throws {
        guard data.count == frames * MemoryLayout<Float>.size * 2 else {
            throw NoisePreviewError.message("試聴用の音声の長さが一致しません。")
        }
        data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Float.self)
            for i in 0..<frames {
                channels[0][i] = samples[i * 2]
                channels[1][i] = samples[i * 2 + 1]
            }
        }
    }

    func source() -> AVAudioSourceNode {
        AVAudioSourceNode(format: buffers[0].format) { [self] _, _, count, list in
            mixRender(mix, count, list)
        }
    }

    deinit { mixFree(mix) }
}

@MainActor @Observable final class NoisePreview {
    struct Source: Equatable, Sendable {
        var libraryKey: String?
        var title, album, path: String
        var coverPath: String?
        var isLibrary: Bool
        var duration: Double
        var frames: Int
        var wave: [Double]?
    }
    struct Interval: Equatable, Hashable, Sendable {
        let start, frames: Int
        var end: Int { start + frames }
        var startSeconds: Double { Double(start) / 48_000 }
        var endSeconds: Double { Double(end) / 48_000 }
        var seconds: Double { Double(frames) / 48_000 }
    }
    struct Ready: Sendable {
        let info: NoisePreviewResultInfo
        let startFrame, frames: Int
        var interval: Interval { Interval(start: startFrame, frames: frames) }
        var startSeconds: Double { interval.startSeconds }
        var endSeconds: Double { interval.endSeconds }
    }

    var source: Source?
    var selectedFrame = 0
    var mode: NoiseReductionMode = .auto
    var selectedVersion = 0
    var playing = false
    var time = 0.0
    var volume = 0.70 { didSet { if let audio { mixVolume(audio.mix, Float(volume)) } } }
    var result: Ready?
    var unanalyzable: String?
    var unanalyzableForcedOff = false
    var errorMessage: String?
    var playbackError: String?
    var busy = false
    var scrubbing = false
    var phase = ""
    var progress = 0.0
    var cancelRequested = false
    var waveLoading = false

    @ObservationIgnored private let engineURL: URL
    @ObservationIgnored private var jobs: [UUID: NoisePreviewJob] = [:]
    @ObservationIgnored private var audio: PreviewAudioSet?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var currentJobID: UUID?
    @ObservationIgnored private var lastRequestedInterval: Interval?
    @ObservationIgnored private var waveTask: Task<Void, Never>?
    @ObservationIgnored private var waveGeneration = 0
    @ObservationIgnored private var restoreSelection = 0
    @ObservationIgnored var ignoresEngineRunningForTesting = false

    init(engine: URL? = nil) {
        self.engineURL = engine ?? Self.defaultEngineURL()
    }

    private static func defaultEngineURL() -> URL {
        if let url = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "ChikaEngine") {
            return url
        }
        return URL(filePath: "/usr/bin/false")
    }

    var totalFrames: Int { source?.frames ?? 0 }
    var totalDuration: Double { Double(totalFrames) / 48_000 }
    var hasRunningJobs: Bool { !jobs.isEmpty }
    var audioForTesting: PreviewAudioSet? { audio }
    var canMoveInterval: Bool { totalFrames > 12 * 48_000 }
    var predictedInterval: Interval? {
        guard let source, source.frames > 0 else { return nil }
        return Self.interval(center: selectedFrame, totalFrames: source.frames)
    }
    var shownInterval: Interval? { result?.interval ?? predictedInterval }
    var canChangeMode: Bool { result != nil && !busy && !scrubbing }
    var currentChoice: NoisePreviewChoice? { result?.info.appliedChoice }
    var diagnosis: NoisePreviewChoice? { result?.info.autoChoice }

    static func interval(center: Int, totalFrames: Int) -> Interval {
        let frames = min(12 * 48_000, totalFrames)
        let clamped = min(max(center, 0), totalFrames)
        let start = min(max(clamped - frames / 2, 0), max(0, totalFrames - frames))
        return Interval(start: start, frames: frames)
    }

    private func stopPlayback() {
        if let audio { mixPlay(audio.mix, 0) }
        playing = false
    }

    private func resetPlayback() {
        stopPlayback()
        if let audio {
            mixSelect(audio.mix, 0)
            mixLoop(audio.mix, 0, 0)
        }
    }

    private func releaseAudio() {
        resetPlayback()
        engine?.stop()
        engine = nil
        audio = nil
    }

    private func cancelJobs() {
        for job in jobs.values { job.cancel() }
    }

    private func clearResult() {
        resetPlayback()
        releaseAudio()
        result = nil
        unanalyzable = nil
        unanalyzableForcedOff = false
        errorMessage = nil
        playbackError = nil
        selectedVersion = 0
        phase = ""
        progress = 0
    }

    private func resetForNewSelection() {
        generation += 1
        waveGeneration += 1
        waveTask?.cancel()
        waveTask = nil
        waveLoading = false
        restoreSelection = 0
        cancelJobs()
        clearResult()
        source = nil
        selectedFrame = 0
        mode = .auto
        time = 0
        busy = false
        cancelRequested = false
        scrubbing = false
        lastRequestedInterval = nil
        currentJobID = nil
    }

    func openLocalFile(_ url: URL) {
        let file = url.standardizedFileURL
        resetForNewSelection()
        let token = generation
        let waveToken = waveGeneration
        busy = true
        phase = "曲を確認中…"
        guard let job = try? NoisePreviewJob(engine: engineURL, render: false) else {
            busy = false
            errorMessage = "試聴用の一時フォルダを作成できません。"
            return
        }
        let id = UUID()
        jobs[id] = job
        currentJobID = id
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.jobs.removeValue(forKey: id) }
            do {
                let info = try await job.inspect(path: file.path)
                guard token == self.generation else { return }
                self.currentJobID = nil
                if self.cancelRequested {
                    self.busy = false
                    self.cancelRequested = false
                    self.phase = "中止しました"
                    return
                }
                self.source = Source(libraryKey: nil, title: file.deletingPathExtension().lastPathComponent,
                                     album: file.deletingLastPathComponent().lastPathComponent, path: file.path,
                                     coverPath: nil, isLibrary: false, duration: info.duration, frames: info.frames,
                                     wave: nil)
                self.selectedFrame = info.frames / 2
                self.mode = .auto
                self.beginRender()
                self.startWaveform(url: file, token: waveToken)
            } catch {
                guard token == self.generation else { return }
                self.currentJobID = nil
                self.busy = false
                self.phase = ""
                if self.cancelRequested {
                    self.cancelRequested = false
                    self.phase = "中止しました"
                } else {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "この曲を試聴"
        panel.message = "ノイズ軽減を聴き比べる曲を1つ選びます。ライブラリには追加しません。"
        panel.allowedContentTypes = [.audio] + SourceScan.formats.compactMap { UTType(filenameExtension: $0) }
        panel.begin { [weak self] result in
            if result == .OK, let url = panel.url { self?.openLocalFile(url) }
        }
    }

    func useLibrarySong(_ song: Song, root: URL) {
        let path = root.appending(path: song.path).standardizedFileURL.path
        if source?.libraryKey == song.id, source?.path == path { return }
        guard song.path.hasPrefix("Library/" + song.id + "/"), !song.path.contains(".."),
              FileManager.default.fileExists(atPath: path) else {
            resetForNewSelection()
            errorMessage = "試聴用の音源が見つかりません。元の音源を取り込み直してください。"
            return
        }
        resetForNewSelection()
        source = Source(libraryKey: song.id, title: song.title, album: song.album, path: path,
                        coverPath: song.cover.isEmpty ? nil : root.appending(path: song.cover).path,
                        isLibrary: true, duration: song.duration, frames: song.frames, wave: song.wave)
        selectedFrame = song.frames / 2
        mode = .auto
        beginRender()
    }

    private func beginRender(preserveSelection: Bool = false) {
        guard let source, source.frames > 0 else {
            busy = false
            return
        }
        let interval = Self.interval(center: selectedFrame, totalFrames: source.frames)
        guard let job = try? NoisePreviewJob(engine: engineURL, render: true) else {
            busy = false
            errorMessage = "試聴用の一時フォルダを作成できません。"
            return
        }
        cancelJobs()
        generation += 1
        let token = generation
        restoreSelection = preserveSelection ? selectedVersion : 0
        clearResult()
        scrubbing = false
        lastRequestedInterval = interval
        time = interval.startSeconds
        selectedVersion = 0
        busy = true
        cancelRequested = false
        phase = "解析の準備中"
        progress = 0
        let id = UUID()
        jobs[id] = job
        currentJobID = id
        let requestedMode = mode
        let center = Double(selectedFrame) / 48_000
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome: Result<NoisePreviewJobOutcome, Error>
            do {
                let value = try await job.render(path: source.path, center: center, mode: requestedMode) { [weak self] event in
                    guard let self, event.kind == "progress", token == self.generation else { return }
                    if let message = event.message { self.phase = message }
                    if let progress = event.progress { self.progress = progress }
                }
                outcome = .success(value)
            } catch {
                outcome = .failure(error)
            }
            self.jobs.removeValue(forKey: id)
            guard token == self.generation else { return }
            self.currentJobID = nil
            self.busy = false
            if self.cancelRequested {
                self.cancelRequested = false
                self.clearResult()
                self.phase = "中止しました"
                return
            }
            switch outcome {
            case .failure(let error):
                self.fail(error.localizedDescription)
            case .success(.cancelled):
                self.clearResult()
                self.phase = "中止しました"
            case .success(.unanalyzable(let reason, let forcedOff, _)):
                self.clearResult()
                self.restoreSelection = 0
                self.mode = .auto
                self.unanalyzable = reason
                self.unanalyzableForcedOff = forcedOff
                self.time = self.predictedInterval?.startSeconds ?? 0
            case .success(.ready(let payload)):
                do { try self.install(payload) }
                catch { self.fail(error.localizedDescription) }
            }
        }
    }

    private func install(_ payload: NoisePreviewPayload) throws {
        let info = payload.info
        let audio = try PreviewAudioSet(payload: payload)
        let engine = AVAudioEngine()
        let node = audio.source()
        engine.attach(node)
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try engine.connectNode(node, to: engine.mainMixerNode, format: audio.buffers[0].format)
        } else {
            engine.connect(node, to: engine.mainMixerNode, format: audio.buffers[0].format)
        }
        #else
        engine.connect(node, to: engine.mainMixerNode, format: audio.buffers[0].format)
        #endif
        self.engine = engine
        self.audio = audio
        let startFrame = Int((info.intervalStart * 48_000).rounded())
        let frames = info.intervalFrames
        let restored = restoreSelection
        restoreSelection = 0
        mixVolume(audio.mix, Float(volume))
        mixSelect(audio.mix, Int32(restored))
        mixLoop(audio.mix, 0, Int32(frames))
        mixSeek(audio.mix, 0)
        result = Ready(info: info, startFrame: startFrame, frames: frames)
        selectedVersion = restored
        playing = false
        time = Double(startFrame) / 48_000
        phase = ""
        progress = 1
        if let current = source, abs(info.trackDuration - current.duration) > 0.0005 {
            self.source?.duration = info.trackDuration
            self.source?.frames = Int((info.trackDuration * 48_000).rounded())
        }
    }

    private func fail(_ message: String) {
        clearResult()
        restoreSelection = 0
        mode = .auto
        errorMessage = message
        time = predictedInterval?.startSeconds ?? 0
    }

    func cancel() {
        guard busy else { return }
        cancelRequested = true
        phase = "中止しています…"
        cancelJobs()
    }

    func leaveScreen() {
        if busy {
            cancelRequested = true
            cancelJobs()
            phase = "中止しています…"
        }
        stopPlayback()
    }

    func setMode(_ next: NoiseReductionMode) {
        guard next != mode, source != nil, result != nil, !busy, !scrubbing else { return }
        mode = next
        beginRender(preserveSelection: true)
    }

    func scrub(toFrame frame: Int) {
        guard let source, source.frames > 0 else { return }
        let clamped = min(max(frame, 0), source.frames)
        selectedFrame = clamped
        stopPlayback()
        let interval = Self.interval(center: clamped, totalFrames: source.frames)
        let active = result?.interval ?? lastRequestedInterval
        if interval != active {
            generation += 1
            cancelJobs()
            releaseAudio()
            result = nil
            unanalyzable = nil
            unanalyzableForcedOff = false
            errorMessage = nil
            playbackError = nil
            selectedVersion = 0
            busy = false
            cancelRequested = false
            currentJobID = nil
            lastRequestedInterval = nil
            phase = ""
            progress = 0
            time = interval.startSeconds
            scrubbing = true
        }
    }

    func commitScrub() {
        guard let source, source.frames > 0 else { return }
        scrubbing = false
        let interval = Self.interval(center: selectedFrame, totalFrames: source.frames)
        if busy { return }
        if let result, result.interval == interval { return }
        if unanalyzable != nil, lastRequestedInterval == interval { return }
        if errorMessage != nil, lastRequestedInterval == interval { return }
        beginRender()
    }

    func nudge(by seconds: Double) {
        guard let source, source.frames > 0 else { return }
        let raw = selectedFrame + Int((seconds * 48_000).rounded())
        scrub(toFrame: raw)
        commitScrub()
    }

    func retry() {
        guard source != nil, !busy else { return }
        if result != nil, unanalyzable == nil, errorMessage == nil { return }
        scrubbing = false
        beginRender()
    }

    func selectVersion(_ next: Int) {
        guard next == 0 || next == 1, result != nil, let audio else { return }
        selectedVersion = next
        mixSelect(audio.mix, Int32(next))
    }

    func togglePlay() {
        guard let engine, let audio, result != nil else { return }
        do {
            if !engine.isRunning { try engine.start() }
            playing.toggle()
            mixPlay(audio.mix, playing ? 1 : 0)
            playbackError = nil
        } catch {
            playing = false
            playbackError = error.localizedDescription
        }
    }

    func rewind() {
        guard let audio, let interval = shownInterval else { return }
        mixLoop(audio.mix, 0, Int32(audio.frames))
        mixSeek(audio.mix, 0)
        time = interval.startSeconds
    }

    func update() {
        guard let audio, playing else { return }
        time = (result?.startSeconds ?? 0) + Double(mixPosition(audio.mix)) / 48_000
        if mixPlaying(audio.mix) == 0 || (engine?.isRunning == false && !ignoresEngineRunningForTesting) {
            playing = false
        }
    }

    func shutdown() {
        generation += 1
        waveGeneration += 1
        waveTask?.cancel()
        waveTask = nil
        waveLoading = false
        restoreSelection = 0
        cancelJobs()
        clearResult()
        currentJobID = nil
        source = nil
        selectedFrame = 0
        mode = .auto
        time = 0
        busy = false
        cancelRequested = false
        scrubbing = false
        lastRequestedInterval = nil
    }

    private func startWaveform(url: URL, token: Int) {
        waveTask?.cancel()
        waveLoading = true
        let path = url.path
        waveTask = Task.detached(priority: .utility) { [url, path, token] in
            let peaks = (try? Self.readWaveform(url: url)) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, token == self.waveGeneration, self.source?.path == path else { return }
                self.waveLoading = false
                if peaks.count > 1 { self.source?.wave = peaks }
            }
        }
    }

    private nonisolated static func readWaveform(url: URL, buckets: Int = 800) throws -> [Double] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let frames = file.length
        let channels = Int(format.channelCount)
        guard frames > 0, channels > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return [] }
        let count = Int(min(Int64(buckets), frames))
        var peaks = [Float](repeating: 0, count: count)
        var frame: Int64 = 0
        while frame < frames {
            try Task.checkCancellation()
            let n = AVAudioFrameCount(min(Int64(buffer.frameCapacity), frames - frame))
            try file.read(into: buffer, frameCount: n)
            guard let data = buffer.floatChannelData else { break }
            let got = Int(buffer.frameLength)
            if got == 0 { break }
            for i in 0..<got {
                var peak: Float = 0
                for ch in 0..<channels { peak = max(peak, abs(data[ch][i])) }
                let bucket = min(count - 1, Int((frame + Int64(i)) * Int64(count) / frames))
                if peak > peaks[bucket] { peaks[bucket] = peak }
            }
            frame += Int64(got)
        }
        let maxPeak = peaks.max() ?? 0
        guard maxPeak > 0 else { return Array(repeating: 0, count: count) }
        return peaks.map { Double($0 / maxPeak) }
    }
}
