import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct RestoreRangeEvent: Decodable, Sendable, Equatable {
    var startSeconds: Double?
    var endSeconds: Double?
    var influenceStartSeconds: Double?
    var influenceEndSeconds: Double?
    var targetBands: [String]?
    var fadeSeconds: Double?
}

struct RestoreCandidateEvent: Decodable, Sendable, Equatable {
    var startSeconds: Double?
    var endSeconds: Double?
    var influenceStartSeconds: Double?
    var influenceEndSeconds: Double?
    var targetBands: [String]?
    var accepted: Bool?
    var reason: String?
    var reasonText: String?
    var weight: Double?
    var peakAtFullDb: Double?
    var peakAtHalfDb: Double?
    var improvementAtFullDb: Double?
    var improvementAtHalfDb: Double?
    var boundaryContrastDb: Double?
}

struct RestoreCombinedEvent: Decodable, Sendable, Equatable {
    var applied: Bool?
    var changedSeconds: Double?
    var changedStartSeconds: Double?
    var changedEndSeconds: Double?
    var influenceSeconds: Double?
    var maxMidDelta: Double?
}

struct RestoreSubEvent: Decodable, Sendable, Equatable {
    var applied: Bool?
    var status: String?
    var reason: String?
    var reasonText: String?
    var scope: String?
    var metricScope: String?
    var appliedSeconds: Double?
    var changedSeconds: Double?
    var changedStartSeconds: Double?
    var changedEndSeconds: Double?
    var maxReductionDb: Double?
    var maxMidDelta: Double?
    var ranges: [RestoreRangeEvent]?
}

struct RestoreOptionEvent: Decodable, Sendable, Equatable {
    var requested: Bool?
    var applied: Bool?
    var status: String?
    var reason: String?
    var reasonText: String?
    var eligibleBlockCount: Int?
    var appliedBlockCount: Int?
    var appliedSeconds: Double?
    var influenceSeconds: Double?
    var maxReductionDb: Double?
    var maxGainDb: Double?
    var gainDb: Double?
    var changedSeconds: Double?
    var changedStartSeconds: Double?
    var changedEndSeconds: Double?
    var cutoffBeforeHz: Double?
    var cutoffAfterHz: Double?
    var cutoffCandidateHz: Double?
    var cutoffChangeHz: Double?
    var inferenceExecuted: Bool?
    var maxSampleDelta: Double?
    var candidateRangeCount: Int?
    var selectedRangeCount: Int?
    var rejectedRangeCount: Int?
    var acceptedReducedRangeCount: Int?
    var candidateWindowCount: Int?
    var selectedWindowCount: Int?
    var candidateSeconds: Double?
    var mixedSeconds: Double?
    var maximumMixWeight: Double?
    var maxDropDb: Double?
    var narrowPeakIncreaseDb: Double?
    var remainingPeakIncreaseDb: Double?
    var peakControl: Bool?
    var adoptionRangeCount: Int?
    var adoptionSeconds: Double?
    var adoptionInfluenceSeconds: Double?
    var stemDeltaSeconds: Double?
    var changedFromInputSeconds: Double?
    var changedFromBaseSeconds: Double?
    var instrumentalToneApplied: Bool?
    var instrumentalToneSeconds: Double?
    var delayMeasured: Bool?
    var bestLagSamples: Int?
    var basePathApplied: Bool?
    var stemPathApplied: Bool?
    var scope: String?
    var metricScope: String?
    var basePath: RestoreSubEvent?
    var stemPath: RestoreSubEvent?
    var instrumentalTone: RestoreSubEvent?
    var basePresence: RestoreSubEvent?
    var ranges: [RestoreRangeEvent]?
    var candidates: [RestoreCandidateEvent]?
    var adoptionRanges: [RestoreRangeEvent]?
    var combined: RestoreCombinedEvent?
}

struct RestoreOptionsEvent: Decodable, Sendable, Equatable {
    var sideClarity: RestoreOptionEvent? = nil
    var upperSide: RestoreOptionEvent? = nil
    var preserveAir: RestoreOptionEvent? = nil
    var presence: RestoreOptionEvent? = nil
    var body: RestoreOptionEvent? = nil
    var localizedApollo: RestoreOptionEvent? = nil
    var stemRepair: RestoreOptionEvent? = nil

    var requestedOptions: [(key: String, event: RestoreOptionEvent)] {
        [
            ("sideClarity", sideClarity),
            ("upperSide", upperSide),
            ("preserveAir", preserveAir),
            ("presence", presence),
            ("body", body),
            ("localizedApollo", localizedApollo),
            ("stemRepair", stemRepair),
        ].compactMap { key, event in
            guard let event, event.requested == true else { return nil }
            return (key, event)
        }
    }
}

