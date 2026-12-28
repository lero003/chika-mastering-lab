import AVFoundation
import SwiftUI
import Observation

enum Storage {
    static let library = URL.applicationSupportDirectory.appending(path:"Chika Mastering Lab",directoryHint:.isDirectory)
    static let music = URL.musicDirectory.appending(path:"Chika Mastering Lab",directoryHint:.isDirectory)
}

enum AppDataSafety {
    private static let exportFolderPattern = #"^\d{4}-\d{2}-\d{2} \d{6} ((自然|強め|最高)補正|補正なし)"#

    static func isProtectedDestination(
        _ url: URL, addonRoot: URL, addonFolder: URL,
        extraAddonFolders: [URL] = []
    ) -> Bool {
        var managed = [
            addonRoot.appending(path:"Library",directoryHint:.isDirectory),
            addonRoot.appending(path:"analysis",directoryHint:.isDirectory),
            addonFolder,
        ]
        managed.append(contentsOf: extraAddonFolders)
        return managed.contains { isSameOrDescendant(url,of:$0) }
    }

    static func containsExportedWorks(in directory: URL) -> Bool {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return false }
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if values.isRegularFile == true, url.lastPathComponent == "export.json" {
                return true
            }
            if values.isDirectory == true,
               url.lastPathComponent.range(of:exportFolderPattern,options:.regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func isSameOrDescendant(_ candidate: URL, of root: URL) -> Bool {
        let c = canonical(candidate).path.lowercased()
        var r = canonical(root).path.lowercased()
        while r.count > 1, r.hasSuffix("/") { r.removeLast() }
        return c == r || c.hasPrefix(r + "/")
    }

    // Resolve symlinks in the existing part of the path so a symlink selected
    // as the destination cannot point back into a managed app-data folder.
    private static func canonical(_ url: URL) -> URL {
        let fm = FileManager.default
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !fm.fileExists(atPath: existing.path) {
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            missing.append(existing.lastPathComponent)
            existing = parent
        }
        var resolved = existing.resolvingSymlinksInPath().standardizedFileURL
        for component in missing.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL
    }
}

enum DeHarsh: String, CaseIterable, Identifiable, Sendable {
    case off, gentle, medium, strong, extreme
    var id: String { rawValue }
    var name: String {
        switch self {
        case .off: "OFF"
        case .gentle: "弱"
        case .medium: "中"
        case .strong: "強"
        case .extreme: "極"
        }
    }
    var hint: String {
        switch self {
        case .off: "トゲ抜きなし（従来の音）"
        case .gentle: "抜けと元気さを残す"
        case .medium: "イヤホン常用の標準"
        case .strong: "聴き疲れを最優先"
        case .extreme: "最も強く抑える（こもり注意）"
        }
    }
    var tint: Color {
        switch self {
        case .off: Color(red:0.68,green:0.73,blue:0.83)
        case .gentle, .medium: Color(red:0.39,green:0.91,blue:0.73)
        case .strong: Color(red:1,green:0.72,blue:0.42)
        case .extreme: Color(red:1,green:0.56,blue:0.62)
        }
    }
}

struct Cue: Decodable, Identifiable, Sendable {
    let label: String
    let time: Double
    let delta: [Double]
    let sample: String?
    var id: String { label }
}
struct Edition: Decodable, Sendable {
    let path: String
    let lufs, tp, high, lra: Double
}
struct Song: Decodable, Identifiable, Sendable {
    let sha, album, title, path, cover: String
    let sourceInfo: String?
    let added: Double?
    let track, frames: Int
    let duration, lufs, tp, lra: Double
    let wave: [Double]
    let cues: [Cue]
    let outputs: [Edition]
    let deHarsh: String?
    let comparison: String?
    let apollo: Bool?
    var id: String { sha }
    var sources: [String] { [path] + outputs.map(\.path) }
    var matched: Double { ([lufs]+outputs.map(\.lufs)).min() ?? -17.5 }
    var deHarshSetting: DeHarsh { DeHarsh(rawValue: deHarsh ?? "") ?? .off }
    var comparesDeHarsh: Bool { comparison == "deharsh" }
    var isApollo: Bool { apollo ?? false }
    var comparisonDescription: String {
        let prefix=isApollo ? "Apollo 帯域復元＋" : ""
        if comparesDeHarsh { return prefix+"トゲ抜き 弱 → 中 → 強（補正の強さは自然で共通）" }
        if deHarshSetting != .off { return prefix+"補正の強さ（トゲ抜き \(deHarshSetting.name) を共通適用）" }
        return prefix+"補正の強さ（トゲ抜き OFF）"
    }
    func versionName(_ n: Int) -> String {
        guard n > 0, n <= 3 else { return "原音" }
        if comparesDeHarsh { return "トゲ抜き " + ["弱","中","強"][n-1] }
        return ["自然補正","強め補正","最高補正"][n-1]
    }
    func level(_ n: Int) -> Double { n == 0 ? lufs : outputs[n-1].lufs }
    func peak(_ n: Int) -> Double { n == 0 ? tp : outputs[n-1].tp }
}

enum AudioFailure: LocalizedError {
    case mismatch(String), memory
    var errorDescription: String? {
        switch self {
        case .mismatch(let path): "形式または長さを確認してください。\n" + path
        case .memory: "再生用メモリを確保できませんでした。"
        }
    }
}

// Loaded on a worker thread. The render callback retains this owner until AVAudioEngine is torn down.
final class AudioSet: @unchecked Sendable {
    let buffers: [AVAudioPCMBuffer]
    let mix: OpaquePointer
    init(_ song: Song, root: URL) throws {
        var items: [AVAudioPCMBuffer] = []
        for path in song.sources {
            try Task.checkCancellation()
            let file = try AVAudioFile(forReading: root.appending(path:path), commonFormat:.pcmFormatFloat32, interleaved:false)
            let format = file.processingFormat
            guard format.sampleRate == 48_000, format.channelCount == 2, file.length == song.frames,
                  let buffer = AVAudioPCMBuffer(pcmFormat:format, frameCapacity:AVAudioFrameCount(file.length))
            else { throw AudioFailure.mismatch(path) }
            try file.read(into:buffer)
            guard buffer.frameLength == song.frames, buffer.floatChannelData != nil else { throw AudioFailure.mismatch(path) }
            items.append(buffer)
        }
        guard (3...4).contains(items.count), let handle = mixCreate(Int32(song.frames)) else { throw AudioFailure.memory }
        buffers = items
        mix = handle
        for (index,item) in items.enumerated() {
            let channels = item.floatChannelData!
            let gain = Float(pow(10, (song.matched-song.level(index))/20))
            mixSetTrack(handle, Int32(index), channels[0], channels[1], gain)
        }
    }
    func source() -> AVAudioSourceNode {
        AVAudioSourceNode(format:buffers[0].format) { [self] _,_,frames,list in
            mixRender(mix,frames,list)
        }
    }
    deinit { mixFree(mix) }
}

@MainActor @Observable final class Player {
    var root = Storage.library
    var songs: [Song] = []
    var song: Song?
    var sampleIndex: Int?
    var loopLength: Double { min(10,song?.duration ?? 10) }
    var error = ""
    var ready = false
    var playing = false
    var time = 0.0
    var loop: Double?
    var version = 0 { didSet { if let audio { mixSelect(audio.mix,Int32(version)) } } }
    var volume = 0.70 { didSet { if let audio { mixVolume(audio.mix,Float(volume)) } } }
    var picks = UserDefaults.standard.dictionary(forKey:"picks") as? [String:Int]
        ?? UserDefaults.standard.persistentDomain(forName:"local.chika.MasteringLab4")?["picks"] as? [String:Int]
        ?? UserDefaults.standard.persistentDomain(forName:"local.chika.MasteringLab3")?["picks"] as? [String:Int]
        ?? UserDefaults.standard.persistentDomain(forName:"local.chika.MasteringLab2")?["picks"] as? [String:Int]
        ?? UserDefaults.standard.persistentDomain(forName:"local.chika.MasteringLab")?["picks"] as? [String:Int] ?? [:]
    @ObservationIgnored private var audio: AudioSet?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var loader: Task<AudioSet, Error>?
    @ObservationIgnored private var generation = 0

