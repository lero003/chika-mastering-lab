import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct JobEvent: Decodable, Sendable {
    let kind: String
    let key, name, message: String?
    let total, index: Int?
    let progress, lufs, peak, reduction: Double?
}

struct ImportJob: Sendable {
    let root: URL
    let request = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString + ".json")
    var marker: URL { request.deletingPathExtension().appendingPathExtension("cancel") }
    func run(_ paths: [String], known: [String], destination: URL? = nil, preset: String = "", target: Double = -17.5, highpass: Bool = false, format: String = "alac", publish: @escaping @MainActor @Sendable (JobEvent) -> Void) async throws {
        let manager = FileManager.default
        let payload: [String:Any] = ["paths":paths,"known":known,"destination":destination?.path ?? "","preset":preset,"four":true,"target":target,"highpass":highpass,"format":format]
        try JSONSerialization.data(withJSONObject:payload).write(to:request,options:.atomic)
        defer {
            try? manager.removeItem(at:request)
            try? manager.removeItem(at:marker)
        }
        let worker = Process()
        worker.executableURL = root.appending(path:".venv/bin/python")
        worker.currentDirectoryURL = root
        worker.arguments = ["-u",root.appending(path:destination == nil ? "scripts/ingest.py" : "scripts/export_album.py").path,request.path]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env["PYTHONUTF8"] = "1"
        env["PYTHONNOUSERSITE"] = "1"
        env.removeValue(forKey:"PYTHONPATH")
        worker.environment = env
        let channel = Pipe()
        worker.standardOutput = channel
        worker.standardError = FileHandle.nullDevice
        try worker.run()
        var ended = false
        for try await line in channel.fileHandleForReading.bytes.lines {
            let event = try JSONDecoder().decode(JobEvent.self,from:Data(line.utf8))
            await publish(event)
            if event.kind=="done" || event.kind=="stopped" { ended = true }
        }
        worker.waitUntilExit()
        guard ended, worker.terminationStatus==0 else {
            throw NSError(domain:"Lab",code:1,userInfo:[NSLocalizedDescriptionKey:"解析を完了できません。プロジェクト内の .venv、FFmpeg、空き容量を確認してください。"])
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

    func choose(_ player: Player) {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "追加して解析"
        panel.message = "曲やフォルダをまとめて選択できます。試聴用のコピーと補正3種、比較用WAVを作成します。"
        panel.allowedContentTypes = [.folder,.audio] + ["flac","opus","ogg","m4a","aifc","caf"].compactMap { UTType(filenameExtension:$0) }
        panel.begin { result in
            if result == .OK { self.start(panel.urls,player) }
        }
    }

    func start(_ urls: [URL], _ player: Player) {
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
                try await task.run(paths,known:known) { e in
                    switch e.kind {
                    case "start":
                        if e.total == 0 { self.issues.append("対応する音源が見つかりません。") }
                    case "progress":
                        self.file = e.name ?? ""
                        self.status = "\(e.index ?? 1) / \(e.total ?? 1) 曲　\(e.message ?? "")"
                        self.progress = e.progress ?? 0
                    case "added":
                        if let key = e.key {
                            do {
                                let track = try player.readImport(key)
                                player.songs.insert(track,at:0)
                                self.lastIDs.append(key)
                                self.added += 1
                                if player.song == nil { player.select(track) }
                            } catch { self.issues.append(error.localizedDescription) }
                        }
                    case "skip":
                        self.skipped += 1
                        if let id = e.key { self.lastIDs.append(id) }
                    case "failed": self.issues.append((e.name ?? "")+"　"+(e.message ?? "読込エラー"))
                    case "stopped": self.stopped = true
                    default: break
                    }
                }
            } catch { issues.append(error.localizedDescription) }
            let prefix = stopped ? "中止  ·  " : ""
            status = prefix+"追加 \(added) 曲" + (skipped > 0 ? "  ·  登録済み \(skipped) 曲" : "")
            file = ""
            if player.song?.id==previous && !player.playing, let id=lastIDs.first,
               let song=player.songs.first(where:{$0.id==id}), song.id != previous {
                player.select(song)
            }
        }
    }
    func cancel() {
        guard let job else { return }
        do { try Data().write(to:job.marker); stopping = true }
        catch { issues.append(error.localizedDescription) }
    }
}