struct JobEvent: Decodable, Sendable {
    let kind: String
    var key, name, message: String?
    var masteringMode, restoreStatus, fallbackReason, apolloInput: String?
    var apolloRequested, apolloApplied, apolloInferenceExecuted: Bool?
    var restoreWindows, restoreReducedWindows, restoreForcedOffWindows, restoreSwitches: Int?
    var restoreOptions: RestoreOptionsEvent?
    var total, index: Int?
    var progress, lufs, peak, reduction: Double?
}

struct ImportJob: Sendable {
    let root: URL
    let request = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString + ".json")
    var marker: URL { request.deletingPathExtension().appendingPathExtension("cancel") }
    func run(_ paths: [String], known: [String], destination: URL? = nil, preset: String = "",
             deHarsh: String = "off", comparison: String = "correction",
             reprocess: Bool = false, target: Double = -17.5, highpass: Bool = false, format: String = "alac",
             measureOnly: Bool = false, referenceLUFS: Double? = nil, apollo: Bool = false,
             libraryRoot: URL? = nil, matchSelection: Bool = false, masteringMode: String? = nil,
             intraTrackLevel: Bool = false, restoreOptions: [String: Bool] = [:],
             publish: @escaping @MainActor @Sendable (JobEvent) -> Void) async throws {
        let manager = FileManager.default
        let files: [String]
        if destination == nil && !measureOnly && !reprocess {
            let scan=SourceScan.scan(paths.map { URL(filePath:$0) },root:root)
            for warning in scan.warnings {
                await publish(JobEvent(kind:"failed",message:warning))
            }
            let store=root.appending(path:"Library").standardizedFileURL.path+"/"
            files=scan.files.filter { !$0.standardizedFileURL.path.hasPrefix(store) }.map(\.path)
        } else { files=paths }
        var payload: [String:Any] = ["root":root.path,"library":(libraryRoot ?? Storage.library).path,"paths":files,"known":known,"measureOnly":measureOnly,
            "destination":destination?.path ?? "","preset":preset,"deHarsh":deHarsh,"comparison":comparison,
            "reprocess":reprocess,"target":target,"highpass":highpass,"format":format]
        payload["referenceLUFS"]=referenceLUFS
        payload["apollo"]=apollo
        if matchSelection { payload["matchSelection"]=true }
        if let masteringMode { payload["masteringMode"]=masteringMode }
        if intraTrackLevel, destination != nil, !measureOnly, !reprocess {
            payload["intraTrackLevel"]=true
        }
        let activeRestoreOptions=restoreOptions.filter { $0.value }
        if masteringMode == "restore", destination != nil, !measureOnly, !reprocess, !activeRestoreOptions.isEmpty {
            payload["restoreOptions"]=activeRestoreOptions
        }
        try JSONSerialization.data(withJSONObject:payload).write(to:request,options:.atomic)
        defer {
            try? manager.removeItem(at:request)
            try? manager.removeItem(at:marker)
        }
        let worker = Process()
        #if ENGINE_TEST
        worker.executableURL=URL(filePath:CommandLine.arguments[1])
        #else
        worker.executableURL=Bundle.main.executableURL?.deletingLastPathComponent().appending(path:"ChikaEngine")
        #endif
        worker.arguments=[request.path]
        worker.environment=["PATH":"/usr/bin:/bin"]
        let channel = Pipe()
        worker.standardOutput = channel
        worker.standardError = FileHandle.nullDevice
        // A short measurement may exit before the last event is consumed.
        // Buffer its status before launch instead of blocking a Swift worker.
        let (statuses,completion)=AsyncStream<Int32>.makeStream()
        worker.terminationHandler = { process in
            completion.yield(process.terminationStatus)
            completion.finish()
        }
        try worker.run()
        var ended = false
        for try await line in channel.fileHandleForReading.bytes.lines {
            let event = try JSONDecoder().decode(JobEvent.self,from:Data(line.utf8))
            await publish(event)
            if event.kind=="done" || event.kind=="stopped" { ended = true }
        }
        var status=statuses.makeAsyncIterator()
        let exitCode=await status.next()
        guard ended, exitCode==0 else {
            throw NSError(domain:"Lab",code:1,userInfo:[NSLocalizedDescriptionKey:"解析を完了できません。アプリの状態と空き容量を確認してください。"])
        }
    }
}

@MainActor @Observable final class ImportQueue {
    var busy = false
    var stopping = false
    var progress = 0.0
    var status = ""
    var file = ""
    var issues: [String] = []
    var lastIDs: [String] = []
    var added = 0
    var skipped = 0
    private var stopped = false
    private var job: ImportJob?