    func readImport(_ key: String) throws -> Song {
        let url = root.appending(path:"Library").appending(path:key).appending(path:"song.json")
        let song = try JSONDecoder().decode(Song.self,from:Data(contentsOf:url))
        guard song.sha==key, (2...3).contains(song.outputs.count), !song.wave.isEmpty,
              !song.cues.isEmpty, song.frames>0, song.duration>0,
              song.sources.allSatisfy({$0.hasPrefix("Library/"+key+"/") && !$0.split(separator:"/").contains("..")})
        else { throw AudioFailure.mismatch(key) }
        return song
    }

    func open() {
        guard songs.isEmpty else { return }
        let fm = FileManager.default
        let upgraded = root.appending(path:"analysis/library4.json")
        let old = fm.fileExists(atPath:upgraded.path) ? upgraded : root.appending(path:"analysis/library.json")
        let legacy = (try? JSONDecoder().decode([Song].self,from:Data(contentsOf:old))) ?? []
        let dirs = (try? fm.contentsOfDirectory(at:root.appending(path:"Library"),includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
        let imports = dirs.compactMap { url -> Song? in
            guard url.lastPathComponent.count==64 else { return nil }
            return try? readImport(url.lastPathComponent)
        }.sorted { ($0.added ?? 0) > ($1.added ?? 0) }
        let existing = Set(imports.map(\.id))
        songs = imports+legacy.filter { !existing.contains($0.id) }
        let saved = UserDefaults.standard.string(forKey:"lastSong")
        if let first = songs.first(where:{$0.id==saved}) ?? songs.first { select(first) }
    }

    func clearLibrary() {
        generation += 1
        loader?.cancel()
        engine?.stop()
        engine = nil
        audio = nil
        playing = false
        ready = false
        songs = []
        song = nil
        sampleIndex = nil
        loop = nil
        time = 0
        error = ""
        picks = [:]
        UserDefaults.standard.removeObject(forKey:"picks")
        UserDefaults.standard.removeObject(forKey:"lastSong")
    }

    func setCue(_ cue: Cue) {
        seek(cue.time-loopLength/2,repeating:true)
        sampleIndex = song?.cues.firstIndex { $0.id == cue.id }
    }
    var visibleIDs: [String]?
    func move(_ step: Int) {
        let order = visibleIDs ?? songs.map(\.id)
        guard !order.isEmpty else { return }
        let current = order.firstIndex(of:song?.id ?? "") ?? (step>0 ? -1 : 0)
        let id=order[(current+step+order.count)%order.count]
        if let next=songs.first(where:{$0.id==id}), next.id != song?.id { select(next) }
    }
    func reveal(_ path: String) {
        let url=root.appending(path:path)
        if FileManager.default.fileExists(atPath:url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        else { error="ファイルが見つかりません。"+url.lastPathComponent }
    }
    func sampleFile(_ cue: Cue) -> String {
        cue.sample ?? "Library/Samples/"+(song?.id ?? "")+"/"+cue.label+" ABC.wav"
    }
    func select(_ next: Song) {
        generation += 1
        let current = generation
        loader?.cancel()
        engine?.stop()
        engine = nil
        audio = nil
        playing = false
        ready = false
        time = 0
        loop = nil
        version = 0
        error = ""
        sampleIndex = nil
        song = next
        UserDefaults.standard.set(next.id,forKey:"lastSong")
        let work = Task.detached(priority:.userInitiated) { [root] in try AudioSet(next,root:root) }
        loader = work
        Task {
            do {
                let loaded = try await work.value
                guard current == generation else { return }
                let engine = AVAudioEngine()
                let source = loaded.source()
                engine.attach(source)
                #if compiler(>=6.4)
                if #available(macOS 27, *) {
                    try engine.connectNode(source,to:engine.mainMixerNode,format:loaded.buffers[0].format)
                } else {
                    engine.connect(source,to:engine.mainMixerNode,format:loaded.buffers[0].format)
                }
                #else
                engine.connect(source,to:engine.mainMixerNode,format:loaded.buffers[0].format)
                #endif
                self.engine = engine
                audio = loaded
                mixVolume(loaded.mix,Float(volume))
                mixSelect(loaded.mix,Int32(version))
                ready = true
            } catch {
                if current == generation { self.error = error.localizedDescription }
            }
        }
    }
    func toggle() {
        guard let engine, let audio else { return }
        do {
            if !engine.isRunning { try engine.start() }
            playing.toggle()
            mixPlay(audio.mix,playing ? 1 : 0)
        } catch { self.error = error.localizedDescription }
    }
    func update() {
        guard let audio, playing else { return }
        time = Double(mixPosition(audio.mix))/48000
        if mixPlaying(audio.mix) == 0 || engine?.isRunning == false { playing = false }
    }
    func seek(_ s: Double, repeating: Bool = false) {
        guard let song, let audio else { return }
        sampleIndex = nil
        let start = min(max(0,s),max(0,song.duration-(repeating ? loopLength : 0.01)))
        loop = repeating ? start : nil
        mixLoop(audio.mix,Int32((start*48000).rounded()),repeating ? min(Int32(song.frames),Int32(((start+loopLength)*48000).rounded())) : 0)
        mixSeek(audio.mix,Int32((start*48000).rounded()))
        time = start
    }
    func choose() {
        guard let song else { return }
        if picks[song.id] == version { picks.removeValue(forKey:song.id) } else { picks[song.id] = version }
        UserDefaults.standard.set(picks,forKey:"picks")
    }
}
