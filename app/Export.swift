import SwiftUI
import UniformTypeIdentifiers

enum MasteringMode: String, CaseIterable, Identifiable, Sendable {
    case standard, restore
    var id: String { rawValue }
    var name: String {
        switch self {
        case .standard: "スタンダード"
        case .restore: "リストア β"
        }
    }
    var caption: String {
        switch self {
        case .standard: "従来の補正"
        case .restore: "雑音が気になる区間を自動で軽減。声や余韻が変わる場合があります"
        }
    }
}

struct TrackOutcome: Sendable, Equatable {
    let mode: MasteringMode
    let restoreStatus: String
    let fallbackReason: String
    let apolloApplied: Bool
    let apolloInput: String
    let failed: Bool
    let error: String

    init(event: JobEvent, fallbackMode: MasteringMode, failed: Bool = false) {
        mode = event.masteringMode.flatMap(MasteringMode.init(rawValue:)) ?? fallbackMode
        restoreStatus = event.restoreStatus ?? (failed ? "failed" : "")
        fallbackReason = event.fallbackReason ?? ""
        apolloApplied = event.apolloApplied ?? false
        apolloInput = event.apolloInput ?? ""
        self.failed = failed
        error = failed ? (event.message ?? "") : ""
    }

    var apolloText: String {
        guard apolloApplied else { return "OFF" }
        return apolloInput == "reduced" ? "軽減後の音声" : "原音"
    }

    var statusLine: String {
        if failed {
            let reason = error.isEmpty ? "書き出せませんでした" : error
            return "\(mode.name): 失敗 — \(reason)"
        }
        guard mode == .restore else { return "\(mode.name) ・ Apollo: \(apolloText)" }
        let state: String
        switch restoreStatus {
        case "reduced": state = "軽減あり"
        case "off": state = "全区間見送り"
        case "fallback":
            state = "標準に戻して保存" + (fallbackReason.isEmpty ? "" : "（\(fallbackReason)）")
        default: state = restoreStatus.isEmpty ? "処理済み" : restoreStatus
        }
        return "\(mode.name): \(state) ・ Apollo: \(apolloText)"
    }
}

enum Correction: String, CaseIterable, Identifiable {
    case none, natural, strong, maximum
    var id: String { rawValue }
    var name: String {
        switch self {
        case .none: "補正なし"
        case .natural: "自然補正"
        case .strong: "強め補正"
        case .maximum: "最高補正"
        }
    }
    var caption: String {
        switch self {
        case .none: "高域補正をしない"
        case .natural: "声の明るさを残す"
        case .strong: "耳に刺さる音を抑える"
        case .maximum: "高域を最も強く抑える"
        }
    }
    func advice(deHarsh: DeHarsh, masteringMode: MasteringMode = .standard,
                apollo: Bool = false, highpass: Bool = false) -> String {
        switch self {
        case .none:
            var steps: [String] = []
            if masteringMode == .restore { steps.append("ノイズ軽減") }
            if apollo { steps.append("AI 帯域復元（Apollo）") }
            if highpass { steps.append("30 Hz 以下の軽減") }
            if deHarsh != .off { steps.append("自動トゲ抜き（\(deHarsh.name)）") }
            steps.append("音量調整")
            return "高域補正を通さず、" + steps.joined(separator:"・") + "を行います。"
        case .maximum:
            let prefix = masteringMode == .restore ? "ノイズ軽減のあと、" : ""
            return deHarsh == .extreme
                ? prefix+"最高補正＋トゲ抜き「極」は高域を非常に強く抑えます。こもりを確認してください。"
                : prefix+"最高補正は声やシンバルがこもって聴こえる場合があります。"
        default:
            return (masteringMode == .restore ? "ノイズ軽減のあと、" : "")+"高音のざらつきが気になるときは、強め補正を試してください。"
        }
    }
    var tint: Color {
        switch self {
        case .none: Color(red:0.68,green:0.73,blue:0.83)
        case .natural: Color(red:0.39,green:0.91,blue:0.73)
        case .strong: Color(red:1,green:0.72,blue:0.42)
        case .maximum: Color(red:1,green:0.56,blue:0.62)
        }
    }
}

enum ComparisonAxis: String, CaseIterable, Identifiable, Sendable {
    case correction
    case deHarsh = "deharsh"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .correction: "補正の強さ"
        case .deHarsh: "トゲ抜き"
        }
    }
}