    func choose(_ player: Player, deHarsh: DeHarsh = .off, comparison: ComparisonAxis = .correction, apollo: Bool = false) {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "追加して解析"
        panel.message = "曲やフォルダをまとめて選択できます。原音と3段階の比較用コピー、比較用WAVを作成します。"
        panel.allowedContentTypes = [.folder,.audio] + ["flac","opus","ogg","m4a","aifc","caf"].compactMap { UTType(filenameExtension:$0) }
        panel.begin { result in
            if result == .OK { self.start(panel.urls,player,deHarsh:deHarsh,comparison:comparison,apollo:apollo) }
        }
    }

    func start(_ urls: [URL], _ player: Player, deHarsh: DeHarsh = .off, comparison: ComparisonAxis = .correction,
               reprocess: Bool = false, displayName: String? = nil, apollo: Bool = false) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard !paths.isEmpty, !busy else { return }
        let task = ImportJob(root:player.root)
        let known = player.songs.map(\.id)
        let previous = player.song?.id
        job = task
        busy = true
        stopping = false
        stopped = false
        added = 0
        skipped = 0
        lastIDs = []
        issues = []
        status = "音源を確認中"
        file = ""
        progress = 0
        Task {
            defer { self.busy = false; self.job = nil }
            do {
                try await task.run(paths,known:known,deHarsh:deHarsh.rawValue,comparison:comparison.rawValue,
                                   reprocess:reprocess,apollo:apollo,libraryRoot:player.root) { e in
                    switch e.kind {
                    case "start":
                        if e.total == 0 { self.issues.append("対応する音源が見つかりません。") }
                    case "progress":
                        self.file = (reprocess ? displayName : nil) ?? e.name ?? ""
                        self.status = "\(e.index ?? 1) / \(e.total ?? 1) 曲　\(e.message ?? "")"
                        self.progress = e.progress ?? 0
                    case "added":
                        if let key = e.key {
                            do {
                                let track = try player.readImport(key)
                                let old=player.songs.first { $0.id == track.id }
                                if let old, old.comparesDeHarsh != track.comparesDeHarsh ||
                                   old.deHarshSetting != track.deHarshSetting || old.isApollo != track.isApollo,
                                   let pick=player.picks[track.id], pick > 0 {
                                    player.picks.removeValue(forKey:track.id)
                                    UserDefaults.standard.set(player.picks,forKey:"picks")
                                }
                                if let index=player.songs.firstIndex(where:{$0.id==track.id}) {
                                    player.songs[index]=track
                                } else { player.songs.insert(track,at:0) }
                                self.lastIDs.append(key)
                                self.added += 1
                                if player.song == nil || player.song?.id == track.id { player.select(track) }
                            } catch { self.issues.append(error.localizedDescription) }
                        }
                    case "skip":
                        self.skipped += 1
                        if let id = e.key { self.lastIDs.append(id) }
                    case "failed":
                        let shown=(reprocess ? displayName : nil) ?? e.name ?? ""
                        self.issues.append(shown+"　"+(e.message ?? "読込エラー"))
                    case "stopped": self.stopped = true
                    default: break
                    }
                }
            } catch { issues.append(error.localizedDescription) }
            let prefix = stopped ? "中止  ·  " : ""
            if reprocess {
                status = prefix + (added > 0 ? "作り直し完了" : "作り直しできません")
            } else {
                status = prefix+"追加 \(added) 曲" + (skipped > 0 ? "  ·  登録済み \(skipped) 曲" : "")
            }
            file = ""
            if player.song?.id==previous && !player.playing, let id=lastIDs.first,
               let song=player.songs.first(where:{$0.id==id}), song.id != previous {
                player.select(song)
            }
        }
    }

    func rebuild(_ song: Song, _ player: Player, deHarsh: DeHarsh, comparison: ComparisonAxis, apollo: Bool = false) {
        guard !busy else { return }
        let source=player.root.appending(path:song.path)
        guard song.id.count==64, song.path.hasPrefix("Library/"+song.id+"/"),
              FileManager.default.fileExists(atPath:source.path) else {
            status="再処理できません"
            issues=["試聴用のコピーが見つかりません。元の音源を「試聴用に追加」から取り込み直してください。"]
            return
        }
        start([source],player,deHarsh:deHarsh,comparison:comparison,reprocess:true,displayName:song.title,apollo:apollo)
    }

    func cancel() {
        guard let job else { return }
        do { try Data().write(to:job.marker); stopping = true }
        catch { issues.append(error.localizedDescription) }
    }
}
