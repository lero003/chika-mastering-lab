import SwiftUI
import UniformTypeIdentifiers
import CoreFoundation

enum TrackOptionState {
    case applied, skipped, paused, reverted, failed, notEvaluated

    var label: String {
        switch self {
        case .applied: "適用"
        case .skipped: "見送り"
        case .paused: "休止"
        case .reverted: "通常処理に復帰"
        case .failed: "失敗"
        case .notEvaluated: "未評価"
        }
    }

}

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
    private struct OptionName: Sendable {
        let key: String
        let label: String
        let applied: String
        let skipped: String
        let paused: String
    }

    private static let optionNames: [OptionName] = [
        OptionName(key:"sideClarity", label:"左右の滲み",
                   applied:"左右の滲みを抑制", skipped:"左右の滲み見送り", paused:"左右の滲み休止"),
        OptionName(key:"upperSide", label:"超高域の広がり",
                   applied:"超高域の広がりを調整", skipped:"超高域の広がり見送り", paused:"超高域の広がり休止"),
        OptionName(key:"preserveAir", label:"高域の抜け",
                   applied:"高域の抜けを保持", skipped:"高域の抜け見送り", paused:"高域の抜け休止"),
        OptionName(key:"presence", label:"中高域の濁り",
                   applied:"中高域の濁りを抑制", skipped:"中高域の濁り見送り", paused:"中高域の濁り休止"),
        OptionName(key:"body", label:"中低域の厚み",
                   applied:"中低域の厚みを補正", skipped:"中低域の厚み見送り", paused:"中低域の厚み休止"),
        OptionName(key:"localizedApollo", label:"Apollo限定",
                   applied:"Apolloを欠けた高域に限定", skipped:"Apollo限定を見送り", paused:"Apollo限定休止"),
        OptionName(key:"stemRepair", label:"2ステム補正",
                   applied:"歌と伴奏を分けて補正", skipped:"2ステム補正を見送り", paused:"2ステム補正休止"),
    ]

    let mode: MasteringMode
    let restoreStatus: String
    let fallbackReason: String
    let apolloRequested: Bool
    let apolloApplied: Bool
    let apolloInferenceExecuted: Bool
    let apolloInput: String
    let restoreOptions: RestoreOptionsEvent?
    let failed: Bool
    let error: String

    init(event: JobEvent, fallbackMode: MasteringMode, failed: Bool = false) {
        mode = event.masteringMode.flatMap(MasteringMode.init(rawValue:)) ?? fallbackMode
        restoreStatus = event.restoreStatus ?? (failed ? "failed" : "")
        fallbackReason = event.fallbackReason ?? ""
        apolloRequested = event.apolloRequested ?? false
        apolloApplied = event.apolloApplied ?? false
        apolloInferenceExecuted = event.apolloInferenceExecuted
            ?? event.restoreOptions?.localizedApollo?.inferenceExecuted
            ?? apolloApplied
        apolloInput = event.apolloInput ?? ""
        restoreOptions = event.restoreOptions
        self.failed = failed
        error = failed ? (event.message ?? "") : ""
    }

    var apolloText: String {
        if let localized = restoreOptions?.localizedApollo, localized.requested == true {
            if restoreStatus == "fallback" {
                return apolloApplied ? "Apollo: 通常使用（限定は休止）" : "Apollo: OFF"
            }
            if localized.inferenceExecuted == true {
                return localized.applied == true ? "Apollo限定: 適用" : "Apollo限定: 見送り"
            }
            return apolloRequested ? "Apollo限定: 未実行" : "Apollo: OFF"
        }
        return apolloApplied ? "Apollo: 使用" : "Apollo: OFF"
    }

    var hasRestoreOptionRecord: Bool { restoreOptions != nil }
    var requestedOptionCount: Int? {
        guard let restoreOptions else { return nil }
        return restoreOptions.requestedOptions.count
    }
    var appliedOptionCount: Int {
        guard let restoreOptions else { return 0 }
        return restoreOptions.requestedOptions.filter { $0.event.applied == true }.count
    }
    private static let revertedReasons: Set<String> = [
        "runtime-failed", "runtime-launch-failed", "output-missing", "decode-failed",
        "length-mismatch", "invalid-audio", "abnormal-peak", "resynthesis-residual",
        "remix-correlation", "polarity", "channel-swap", "delay", "delay-unmeasurable",
        "separation-leak", "level-balance",
    ]
    func optionState(for key: String, event: RestoreOptionEvent) -> TrackOptionState {
        if failed {
            return event.reason == "failed" ? .failed : .notEvaluated
        }
        if event.reason == "restore-fallback"
            || (restoreStatus == "fallback" && event.applied != true) {
            return .paused
        }
        if event.applied == true { return .applied }
        if event.reason == "failed" { return .failed }
        if key == "stemRepair", let reason = event.reason,
           Self.revertedReasons.contains(reason) {
            return .reverted
        }
        if event.reason == nil || event.reason == ""
            || event.reason == "not-processed" || event.reason == "not-run" {
            return .notEvaluated
        }
        return .skipped
    }

    private var requestedEntries: [(OptionName, RestoreOptionEvent)] {
        guard let restoreOptions else { return [] }
        let events = Dictionary(uniqueKeysWithValues: restoreOptions.requestedOptions.map { ($0.key, $0.event) })
        return Self.optionNames.compactMap { name in
            guard let event = events[name.key] else { return nil }
            return (name, event)
        }
    }

    var sideClarity: RestoreOptionEvent? { restoreOptions?.sideClarity }
    var sideClarityRequested: Bool { sideClarity?.requested == true }
    var sideClarityApplied: Bool { sideClarity?.applied == true }

    var restoreOptionText: String {
        let events = Dictionary(uniqueKeysWithValues:
            (restoreOptions?.requestedOptions ?? []).map { ($0.key, $0.event) })
        guard let event = events["sideClarity"] else { return "" }
        if event.applied == true { return "左右の滲みを抑制" }
        if restoreStatus == "fallback" { return "左右の滲み休止" }
        return "左右の滲み見送り"
    }

    var restoreOptionDetail: String? {
        guard let sideClarity, !sideClarityApplied else { return nil }
        let text = sideClarity.reasonText ?? ""
        return text.isEmpty ? nil : text
    }

    var restoreOptionDetails: [String] {
        requestedEntries.compactMap { name, event in
            guard event.applied != true else { return nil }
            let text = event.reasonText ?? ""
            return text.isEmpty ? nil : "\(name.label): \(text)"
        }
    }

    var requestedRestoreOptionKeys: [String] {
        requestedEntries.map { $0.0.key }
    }

    func restoreOptionApplied(_ key: String) -> Bool {
        requestedEntries.first(where: { $0.0.key == key })?.1.applied == true
    }

    var restoreOptionStatuses: [String] {
        requestedEntries.map { name, event in
            if event.applied == true { return name.applied }
            if restoreStatus == "fallback" { return name.paused }
            return name.skipped
        }
    }

    var statusLine: String {
        if failed {
            let reason = error.isEmpty ? "書き出せませんでした" : error
            return "\(mode.name): 失敗 — \(reason)"
        }
        guard mode == .restore else { return "\(mode.name) ・ \(apolloText)" }
        let state: String
        switch restoreStatus {
        case "reduced": state = "軽減あり"
        case "off": state = "全区間見送り"
        case "fallback":
            state = "標準に戻して保存" + (fallbackReason.isEmpty ? "" : "（\(fallbackReason)）")
        default: state = restoreStatus.isEmpty ? "処理済み" : restoreStatus
        }
        var line = "\(mode.name): \(state) ・ \(apolloText)"
        let statuses = restoreOptionStatuses
        if !statuses.isEmpty { line += " ・ " + statuses.joined(separator: " ・ ") }
        return line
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
    enum CompletionState: Equatable {
        case idle, completed, partial, cancelled, failed
    }
    enum Reference {
        case none, measuring, measured(String, Double), failed(String)
        var target: Double? {
            if case let .measured(_,level)=self { return min(level,-8) }
            return nil
        }
    }
    static let cdTarget = -10.0
    static let defaultTarget = -14.0
    static let defaultHighpass = true
    static let defaultMatchSelection = true
    static let defaultDeHarsh = DeHarsh.gentle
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
    let stemAddon: StemAddon
    static let formats = ["alac","wav","flac","mp3"]
    static let protectedDestinationMessage = "アプリのデータフォルダ（試聴ライブラリ・analysis・追加アドオン）は保存先にできません。別のフォルダを選んでください。"
    var masteringMode: MasteringMode = .standard {
        didSet {
            defaults.set(masteringMode.rawValue,forKey:"exportMasteringMode")
            if oldValue != masteringMode,busy == false,scanning == false,measuring == false,
               addon.isDownloading == false,stemAddon.isDownloading == false {
                reset()
            }
        }
    }
    var setting: Correction { didSet { defaults.set(setting.rawValue,forKey:"exportCorrection") } }
    var deHarsh: DeHarsh {
        didSet {
            defaults.set(deHarsh.rawValue,forKey:"exportDeHarsh")
            if deHarsh != .off { deHarshStrength = deHarsh }
        }
    }
    /// The last non-OFF strength. Turning the switch off keeps this value so
    /// turning it back on restores exactly what the user had selected.
    private(set) var deHarshStrength: DeHarsh {
        didSet { defaults.set(deHarshStrength.rawValue,forKey:"exportDeHarshStrength") }
    }
    var apollo: Bool { didSet { defaults.set(apollo,forKey:"exportApollo") } }
    var target: Double {
        didSet {
            if target != Self.cdTarget { reference = .none }
            defaults.set(target,forKey:"exportTarget")
        }
    }
    /// Applies to the complete checked selection, even when tracks come from
    /// different albums. The preference is restored on the next launch.
    var matchSelection: Bool {
        didSet { defaults.set(matchSelection,forKey:"exportMatchSelection") }
    }
    /// Export-only correction for an abrupt loudness step inside one track.
    /// Missing, legacy and non-Boolean stored values are OFF.
    var intraTrackLevel: Bool {
        didSet {
            defaults.set(intraTrackLevel,forKey:"exportIntraTrackLevel")
            if oldValue != intraTrackLevel,busy == false,scanning == false,measuring == false,
               addon.isDownloading == false,stemAddon.isDownloading == false {
                reset()
            }
        }
    }
    /// Stored preference for the first restore-beta option.  It is preserved
    /// while スタンダード is selected, and only sent to the engine in a
    /// restore-beta export.
    var sideClarity: Bool {
        didSet { persistRestoreOption(sideClarity,key:"exportSideClarity",old:oldValue) }
    }
    var upperSide: Bool {
        didSet { persistRestoreOption(upperSide,key:"exportUpperSide",old:oldValue) }
    }
    var preserveAir: Bool {
        didSet { persistRestoreOption(preserveAir,key:"exportPreserveAir",old:oldValue) }
    }
    var presence: Bool {
        didSet { persistRestoreOption(presence,key:"exportPresence",old:oldValue) }
    }
    var body: Bool {
        didSet { persistRestoreOption(body,key:"exportBody",old:oldValue) }
    }
    var localizedApollo: Bool {
        didSet { persistRestoreOption(localizedApollo,key:"exportLocalizedApollo",old:oldValue) }
    }
    var stemRepair: Bool {
        didSet { persistRestoreOption(stemRepair,key:"exportStemRepair",old:oldValue) }
    }
    var activeRestoreOptions: [String: Bool] {
        guard masteringMode == .restore else { return [:] }
        var options: [String: Bool] = [:]
        if sideClarity { options["sideClarity"] = true }
        if upperSide { options["upperSide"] = true }
        if preserveAir, deHarsh != .off { options["preserveAir"] = true }
        if presence { options["presence"] = true }
        if body { options["body"] = true }
        if localizedApollo, addon.isInstalled, apollo { options["localizedApollo"] = true }
        if stemRepair, stemAddon.isInstalled { options["stemRepair"] = true }
        return options
    }
    var activeRestoreOptionCount: Int { activeRestoreOptions.count }
    private(set) var matchedLevel: Double?
    var highpass: Bool { didSet { defaults.set(highpass,forKey:"exportHighpass") } }
    var format: String { didSet { defaults.set(format,forKey:"exportFormat") } }
    var effectiveTarget: Double { reference.target ?? target }
    var isDefault: Bool {
        masteringMode == .standard && setting == .natural && deHarsh == Self.defaultDeHarsh
            && deHarshStrength == Self.defaultDeHarsh && !apollo && target == Self.defaultTarget
            && highpass == Self.defaultHighpass && matchSelection == Self.defaultMatchSelection
            && !intraTrackLevel && !sideClarity && !upperSide && !preserveAir
            && !presence && !body && !localizedApollo && !stemRepair && format == "alac"
    }
    func restoreDefaults() {
        guard !controlsLocked else { return }
        masteringMode = .standard
        setting = .natural
        deHarshStrength = .gentle
        deHarsh = .gentle
        apollo = false
        target = Self.defaultTarget
        format = "alac"
        matchSelection = Self.defaultMatchSelection
        intraTrackLevel = false
        sideClarity = false
        upperSide = false
        preserveAir = false
        presence = false
        body = false
        localizedApollo = false
        stemRepair = false
        highpass = Self.defaultHighpass
        reset()
    }
    func setDeHarshEnabled(_ enabled: Bool) {
        if enabled {
            guard deHarsh == .off else { return }
            deHarsh = deHarshStrength
        } else {
            guard deHarsh != .off else { return }
            deHarshStrength = deHarsh
            deHarsh = .off
        }
    }
    func setDeHarshStrength(_ strength: DeHarsh) {
        guard strength != .off else {
            setDeHarshEnabled(false)
            return
        }
        deHarshStrength = strength
        if deHarsh != .off { deHarsh = strength }
    }
    static func signedLevel(_ value: Double) -> String {
        let number = value.rounded() == value ? String(format:"%.0f",abs(value)) : String(format:"%.1f",abs(value))
        return (value < 0 ? "−" : "+") + number
    }
    private static func storedBoolean(_ defaults: UserDefaults, _ key: String) -> Bool? {
        guard let value = defaults.object(forKey: key) else { return nil }
        guard CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }
    private func persistRestoreOption(_ value: Bool, key: String, old: Bool) {
        // Replacing the key first also repairs an old integer/string value
        // when the user explicitly toggles an option.
        defaults.removeObject(forKey: key)
        defaults.set(value, forKey: key)
        if old != value,
           busy == false, scanning == false, measuring == false,
           addon.isDownloading == false, stemAddon.isDownloading == false {
            reset()
        }
    }
    var appliedSettingChips: [String] {
        var chips:[String] = []
        if masteringMode == .restore { chips.append("リストア β") }
        chips.append(setting.name)
        if apollo { chips.append("Apollo") }
        if deHarsh != .off { chips.append("トゲ抜き \(deHarsh.name)") }
        if highpass { chips.append("低域低減") }
        chips.append(Self.signedLevel(effectiveTarget) + " LUFS")
        if matchSelection && selected.count >= 2 { chips.append("音量統一") }
        if intraTrackLevel { chips.append("曲内音量補正") }
        let restoreOptions=activeRestoreOptions
        if restoreOptions["sideClarity"] == true { chips.append("左右の滲み抑制") }
        if restoreOptions["upperSide"] == true { chips.append("超高域の広がり") }
        if restoreOptions["preserveAir"] == true { chips.append("高域の抜け") }
        if restoreOptions["presence"] == true { chips.append("中高域の濁り抑制") }
        if restoreOptions["body"] == true { chips.append("中低域の厚み") }
        if restoreOptions["localizedApollo"] == true { chips.append("Apollo限定") }
        if restoreOptions["stemRepair"] == true { chips.append("2ステム補正") }
        chips.append(format.uppercased())
        return chips
    }
    var qualityWarnings: [String] {
        var warnings:[String] = []
        if masteringMode == .restore {
            warnings.append("リストア β は、声や余韻が変わる場合があります。原音と聴き比べてください。")
        }
        if deHarsh == .extreme && (setting == .strong || setting == .maximum) {
            let label = setting == .maximum ? "最高補正" : "強め補正"
            warnings.append("\(label)＋トゲ抜き「極」は高域を非常に強く抑えます。こもりや抜けの悪化が気になるときは、補正を弱めるか、トゲ抜きの強さを下げてください。")
        } else if setting == .maximum {
            warnings.append(setting.advice(
                deHarsh:deHarsh,
                masteringMode:masteringMode,
                apollo:apollo,
                highpass:highpass
            ))
        } else if setting == .strong {
            warnings.append("強め補正は高域を強く抑えます。こもりが気になるときは自然補正へ戻してください。")
        } else if deHarsh == .extreme {
            warnings.append("トゲ抜き「極」は高域を最も強く抑えます。こもりが気になるときは一段階下げてください。")
        }
        return warnings
    }
    static func summary(_ event:JobEvent) -> String? {
        guard let message=event.message, let reduction=event.reduction, reduction>=0.1 else { return event.message }
        return message + String(format:" · GR %.1f dB",reduction)
    }
    var results = [URL:String]()
    private(set) var outcomes = [URL:TrackOutcome]()
    private(set) var runMode: MasteringMode?
    private(set) var wasCancelled = false
    private(set) var runTotal = 0
    private(set) var runError: String?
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
    private(set) var filesRevision = 0
    var completionState: CompletionState {
        if wasCancelled { return .cancelled }
        guard runMode != nil else { return .idle }
        if runError != nil { return .failed }
        if written.isEmpty { return .failed }
        if failures.isEmpty && runTotal > 0 && written.count >= runTotal { return .completed }
        return failures.isEmpty ? .failed : .partial
    }
    var locked: Bool {
        busy || scanning || addon.isDownloading || stemAddon.isDownloading || stemAddon.isVerifying
    }
    var controlsLocked: Bool { locked || measuring }
    var sourceTitle: String {
        if source.count==1 { return source[0].lastPathComponent }
        return source.isEmpty ? "曲またはフォルダを選択" : "\(source.count) 項目を選択"
    }
    var sourcePath: String {
        if source.count==1 { return source[0].path }
        return source.isEmpty ? "複数の曲やフォルダをドロップできます" : source.map(\.lastPathComponent).joined(separator:"  ·  ")
    }
    init(root:URL=Storage.music, defaults:UserDefaults = .standard,
         addon:ApolloAddon? = nil, stemAddon:StemAddon? = nil) {
        self.root=root
        self.defaults=defaults
        let resolvedAddon=addon ?? ApolloAddon()
        self.addon=resolvedAddon
        let resolvedStem=stemAddon ?? StemAddon(root:resolvedAddon.root)
        self.stemAddon=resolvedStem
        setting=Correction(rawValue:defaults.string(forKey:"exportCorrection") ?? "") ?? .natural
        let savedDeHarsh=DeHarsh(rawValue:defaults.string(forKey:"exportDeHarsh") ?? "")
        let savedStrength=DeHarsh(rawValue:defaults.string(forKey:"exportDeHarshStrength") ?? "")
        let lastStrength=savedStrength.flatMap { $0 == .off ? nil : $0 }
            ?? savedDeHarsh.flatMap { $0 == .off ? nil : $0 }
            ?? Self.defaultDeHarsh
        deHarshStrength=lastStrength
        deHarsh=savedDeHarsh ?? Self.defaultDeHarsh
        let savedApollo=(defaults.object(forKey:"exportApollo") as? NSNumber)?.boolValue ?? false
        apollo=resolvedAddon.isInstalled && savedApollo
        let savedTarget=(defaults.object(forKey:"exportTarget") as? NSNumber)?.doubleValue
        if let savedTarget,[-17.5,Self.defaultTarget,Self.cdTarget].contains(savedTarget) {
            target=savedTarget
        } else {
            target=Self.defaultTarget
        }
        highpass=(defaults.object(forKey:"exportHighpass") as? NSNumber)?.boolValue ?? Self.defaultHighpass
        let saved=defaults.string(forKey:"exportFormat") ?? ""
        format=Self.formats.contains(saved) ? saved : "alac"
        masteringMode=MasteringMode(rawValue:defaults.string(forKey:"exportMasteringMode") ?? "") ?? .standard
        matchSelection=(defaults.object(forKey:"exportMatchSelection") as? NSNumber)?.boolValue ?? Self.defaultMatchSelection
        intraTrackLevel=Self.storedBoolean(defaults,"exportIntraTrackLevel") ?? false
        sideClarity=Self.storedBoolean(defaults,"exportSideClarity") ?? false
        upperSide=Self.storedBoolean(defaults,"exportUpperSide") ?? false
        preserveAir=Self.storedBoolean(defaults,"exportPreserveAir") ?? false
        presence=Self.storedBoolean(defaults,"exportPresence") ?? false
        body=Self.storedBoolean(defaults,"exportBody") ?? false
        let storedLocalized=Self.storedBoolean(defaults,"exportLocalizedApollo") ?? false
        localizedApollo=resolvedAddon.isInstalled ? storedLocalized : false
        if !resolvedAddon.isInstalled,storedLocalized {
            defaults.set(false,forKey:"exportLocalizedApollo")
        }
        let storedStem=Self.storedBoolean(defaults,"exportStemRepair") ?? false
        // A startup SHA-256 check is asynchronous.  Preserve the saved
        // preference while it runs, but do not activate the option until the
        // installed phase is reached.
        let stemPending=resolvedStem.isInstalled||resolvedStem.isVerifying
        stemRepair=stemPending ? storedStem : false
        if !stemPending,storedStem {
            defaults.set(false,forKey:"exportStemRepair")
        }
        let fallback=root.appending(path:"output",directoryHint:.isDirectory)
        if let saved=defaults.url(forKey:"masterDestination"),
           !AppDataSafety.isProtectedDestination(
                saved,addonRoot:resolvedAddon.root,addonFolder:resolvedAddon.folderURL,
                extraAddonFolders:[resolvedStem.folderURL]) {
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
        wasCancelled=false
        runTotal=0
        runError=nil
        active=[]
        belowTarget=0
        matchedLevel=nil
        written=[:]
        failures=[:]
        issues=scanWarnings
    }
    /// Selection changes clear the previous result, but must wait for the
    /// same controls as every other input/setup action (including both model
    /// verification states and active processing).
    func toggleSelection(_ url: URL) {
        guard !controlsLocked else { return }
        reset()
        if selected.contains(url) { selected.remove(url) } else { selected.insert(url) }
    }
    func load(_ items:[URL],adding:Bool=false) {
        guard !controlsLocked, !items.isEmpty else { return }
        started=true
        filesRevision += 1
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
        guard !controlsLocked else { return }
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
        guard !controlsLocked else { return }
        let panel=NSOpenPanel()
        panel.canChooseFiles=false
        panel.canChooseDirectories=true
        panel.canCreateDirectories=true
        panel.directoryURL=FileManager.default.fileExists(atPath:destination.path) ? destination : URL.musicDirectory
        panel.prompt="ここに書き出す"
        panel.message="選んだフォルダ内に、日時・補正名・目標音量・形式ごとに新しいフォルダを作成します。"
        panel.begin { result in
            guard result == .OK, let url=panel.url else { return }
            guard !AppDataSafety.isProtectedDestination(
                url,addonRoot:self.addon.root,addonFolder:self.addon.folderURL,
                extraAddonFolders:[self.stemAddon.folderURL]) else {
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
        guard !controlsLocked else { return }
        let panel=NSOpenPanel()
        panel.prompt="音量を測定"
        panel.message="CDから取り込んだ曲など、音量の基準にするファイルを1曲選んでください。"
        panel.allowedContentTypes=[.audio]+SourceScan.formats.compactMap { UTType(filenameExtension:$0) }
        panel.begin { result in
            if result == .OK,let url=panel.url { self.measureReference(url) }
        }
    }
    func measureReference(_ file:URL) {
        guard !controlsLocked,target==Self.cdTarget else { return }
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
        guard !controlsLocked else { return }
        reference = .none
        reset()
    }
    func start() {
        guard canExport else { return }
        let list=files.filter { selected.contains($0) }
        guard !list.isEmpty else { return }
        reset()
        guard !AppDataSafety.isProtectedDestination(
            destination,addonRoot:addon.root,addonFolder:addon.folderURL,
            extraAddonFolders:[stemAddon.folderURL]) else {
            message=Self.protectedDestinationMessage
            issues.append(message)
            return
        }
        let mode=masteringMode
        let restoreOptions=activeRestoreOptions
        runMode=mode
        runTotal=list.count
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
                                   masteringMode:mode.rawValue,intraTrackLevel:intraTrackLevel,
                                   restoreOptions:restoreOptions) { event in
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
                        if let message=event.message,
                           message.hasPrefix("帯域") || message.hasPrefix("選んだ曲")
                            || message.hasPrefix("ノイズ軽減") || message.hasPrefix("左右の滲み")
                            || message.hasPrefix("超高域") || message.hasPrefix("中高域")
                            || message.hasPrefix("中低域") || message.hasPrefix("歌と伴奏")
                            || message.hasPrefix("伴奏") || message.hasPrefix("Apolloを欠けた") {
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
            } catch {
                let info=error.localizedDescription
                runError=info
                issues.append(info)
            }
            wasCancelled=cancelled
            if written.isEmpty { result=nil }
            var summary=(cancelled ? "中止しました　" : "")+"\(written.count) / \(list.count) 曲を書き出しました"
            if cancelled {
                summary+="　未処理 \(max(0,list.count-written.count-failures.count)) 曲"
            }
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
                let optionNames: [(String,String,String)] = [
                    ("sideClarity","滲み抑制","滲み見送り"),
                    ("upperSide","超高域調整","超高域見送り"),
                    ("preserveAir","高域の抜け保持","高域の抜け見送り"),
                    ("presence","中高域の濁り抑制","中高域の濁り見送り"),
                    ("body","中低域の厚み補正","中低域の厚み見送り"),
                    ("localizedApollo","Apollo限定","Apollo限定見送り"),
                    ("stemRepair","2ステム補正","2ステム補正見送り"),
                ]
                for (key, appliedLabel, skipLabel) in optionNames {
                    let requested=saved.filter { $0.requestedRestoreOptionKeys.contains(key) }.count
                    guard requested>0 else { continue }
                    let applied=saved.filter { $0.restoreOptionApplied(key) }.count
                    parts.append("\(appliedLabel) \(applied)")
                    if applied < requested {
                        parts.append("\(skipLabel) \(requested-applied)")
                    }
                }
                if !failures.isEmpty { parts.append("失敗 \(failures.count)") }
                if !parts.isEmpty { summary+="　"+parts.joined(separator:" ・ ") }
            } else if !failures.isEmpty {
                summary+="　失敗 \(failures.count) 曲"
            }
            if let runError {
                summary+="　処理エラー: \(runError)"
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
        guard !busy, !scanning, !measuring, !addon.isInstalled, !addon.isDownloading,
              !stemAddon.isDownloading, !stemAddon.isVerifying else { return }
        addon.beginInstall()
    }

    func deleteApolloAddon(queueBusy: Bool = false) {
        guard !busy, !addon.isDownloading, !stemAddon.isDownloading,
              !stemAddon.isVerifying, !queueBusy else { return }
        if AppDataSafety.containsExportedWorks(in:addon.folderURL) {
            message="Apollo フォルダに書き出した作品が含まれるため削除できません。作品を別の場所へ移してください。"
            issues.append(message)
            return
        }
        addon.delete()
        if !addon.isInstalled {
            apollo = false
            localizedApollo = false
        }
        reset()
    }

    func startStemDownload() {
        guard !busy, !scanning, !measuring, !stemAddon.isInstalled,
              !stemAddon.isDownloading, !stemAddon.isVerifying,
              !addon.isDownloading else { return }
        stemAddon.beginInstall()
    }

    /// Called when the background startup verification settles.  A failed
    /// verification must not leave a saved ON value active, while a
    /// successful one keeps the saved value and enables the option.
    func reconcileStemVerification() {
        guard !stemAddon.isVerifying, !stemAddon.isDownloading else { return }
        if !stemAddon.isInstalled && stemRepair {
            stemRepair = false
        }
    }

    func deleteStemAddon(queueBusy: Bool = false) {
        guard !busy, !addon.isDownloading, !stemAddon.isDownloading,
              !stemAddon.isVerifying, !queueBusy else { return }
        if AppDataSafety.containsExportedWorks(in:stemAddon.folderURL) {
            message="2ステム補正フォルダに書き出した作品が含まれるため削除できません。作品を別の場所へ移してください。"
            issues.append(message)
            return
        }
        stemAddon.delete()
        if !stemAddon.isInstalled { stemRepair = false }
        reset()
    }

    #if V6_SNAPSHOTS
    func snapshotApply(
        matchedLevel:Double? = nil,
        outcomes:[URL:TrackOutcome] = [:],
        cancelled:Bool = false,
        mode:MasteringMode? = nil,
        runError:String? = nil
    ) {
        self.matchedLevel = matchedLevel
        self.outcomes = outcomes
        self.wasCancelled = cancelled
        self.runError = runError
        self.runMode = mode
        if mode != nil { self.runTotal = selected.count }
    }
    #endif
    #if ENGINE_TEST
    func applyCompletionFixture(
        mode:MasteringMode,
        cancelled:Bool = false,
        runError:String? = nil,
        runTotal:Int,
        written:[URL:URL]
    ) {
        self.runMode = mode
        self.wasCancelled = cancelled
        self.runError = runError
        self.runTotal = runTotal
        self.written = written
        self.failures = [:]
        self.result = written.values.first?.deletingLastPathComponent()
    }
    #endif
}