struct SourceScan: Sendable {
    var files: [URL] = []
    var warnings: [String] = []
    static let formats: Set<String> = ["m4a","flac","wav","wave","aif","aiff","aifc","aac","mp3","ogg","opus","caf"]
    static func scan(_ urls: [URL],root:URL) -> SourceScan {
        let fs=FileManager.default
        let omitted=Set(["output","analysis","Library"].map { root.appending(path:$0).standardizedFileURL.path })
        var result=SourceScan()
        var seen=Set<String>()
        func walk(_ url:URL,top:Bool) {
            if Task.isCancelled { return }
            do {
                let details=try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey])
                if details.isSymbolicLink == true { return }
                if details.isDirectory == true {
                    if !top && (omitted.contains(url.standardizedFileURL.path) || url.pathExtension=="app" ||
                        url.lastPathComponent.range(of:#"^\d{4}-\d{2}-\d{2} \d{6} ((自然|強め|最高)補正|補正なし)"#,options:.regularExpression) != nil) { return }
                    let contents=try fs.contentsOfDirectory(at:url,includingPropertiesForKeys:[.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])
                    for item in contents.sorted(by:{$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}) {
                        walk(item,top:false)
                    }
                } else if details.isRegularFile == true && formats.contains(url.pathExtension.lowercased()) {
                    if seen.insert(url.standardizedFileURL.path).inserted { result.files.append(url) }
                } else if top { result.warnings.append(url.lastPathComponent+"　対応していない形式です") }
            } catch { result.warnings.append(url.lastPathComponent+"　"+error.localizedDescription) }
        }
        for url in urls { walk(url.resolvingSymlinksInPath(),top:true) }
        return result
    }
}

@MainActor @Observable final class ExportSession {
    enum Reference {
        case none, measuring, measured(String, Double), failed(String)
        var target: Double? {
            if case let .measured(_,level)=self { return min(level,-8) }
            return nil
        }
    }
    static let cdTarget = -10.0
    private(set) var reference = Reference.none
    var measuring: Bool {
        if case .measuring=reference { return true }
        return false
    }
    var canExport: Bool {
        if case .failed=reference { return false }
        return !locked && !measuring && !selected.isEmpty && (!apollo || addon.isInstalled)
    }
    let root: URL
    var source: [URL] = []
    var files: [URL] = []
    var selected = Set<URL>()
    var destination: URL
    @ObservationIgnored private let defaults: UserDefaults
    let addon: ApolloAddon
    static let formats = ["alac","wav","flac","mp3"]
    static let protectedDestinationMessage = "アプリのデータフォルダ（試聴ライブラリ・analysis・Apollo）は保存先にできません。別のフォルダを選んでください。"
    var masteringMode: MasteringMode = .standard {
        didSet {
            defaults.set(masteringMode.rawValue,forKey:"exportMasteringMode")
            if oldValue != masteringMode,busy == false,scanning == false,measuring == false,addon.isDownloading == false {
                reset()
            }
        }
    }
    var setting: Correction { didSet { defaults.set(setting.rawValue,forKey:"exportCorrection") } }
    var deHarsh: DeHarsh { didSet { defaults.set(deHarsh.rawValue,forKey:"exportDeHarsh") } }
    var apollo: Bool { didSet { defaults.set(apollo,forKey:"exportApollo") } }
    var target: Double {
        didSet {
            if target != Self.cdTarget { reference = .none }
            defaults.set(target,forKey:"exportTarget")
        }
    }
    // Per session, so a one-off compilation never changes future album exports.
    var matchSelection = false
    private(set) var matchedLevel: Double?
    var highpass: Bool { didSet { defaults.set(highpass,forKey:"exportHighpass") } }
    var format: String { didSet { defaults.set(format,forKey:"exportFormat") } }
    var isDefault: Bool { masteringMode == .standard && setting == .natural && deHarsh == .off && !apollo && target == -17.5 && !highpass && !matchSelection && format == "alac" }
    func restoreDefaults() {
        guard !busy,!measuring,!addon.isDownloading else { return }
        masteringMode = .standard
        setting = .natural
        deHarsh = .off
        apollo = false
        target = -17.5
        format = "alac"
        matchSelection = false
        highpass = false
        reset()
    }
    static func summary(_ event:JobEvent) -> String? {
        guard let message=event.message, let reduction=event.reduction, reduction>=0.1 else { return event.message }
        return message + String(format:" · GR %.1f dB",reduction)
    }
    var results = [URL:String]()
    private(set) var outcomes = [URL:TrackOutcome]()
    private(set) var runMode: MasteringMode?
    var active = Set<URL>()
    var belowTarget = 0
    var scanning = false
    var busy = false
    var stopping = false
    var progress = 0.0
    var current: URL?
    var phase = ""
    var message = ""
    var result: URL?
    var written = [URL:URL]()
    var failures = [URL:String]()
    var issues: [String] = []
    private var scanWarnings: [String] = []
    private var job: ImportJob?
    private var scanTask: Task<SourceScan,Never>?
    private var generation=0
    private var started=false
    var locked: Bool { busy || scanning || addon.isDownloading }
    var sourceTitle: String {
        if source.count==1 { return source[0].lastPathComponent }
        return source.isEmpty ? "曲またはフォルダを選択" : "\(source.count) 項目を選択"
    }
    var sourcePath: String {
        if source.count==1 { return source[0].path }
        return source.isEmpty ? "複数の曲やフォルダをドロップできます" : source.map(\.lastPathComponent).joined(separator:"  ·  ")
    }
    init(root:URL=Storage.music, defaults:UserDefaults = .standard, addon:ApolloAddon? = nil) {
        self.root=root
        self.defaults=defaults
        let resolvedAddon=addon ?? ApolloAddon()
        self.addon=resolvedAddon
        setting=Correction(rawValue:defaults.string(forKey:"exportCorrection") ?? "") ?? .natural
        deHarsh=DeHarsh(rawValue:defaults.string(forKey:"exportDeHarsh") ?? "") ?? .off
        apollo=resolvedAddon.isInstalled && defaults.bool(forKey:"exportApollo")
        let savedTarget=defaults.double(forKey:"exportTarget")
        target=[-14,Self.cdTarget].contains(savedTarget) ? savedTarget : -17.5
        highpass=defaults.bool(forKey:"exportHighpass")
        let saved=defaults.string(forKey:"exportFormat") ?? ""
        format=Self.formats.contains(saved) ? saved : "alac"
        masteringMode=MasteringMode(rawValue:defaults.string(forKey:"exportMasteringMode") ?? "") ?? .standard
        let fallback=root.appending(path:"output",directoryHint:.isDirectory)
        if let saved=defaults.url(forKey:"masterDestination"),
           !AppDataSafety.isProtectedDestination(saved,addonRoot:resolvedAddon.root,addonFolder:resolvedAddon.folderURL) {
            destination=saved
        } else {
            destination=fallback
            if defaults.object(forKey:"masterDestination") != nil {
                defaults.removeObject(forKey:"masterDestination")
            }
        }
    }
    func initialScan() {
        guard !started else { return }
        started=true
        let input=defaults.url(forKey:"lastInputFolder") ?? root.appending(path:"input",directoryHint:.isDirectory)
        if FileManager.default.fileExists(atPath:input.path) { load([input]) }
    }
    func reset() {
        phase=""
        result=nil
        message=""
        progress=0
        current=nil
        results=[:]
        outcomes=[:]
        runMode=nil
        active=[]
        belowTarget=0
        matchedLevel=nil
        written=[:]
        failures=[:]
        issues=scanWarnings
    }
    func load(_ items:[URL],adding:Bool=false) {
        guard !busy, !items.isEmpty else { return }
        started=true
        let previousFiles=adding ? files : []
        let previousSelection=adding ? selected : []
        source=adding ? source+items.filter { !source.contains($0) } : items
        if !adding, root == Storage.music, items.count==1, let url=items.first,
           (try? url.resourceValues(forKeys:[.isDirectoryKey]))?.isDirectory==true {
            defaults.set(url,forKey:"lastInputFolder")
        }
        if !adding { scanWarnings=[] }
        reset()
        files=[]
        selected=[]
        scanning=true
        generation+=1
        let number=generation
        scanTask?.cancel()
        let task=Task.detached(priority:.userInitiated) { [root] in SourceScan.scan(items,root:root) }
        scanTask=task
        Task {
            let scan=await task.value
            guard number==generation else { return }
            let oldPaths=Set(previousFiles.map { $0.standardizedFileURL.path })
            let additions=scan.files.filter { !oldPaths.contains($0.standardizedFileURL.path) }
            files=previousFiles+additions
            selected=previousSelection.union(additions)
            scanWarnings+=scan.warnings
            issues=scanWarnings
            if files.isEmpty { message="対応する曲がありません。インプット元を変更してください。" }
            scanning=false
        }
    }
    func chooseSource() { chooseSource(adding:false) }
    func chooseSource(adding:Bool) {
        guard !busy, !addon.isDownloading else { return }
        let panel=NSOpenPanel()
        panel.canChooseFiles=true
        panel.canChooseDirectories=true
        panel.allowsMultipleSelection=true
        panel.prompt=adding ? "追加" : "選択"
        panel.message="曲またはフォルダを選択してください。選択後に対象曲を絞り込めます。"
        panel.allowedContentTypes=[.audio,.folder]+SourceScan.formats.compactMap { UTType(filenameExtension:$0) }
        if let first=source.first { panel.directoryURL=first.deletingLastPathComponent() }
        panel.begin { if $0 == .OK { self.load(panel.urls,adding:adding) } }
    }
    func chooseDestination() {
        guard !busy, !addon.isDownloading else { return }
        let panel=NSOpenPanel()
        panel.canChooseFiles=false
        panel.canChooseDirectories=true
        panel.canCreateDirectories=true
        panel.directoryURL=FileManager.default.fileExists(atPath:destination.path) ? destination : URL.musicDirectory
        panel.prompt="ここに書き出す"
        panel.message="選んだフォルダ内に、日時・補正名・目標音量・形式ごとに新しいフォルダを作成します。"
        panel.begin { result in
            guard result == .OK, let url=panel.url else { return }
            guard !AppDataSafety.isProtectedDestination(url,addonRoot:self.addon.root,addonFolder:self.addon.folderURL) else {
                self.reset()
                self.message=Self.protectedDestinationMessage
                self.issues.append(self.message)
                return
            }
            self.destination=url
            self.defaults.set(url,forKey:"masterDestination")
            self.reset()
        }
    }
    func chooseReference() {
        let panel=NSOpenPanel()
        panel.prompt="音量を測定"
        panel.message="CDから取り込んだ曲など、音量の基準にするファイルを1曲選んでください。"
        panel.allowedContentTypes=[.audio]+SourceScan.formats.compactMap { UTType(filenameExtension:$0) }
        panel.begin { result in
            if result == .OK,let url=panel.url { self.measureReference(url) }
        }
    }
    func measureReference(_ file:URL) {
        guard !busy,!measuring,!addon.isDownloading,target==Self.cdTarget else { return }
        reset()
        reference = .measuring
        Task {
            var result = Reference.failed("基準曲の音量を測定できません。")
            do {
                try await ImportJob(root:root).run([file.path],known:[],measureOnly:true) { event in
                    if event.kind=="measured",let level=event.lufs {
                        result = level >= -30 ? .measured(file.lastPathComponent,level) : .failed("−30 LUFS 以上の基準曲を選んでください。")
                    } else if event.kind=="failed",let message=event.message {
                        result = .failed(message)
                    }
                }
            } catch { result = .failed(error.localizedDescription) }
            if measuring { reference=result }
        }
    }
    func clearReference() {
        guard !busy,!measuring,!addon.isDownloading else { return }
        reference = .none
        reset()
    }
    func start() {
        guard canExport else { return }
        let list=files.filter { selected.contains($0) }
        guard !list.isEmpty else { return }
        reset()
        guard !AppDataSafety.isProtectedDestination(destination,addonRoot:addon.root,addonFolder:addon.folderURL) else {
            message=Self.protectedDestinationMessage
            issues.append(message)
            return
        }
        let mode=masteringMode
        runMode=mode
        let manager=FileManager.default
        if destination.standardizedFileURL.path == root.appending(path:"output").path {
            do { try manager.createDirectory(at:destination,withIntermediateDirectories:true) }
            catch { issues.append(error.localizedDescription);return }
        }
        guard manager.isWritableFile(atPath:destination.path) else {
            message="保存できません。アウトプット先を変更してください。"
            return
        }
        let work=ImportJob(root:root)
        job=work
        busy=true
        stopping=false
        phase="書き出しの準備中…"
        Task {
            defer { self.busy=false;self.job=nil; self.current=nil; self.active=[] }
            var cancelled=false
            do {
                let goal=reference.target ?? target
                try await work.run(list.map(\.path),known:[],destination:destination,preset:setting.rawValue,deHarsh:deHarsh.rawValue,
                                   target:target,highpass:highpass,format:format,referenceLUFS:reference.target,apollo:apollo,
                                   libraryRoot:addon.root,matchSelection:matchSelection && list.count>1,
                                   masteringMode:mode.rawValue) { event in
                    let n=event.index ?? 0
                    let original=list.indices.contains(n-1) ? list[n-1] : nil
                    self.progress=event.progress ?? self.progress
                    switch event.kind {
                    case "start": if let key=event.key { self.result=URL(filePath:key,directoryHint:.isDirectory) }
                    case "prepared":
                        if let original { self.active.remove(original) }
                        if self.current==original { self.current=self.active.first }
                        self.phase="全曲の音量を確認中…"
                    case "matched":
                        self.matchedLevel=event.lufs
                    case "progress":
                        if let original { self.active.insert(original) }
                        if self.current == nil { self.current=original }
                        if let message=event.message,message.hasPrefix("帯域") || message.hasPrefix("選んだ曲") || message.hasPrefix("ノイズ軽減") {
                            self.phase=message
                        } else {
                            self.phase="完了 \(self.written.count+self.failures.count) / \(list.count) 曲　処理中 \(self.active.count) 曲"
                        }
                    case "saved":
                        if let original,let file=event.key {
                            self.written[original]=URL(filePath:file)
                            self.results[original]=Self.summary(event)
                            self.outcomes[original]=TrackOutcome(event:event,fallbackMode:mode)
                            if let level=event.lufs,level<goal-0.25 { self.belowTarget+=1 }
                        }
                    case "failed":
                        let info=event.message ?? "書き出せませんでした"
                        self.issues.append((event.name ?? "")+"　"+info)
                        if let original {
                            self.failures[original]=info
                            self.outcomes[original]=TrackOutcome(event:event,fallbackMode:self.runMode ?? mode,failed:true)
                        }
                    case "stopped": cancelled=true
                    default: break
                    }
                    if let original,event.kind=="saved" || event.kind=="failed" {
                        self.active.remove(original)
                        if self.current==original { self.current=self.active.first }
                    }
                }
            } catch { issues.append(error.localizedDescription) }
            if written.isEmpty { result=nil }
            var summary=(cancelled ? "中止しました　" : "")+"\(written.count) / \(list.count) 曲を書き出しました"
            if let matchedLevel,!written.isEmpty {
                summary+=String(format:"　共通 %.1f LUFS",matchedLevel)
            } else if belowTarget>0 { summary+="　目標未満 \(belowTarget) 曲" }
            if mode == .restore {
                let saved=list.compactMap { self.outcomes[$0] }.filter { !$0.failed && $0.mode == .restore }
                let reduced=saved.filter { $0.restoreStatus == "reduced" }.count
                let off=saved.filter { $0.restoreStatus == "off" }.count
                let fallback=saved.filter { $0.restoreStatus == "fallback" }.count
                var parts:[String]=[]
                if reduced>0 { parts.append("軽減あり \(reduced)") }
                if off>0 { parts.append("全区間見送り \(off)") }
                if fallback>0 { parts.append("標準に戻して保存 \(fallback)") }
                if !failures.isEmpty { parts.append("失敗 \(failures.count)") }
                if !parts.isEmpty { summary+="　"+parts.joined(separator:" ・ ") }
            } else if !failures.isEmpty {
                summary+="　失敗 \(failures.count) 曲"
            }
            message="\(mode.name)　"+summary
        }
    }
    func stop() {
        guard let job else { return }
        do { try Data().write(to:job.marker); stopping=true }
        catch { issues.append(error.localizedDescription) }
    }

    func startApolloDownload() {
        guard !busy, !scanning, !measuring, !addon.isInstalled, !addon.isDownloading else { return }
        addon.beginInstall()
    }

    func deleteApolloAddon() {
        guard !busy, !addon.isDownloading else { return }
        if AppDataSafety.containsExportedWorks(in:addon.folderURL) {
            message="Apollo フォルダに書き出した作品が含まれるため削除できません。作品を別の場所へ移してください。"
            issues.append(message)
            return
        }
        addon.delete()
        if !addon.isInstalled { apollo = false }
        reset()
    }
}
