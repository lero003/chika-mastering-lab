import AppKit
import CryptoKit
import SwiftUI

@main struct StudioSnapshots {
    static let defaultsSuiteName = "StudioSnapshots-\(UUID().uuidString)"

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named:.darkAqua)
        let output = URL(filePath:CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".build/v6-snapshots")
        try FileManager.default.createDirectory(at:output, withIntermediateDirectories:true)
        let root = URL(filePath:FileManager.default.currentDirectoryPath).appending(path:".build/v6-snapshot-runtime")
        try? FileManager.default.removeItem(at:root)
        try FileManager.default.createDirectory(at:root, withIntermediateDirectories:true)
        defer {
            try? FileManager.default.removeItem(at:root)
            UserDefaults.standard.removePersistentDomain(forName:defaultsSuiteName)
        }

        try await captureFourPane(output:output, root:root)
        try await captureThreePane(output:output, root:root)
        try await captureMinimum(output:output, root:root)
        try await captureThresholdPair(output:output, root:root)
        try await captureWide(output:output, root:root)
        try await captureProcessing(output:output, root:root)
        try await captureCompleted(output:output, root:root)
        try await captureErrors(output:output, root:root)
        try await captureCancelled(output:output, root:root)
        try await captureAllFailed(output:output, root:root)
        try await captureSettings(output:output, root:root)
        try await captureIntraTrack(output:output, root:root)
        try await captureAdditionalOptions(output:output, root:root)
        try await captureTrackDetailStates(output:output, root:root)
        try await captureResultDetailSizes(output:output, root:root)
        try await captureSummaryCounts(output:output, root:root)
        let required = [
            "v6-four-pane-1440x900.png",
            "v6-three-pane-1120x820.png",
            "v6-minimum-empty-1020x740.png",
            "v6-threshold-1279x820.png",
            "v6-threshold-1280x820.png",
            "v6-wide-1680x960.png",
            "v6-processing-1120x820.png",
            "v6-completed-1440x900.png",
            "v6-errors-1120x820.png",
            "v6-cancelled-1120x820.png",
            "v6-all-failed-1120x820.png",
            "v6-settings-650x650.png",
            "v6-intra-track-1020x740.png",
            "v6-intra-track-1440x900.png",
            "v6-additional-options-1020x740.png",
            "v6-additional-options-1440x900.png",
            "v6-summary-0-1020x740.png",
            "v6-summary-0-1440x900.png",
            "v6-summary-5-1020x740.png",
            "v6-summary-5-1440x900.png",
            "v6-summary-7-1020x740.png",
            "v6-summary-7-1440x900.png",
            "v6-track-detail-partial.png",
            "v6-track-detail-all-skipped.png",
            "v6-track-detail-failed.png",
            "v6-track-detail-old-record.png",
            "v6-track-detail-long-title.png",
            "v6-result-detail-1020x740.png",
            "v6-result-detail-1440x900.png",
        ]
        for name in required {
            let url = output.appending(path:name)
            let values = try url.resourceValues(forKeys:[.fileSizeKey])
            let minimum = name.hasPrefix("v6-track-detail-") ? 10_000 : 20_000
            precondition((values.fileSize ?? 0) > minimum,"snapshot \(name) was unexpectedly small or blank")
        }
        print("PASS v6 offscreen snapshots written to \(output.path)")
    }

    @MainActor static func captureFourPane(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"four-pane", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1440, height:900, title:"4ペイン・通常幅"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-four-pane-1440x900.png"))
    }

    @MainActor static func captureThreePane(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"three-pane", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1120, height:820, title:"3ペイン・コンパクト幅"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-three-pane-1120x820.png"))
    }

    @MainActor static func captureMinimum(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"minimum", mode:.standard)
        data.session.selected = []
        try render(rootView(session:data.session, metadata:data.metadata, width:1020, height:740, title:"3ペイン・最小幅・未選曲"),
                   size:CGSize(width:1020, height:740), to:output.appending(path:"v6-minimum-empty-1020x740.png"))
    }

    @MainActor static func captureWide(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"wide", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1680, height:960, title:"4ペイン・広い幅"),
                   size:CGSize(width:1680, height:960), to:output.appending(path:"v6-wide-1680x960.png"))
    }

    @MainActor static func captureThresholdPair(output:URL, root:URL) async throws {
        let narrow = makeFixture(root:root, name:"threshold-1279", mode:.standard)
        try render(rootView(session:narrow.session, metadata:narrow.metadata, width:1279, height:820, title:"1279pt"),
                   size:CGSize(width:1279, height:820), to:output.appending(path:"v6-threshold-1279x820.png"))
        let wide = makeFixture(root:root, name:"threshold-1280", mode:.standard)
        try render(rootView(session:wide.session, metadata:wide.metadata, width:1280, height:820, title:"1280pt"),
                   size:CGSize(width:1280, height:820), to:output.appending(path:"v6-threshold-1280x820.png"))
    }

    @MainActor static func captureProcessing(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"processing", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        s.busy = true
        s.phase = "完了 1 / 3 曲　処理中 2 曲"
        s.progress = 0.56
        s.current = tracks[1]
        s.active = [tracks[1], tracks[2]]
        s.written[tracks[0]] = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 173000 自然補正 -14 LUFS ALAC/01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP · GR 0.8 dB"
        s.snapshotApply(outcomes:[tracks[0]:standardOutcome()])
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"処理中"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-processing-1120x820.png"))
    }

    @MainActor static func captureCompleted(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"completed", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 173000 自然補正 -14 LUFS ALAC")
        s.result = folder
        s.message = "スタンダード　3 / 3 曲を書き出しました　共通 −14.0 LUFS"
        s.progress = 1
        var outcomes:[URL:TrackOutcome] = [:]
        for (index, level) in [(-14.0, "-1.2", 0.8), (-14.1, "-1.1", 0.5), (-14.0, "-1.3", 1.0)].enumerated() {
            let url = tracks[index]
            s.written[url] = folder.appending(path:url.deletingPathExtension().lastPathComponent + ".m4a")
            s.results[url] = String(format:"%.1f LUFS · %@ dBTP · GR %.1f dB", level.0, level.1, level.2)
            outcomes[url] = standardOutcome()
        }
        s.snapshotApply(matchedLevel:-14.0, outcomes:outcomes, mode:.standard)
        try render(rootView(session:s, metadata:data.metadata, width:1440, height:900, title:"完了"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-completed-1440x900.png"))
    }

    @MainActor static func captureErrors(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"errors", mode:.restore)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 174500 自然補正 -14 LUFS ALAC・リストア β")
        s.result = folder
        s.message = "リストア β　2 / 3 曲を書き出しました　標準に戻して保存 1 ・ 失敗 1"
        s.written[tracks[0]] = folder.appending(path:"01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP"
        var outcomes:[URL:TrackOutcome] = [:]
        outcomes[tracks[0]] = standardOutcome()
        outcomes[tracks[1]] = TrackOutcome(
            event:JobEvent(
                kind:"saved",
                masteringMode:"restore",
                restoreStatus:"fallback",
                fallbackReason:"軽減処理のメモリを確保できませんでした"
            ),
            fallbackMode:.restore
        )
        s.written[tracks[1]] = folder.appending(path:"02 潮風.m4a")
        s.results[tracks[1]] = "-14.0 LUFS · -1.2 dBTP"
        s.failures[tracks[2]] = "書き出し先に空き容量がありません"
        outcomes[tracks[2]] = TrackOutcome(
            event:JobEvent(kind:"failed", message:"書き出し先に空き容量がありません", masteringMode:"restore", restoreStatus:"failed"),
            fallbackMode:.restore,
            failed:true
        )
        s.snapshotApply(outcomes:outcomes, mode:.restore)
        s.issues = [
            "潮風　標準処理へ復帰: 軽減処理のメモリを確保できませんでした",
            "月の舟　書き出し先に空き容量がありません",
        ]
        precondition(s.written.count == 2 && s.failures.count == 1 && s.message.contains("2 / 3"))
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"エラー・標準処理への復帰"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-errors-1120x820.png"))
    }

    @MainActor static func captureCancelled(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"cancelled", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 175000 自然補正 -14 LUFS ALAC・トゲ抜き弱・音量統一")
        s.result = folder
        s.message = "スタンダード　中止しました　1 / 3 曲を書き出しました　未処理 2 曲"
        s.progress = 0.34
        s.written[tracks[0]] = folder.appending(path:"01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP · GR 0.8 dB"
        s.snapshotApply(outcomes:[tracks[0]:standardOutcome()], cancelled:true, mode:.standard)
        precondition(s.completionState == .cancelled)
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"途中中止"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-cancelled-1120x820.png"))
    }

    @MainActor static func captureAllFailed(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"all-failed", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let reasons = [
            "書き出し先に空き容量がありません",
            "入力ファイルを読み取れません",
            "書き出し先に書き込めません",
        ]
        s.message = "スタンダード　0 / 3 曲を書き出しました　失敗 3 曲"
        var outcomes:[URL:TrackOutcome] = [:]
        var issues:[String] = []
        for (index, url) in tracks.prefix(3).enumerated() {
            s.failures[url] = reasons[index]
            issues.append(url.deletingPathExtension().lastPathComponent + "　" + reasons[index])
            outcomes[url] = TrackOutcome(
                event:JobEvent(kind:"failed", message:reasons[index], masteringMode:"standard", restoreStatus:"standard"),
                fallbackMode:.standard,
                failed:true
            )
        }
        s.issues = issues
        s.snapshotApply(outcomes:outcomes, mode:.standard)
        precondition(s.completionState == .failed)
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"全曲失敗"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-all-failed-1120x820.png"))
    }

    @MainActor static func captureSettings(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"settings", mode:.standard)
        let view = SettingsView(
            player:Player(),
            queue:ImportQueue(),
            preview:NoisePreview(),
            session:data.session
        )
        .frame(width:650, height:650)
        try render(view, size:CGSize(width:650, height:650), to:output.appending(path:"v6-settings-650x650.png"))
    }

    @MainActor static func captureIntraTrack(output:URL, root:URL) async throws {
        let compact = makeFixture(root:root, name:"intra-compact", mode:.standard)
        compact.session.intraTrackLevel = true
        try render(rootView(session:compact.session, metadata:compact.metadata, width:1020, height:740, title:"曲内音量補正・最小幅"),
                   size:CGSize(width:1020, height:740), to:output.appending(path:"v6-intra-track-1020x740.png"))
        let wide = makeFixture(root:root, name:"intra-wide", mode:.standard)
        wide.session.intraTrackLevel = true
        try render(rootView(session:wide.session, metadata:wide.metadata, width:1440, height:900, title:"曲内音量補正・4ペイン"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-intra-track-1440x900.png"))
    }

    @MainActor static func captureAdditionalOptions(output:URL, root:URL) async throws {
        let compact = makeFixture(root:root, name:"additional-options-compact", mode:.restore)
        compact.session.sideClarity = true
        compact.session.upperSide = true
        compact.session.preserveAir = true
        compact.session.presence = true
        compact.session.body = true
        try render(rootView(session:compact.session, metadata:compact.metadata, width:1020, height:740,
                            title:"追加オプション・最小幅", expandRestoreOptions:true),
                   size:CGSize(width:1020, height:740), to:output.appending(path:"v6-additional-options-1020x740.png"))
        let wide = makeFixture(root:root, name:"additional-options-wide", mode:.restore)
        wide.session.sideClarity = true
        wide.session.upperSide = true
        wide.session.preserveAir = true
        wide.session.presence = true
        wide.session.body = true
        try render(rootView(session:wide.session, metadata:wide.metadata, width:1440, height:900,
                            title:"追加オプション・4ペイン", expandRestoreOptions:true),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-additional-options-1440x900.png"))
    }

    static func outcome(_ json: [String:Any], failed: Bool = false) -> TrackOutcome {
        let data = try! JSONSerialization.data(withJSONObject: json)
        let event = try! JSONDecoder().decode(JobEvent.self, from: data)
        return TrackOutcome(event: event, fallbackMode: .restore, failed: failed)
    }

    static func partialOutcome() -> TrackOutcome {
        outcome([
            "kind":"saved", "masteringMode":"restore", "restoreStatus":"reduced",
            "apolloRequested":true, "apolloApplied":true, "apolloInferenceExecuted":true,
            "restoreOptions":[
                "sideClarity":[
                    "requested":true, "applied":true, "reason":"applied", "reasonText":"適用",
                    "appliedBlockCount":18, "appliedSeconds":72.0,
                    "changedSeconds":73.136, "changedStartSeconds":59.885,
                    "changedEndSeconds":252.116,
                    "ranges":[
                        ["startSeconds":63.886, "endSeconds":72.116,
                         "influenceStartSeconds":63.636, "influenceEndSeconds":72.366,
                         "targetBands":["4-8","8-12"]],
                        ["startSeconds":103.885, "endSeconds":136.115,
                         "influenceStartSeconds":103.635, "influenceEndSeconds":136.365,
                         "targetBands":["4-8"]],
                        ["startSeconds":191.885, "endSeconds":216.116,
                         "influenceStartSeconds":191.635, "influenceEndSeconds":216.366,
                         "targetBands":["4-8","8-12"]],
                    ],
                    "combined":[
                        "applied":true, "changedSeconds":73.136,
                        "changedStartSeconds":59.885, "changedEndSeconds":252.116,
                        "influenceSeconds":74.5
                    ],
                    "basePathApplied":true, "stemPathApplied":true,
                    "scope":"2mix-base",
                    "metricScope":"base-path-only; stem ranges are in stemRepair",
                    "stemPath":[
                        "applied":true, "reason":"applied", "reasonText":"適用",
                        "scope":"stem-instrumental", "appliedSeconds":84.0,
                        "changedSeconds":84.91,
                        "ranges":[
                            ["startSeconds":64.0, "endSeconds":72.0],
                            ["startSeconds":104.0, "endSeconds":136.0],
                            ["startSeconds":192.0, "endSeconds":216.0],
                            ["startSeconds":232.0, "endSeconds":252.0],
                        ]
                    ]
                ],
                "presence":[
                    "requested":true, "applied":true, "reason":"applied", "reasonText":"適用",
                    "appliedBlockCount":5, "appliedSeconds":20.0,
                    "changedSeconds":20.463, "changedStartSeconds":119.883,
                    "changedEndSeconds":236.117,
                    "ranges":[
                        ["startSeconds":120.0, "endSeconds":124.0,
                         "influenceStartSeconds":119.75, "influenceEndSeconds":124.25,
                         "targetBands":["2-4.5"]],
                        ["startSeconds":232.0, "endSeconds":236.0,
                         "influenceStartSeconds":231.75, "influenceEndSeconds":236.25,
                         "targetBands":["2-4.5"]],
                    ],
                    "combined":[
                        "applied":true, "changedSeconds":73.136,
                        "changedStartSeconds":59.885, "changedEndSeconds":252.116
                    ],
                    "basePathApplied":true, "stemPathApplied":true,
                    "scope":"2mix-base",
                    "metricScope":"base-path-only; stem ranges are in stemRepair",
                    "stemPath":[
                        "applied":true, "reason":"applied", "reasonText":"適用",
                        "scope":"stem-instrumental", "appliedSeconds":20.0,
                        "changedSeconds":20.463,
                        "ranges":[
                            ["startSeconds":120.0, "endSeconds":136.0],
                            ["startSeconds":232.0, "endSeconds":236.0],
                        ]
                    ]
                ],
                "upperSide":[
                    "requested":true, "applied":true, "reason":"applied", "reasonText":"適用",
                    "appliedBlockCount":19, "appliedSeconds":76.0,
                    "changedSeconds":76.2, "changedStartSeconds":103.6,
                    "changedEndSeconds":216.4,
                    "ranges":[
                        ["startSeconds":103.9, "endSeconds":136.1,
                         "influenceStartSeconds":103.65, "influenceEndSeconds":136.35,
                         "targetBands":["12-20"]],
                        ["startSeconds":191.9, "endSeconds":216.1,
                         "influenceStartSeconds":191.65, "influenceEndSeconds":216.35,
                         "targetBands":["12-20"]],
                    ]
                    ,"basePathApplied":true, "stemPathApplied":false,
                    "scope":"2mix-base", "metricScope":"base-path-only"
                ],
                "preserveAir":[
                    "requested":true, "applied":false, "reason":"high-band-not-deficient",
                    "reasonText":"高域は不足しておらず、固定ローパスの緩和は不要",
                    "cutoffBeforeHz":16000, "cutoffAfterHz":16000, "cutoffCandidateHz":18500
                ],
                "body":[
                    "requested":true, "applied":false, "reason":"not-thin",
                    "reasonText":"150〜350 Hzの不足が曲全体で継続していない"
                ],
                "localizedApollo":[
                    "requested":true, "applied":true, "reason":"applied",
                    "reasonText":"Apolloの補完を欠けた帯域に適用",
                    "inferenceExecuted":true, "candidateSeconds":44.512,
                    "mixedSeconds":1.995, "changedSeconds":2.494,
                    "maximumMixWeight":1.0, "selectedRangeCount":1,
                    "ranges":[
                        ["startSeconds":157.440, "endSeconds":159.435,
                         "influenceStartSeconds":157.190, "influenceEndSeconds":159.685,
                         "targetBands":["8-12"]]
                    ]
                ],
                "stemRepair":[
                    "requested":true, "applied":true, "reason":"applied", "reasonText":"適用",
                    "inferenceExecuted":true, "adoptionRangeCount":4,
                    "adoptionSeconds":84.923, "changedSeconds":88.899,
                    "changedFromBaseSeconds":84.681, "instrumentalToneApplied":true,
                    "instrumentalToneSeconds":20.0, "inputFrames":12456960,
                    "vocalFrames":12456960, "instrumentalFrames":12456960,
                    "alignedFrames":12456960,
                    "adoptionRanges":[
                        ["startSeconds":63.886, "endSeconds":72.116,
                         "influenceStartSeconds":63.886, "influenceEndSeconds":72.116,
                         "fadeSeconds":0.05],
                        ["startSeconds":103.885, "endSeconds":136.115,
                         "influenceStartSeconds":103.885, "influenceEndSeconds":136.115,
                         "fadeSeconds":0.05],
                        ["startSeconds":191.885, "endSeconds":216.116,
                         "influenceStartSeconds":191.885, "influenceEndSeconds":216.116,
                         "fadeSeconds":0.05],
                        ["startSeconds":231.884, "endSeconds":252.116,
                         "influenceStartSeconds":231.884, "influenceEndSeconds":252.116,
                         "fadeSeconds":0.05],
                    ],
                    "instrumentalTone":[
                        "applied":true, "appliedSeconds":20.0,
                        "ranges":[
                            ["startSeconds":195.9, "endSeconds":215.9,
                             "influenceStartSeconds":195.65, "influenceEndSeconds":216.15,
                             "targetBands":["2-4.5"]]
                        ]
                    ]
                ]
            ]
        ])
    }

    @MainActor static func captureTrackDetailStates(output:URL, root:URL) async throws {
        let partial = partialOutcome()
        let partialTarget = TrackDetailTarget(
            url:URL(fileURLWithPath:"/Users/Shared/Music/08.夜を使い切るまで.flac"),
            title:"08 夜を使い切るまで", outcome:partial, failure:nil)
        try render(TrackDetailSheet(target:partialTarget),
                   size:CGSize(width:600, height:620),
                   to:output.appending(path:"v6-track-detail-partial.png"))

        let skipped = outcome([
            "kind":"saved", "masteringMode":"restore", "restoreStatus":"off",
            "apolloRequested":true, "apolloApplied":false, "apolloInferenceExecuted":true,
            "restoreOptions":[
                "localizedApollo":[
                    "requested":true, "applied":false, "reason":"narrowband-peak",
                    "reasonText":"Apolloで解析しましたが、細い音が強くなりすぎるため、補完は使いませんでした",
                    "inferenceExecuted":true, "candidateSeconds":40.011,
                    "mixedSeconds":0.0, "changedSeconds":0.0,
                    "candidateRangeCount":12
                ],
                "preserveAir":[
                    "requested":true, "applied":false, "reason":"high-band-not-deficient",
                    "reasonText":"高域は不足しておらず、固定ローパスの緩和は不要",
                    "cutoffBeforeHz":16000, "cutoffAfterHz":16000, "cutoffCandidateHz":18500
                ],
                "body":[
                    "requested":true, "applied":false, "reason":"not-thin",
                    "reasonText":"150〜350 Hzの不足が曲全体で継続していない"
                ]
            ]
        ])
        try render(TrackDetailSheet(target:TrackDetailTarget(
            url:URL(fileURLWithPath:"/Users/Shared/Music/07.flac"),
            title:"07. 朝刊が届く前に", outcome:skipped, failure:nil)),
            size:CGSize(width:600, height:620),
            to:output.appending(path:"v6-track-detail-all-skipped.png"))

        let failed = outcome([
            "kind":"failed", "message":"書き出し先に空き容量がありません",
            "masteringMode":"restore", "restoreStatus":"failed",
            "restoreOptions":[
                "sideClarity":[
                    "requested":true, "applied":true, "reason":"applied", "reasonText":"適用",
                    "appliedSeconds":16.0, "changedSeconds":16.0
                ]
            ]
        ], failed:true)
        try render(TrackDetailSheet(target:TrackDetailTarget(
            url:URL(fileURLWithPath:"/Users/Shared/Music/10.flac"),
            title:"10. 月の舟", outcome:failed,
            failure:"書き出し先に空き容量がありません")),
            size:CGSize(width:600, height:620),
            to:output.appending(path:"v6-track-detail-failed.png"))

        let old = outcome([
            "kind":"saved", "masteringMode":"restore", "restoreStatus":"off",
            "apolloRequested":false, "apolloApplied":false
        ])
        try render(TrackDetailSheet(target:TrackDetailTarget(
            url:URL(fileURLWithPath:"/Users/Shared/Music/03.flac"),
            title:"03. 夜明けの電車", outcome:old, failure:nil)),
            size:CGSize(width:600, height:620),
            to:output.appending(path:"v6-track-detail-old-record.png"))

        let longTitle = String(repeating:"とても長い曲名を確認するためのタイトル　", count:6) + "08"
        try render(TrackDetailSheet(target:TrackDetailTarget(
            url:URL(fileURLWithPath:"/Users/Shared/Music/long.flac"),
            title:longTitle, outcome:partial, failure:nil)),
            size:CGSize(width:600, height:620),
            to:output.appending(path:"v6-track-detail-long-title.png"))
    }

    @MainActor static func captureResultDetailSizes(output:URL, root:URL) async throws {
        for size in [CGSize(width:1020, height:740), CGSize(width:1440, height:900)] {
            let fixture = makeFixture(root:root, name:"result-detail-\(Int(size.width))", mode:.restore)
            let s = fixture.session
            s.sideClarity = true
            s.upperSide = true
            s.preserveAir = true
            s.presence = true
            s.body = true
            let tracks = Array(s.files.prefix(3))
            s.selected = Set(tracks)
            let folder = URL(fileURLWithPath:"/Users/Shared/Music/2026-12-28 210000 自然補正 -14 LUFS ALAC・リストア β・追加5項目")
            s.result = folder
            s.message = "リストア β　3 / 3 曲を書き出しました　共通 −14.0 LUFS"
            s.progress = 1
            var outcomes: [URL:TrackOutcome] = [:]
            var written: [URL:URL] = [:]
            for (index, url) in tracks.enumerated() {
                written[url] = folder.appending(path:"0\(index + 1).m4a")
                s.results[url] = "-14.0 LUFS · -1.2 dBTP"
                outcomes[url] = partialOutcome()
            }
            s.snapshotApply(matchedLevel:-14.0, outcomes:outcomes, mode:.restore)
            s.written = written
            try render(rootView(session:s, metadata:fixture.metadata,
                                width:size.width, height:size.height, title:"曲別補正内容"),
                       size:size,
                       to:output.appending(path:"v6-result-detail-\(Int(size.width))x\(Int(size.height)).png"))
        }
    }

    @MainActor static func makeInstalledAddons(root:URL) async -> (ApolloAddon, StemAddon) {
        let apolloData = Data(repeating:0x31, count:4096)
        let stemData = Data(repeating:0x72, count:4096)
        let apolloRoot = root.appending(path:"summary-models", directoryHint:.isDirectory)
        let apolloFolder = apolloRoot.appending(path:"Addons/Apollo", directoryHint:.isDirectory)
        let stemFolder = apolloRoot.appending(path:"Addons/Stems", directoryHint:.isDirectory)
        try? FileManager.default.createDirectory(at:apolloFolder, withIntermediateDirectories:true)
        try? FileManager.default.createDirectory(at:stemFolder, withIntermediateDirectories:true)
        let apolloFile = apolloFolder.appending(path:"apollo-orig.gguf")
        let stemFile = stemFolder.appending(path:"bs-roformer-ep368-q8_0.gguf")
        try? apolloData.write(to:apolloFile)
        try? stemData.write(to:stemFile)
        func digest(_ data:Data) -> String {
            SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        }
        let apolloSpec = ApolloAddonSpec(
            downloadURL:URL(string:"https://example.invalid/apollo.gguf")!,
            byteCount:Int64(apolloData.count), sha256:digest(apolloData))
        let stemSpec = StemAddonSpec(
            downloadURL:URL(string:"https://example.invalid/stem.gguf")!,
            byteCount:Int64(stemData.count), sha256:digest(stemData))
        let addon = ApolloAddon(root:apolloRoot, spec:apolloSpec)
        let stem = StemAddon(root:apolloRoot, spec:stemSpec)
        await stem.waitForVerification()
        precondition(addon.isInstalled && stem.isInstalled)
        return (addon, stem)
    }

    @MainActor static func captureSummaryCounts(output:URL, root:URL) async throws {
        let models = await makeInstalledAddons(root:root)
        for (count, size, tag) in [
            (0, CGSize(width:1020, height:740), "1020x740"),
            (0, CGSize(width:1440, height:900), "1440x900"),
            (5, CGSize(width:1020, height:740), "1020x740"),
            (5, CGSize(width:1440, height:900), "1440x900"),
            (7, CGSize(width:1020, height:740), "1020x740"),
            (7, CGSize(width:1440, height:900), "1440x900"),
        ] {
            let fixture:Fixture
            if count == 0 || count == 5 {
                fixture = makeFixture(root:root, name:"summary-\(count)-\(tag)", mode:.restore)
            } else {
                fixture = makeFixture(root:root, name:"summary-7-\(tag)", mode:.restore,
                                      addon:models.0, stemAddon:models.1)
            }
            let session = fixture.session
            if count >= 5 {
                session.sideClarity = true
                session.upperSide = true
                session.preserveAir = true
                session.presence = true
                session.body = true
            }
            if count == 7 {
                session.apollo = true
                session.localizedApollo = true
                session.stemRepair = true
            }
            precondition(session.activeRestoreOptionCount == count,
                         "expected \(count) active options, got \(session.activeRestoreOptionCount)")
            let name = "v6-summary-\(count)-\(tag).png"
            try render(rootView(session:session, metadata:fixture.metadata,
                                width:size.width, height:size.height, title:"今回の設定 \(count)件"),
                       size:size, to:output.appending(path:name))
        }
    }

    @MainActor static func rootView(session:ExportSession, metadata:TrackMetadataStore, width:CGFloat, height:CGFloat, title:String,
                                    expandRestoreOptions:Bool = false) -> some View {
        VStack(spacing:0) {
            ChikaTopBar(
                compare:.constant(false),
                busy:session.busy,
                version:"6.1.0-beta.2",
                openSettings:{}
            )
            Rectangle().fill(ChikaTheme.border.opacity(0.9)).frame(height:1)
            Studio(session:session, metadata:metadata, expandRestoreOptions:expandRestoreOptions)
        }
        .frame(width:width, height:height)
        .background(ChikaTheme.canvas)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    @MainActor static func render<V: View>(_ view: V, size:CGSize, to url:URL) throws {
        let hosting = NSHostingView(rootView:view.frame(width:size.width, height:size.height))
        hosting.frame = NSRect(origin:.zero, size:size)
        let window = NSWindow(
            contentRect:NSRect(origin:.zero, size:size),
            styleMask:[.borderless],
            backing:.buffered,
            defer:false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named:.darkAqua)
        window.backgroundColor = NSColor(ChikaTheme.canvas)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x:-9000, y:-9000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(0.18))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:1, userInfo:[NSLocalizedDescriptionKey:"Caching display failed"])
        }
        hosting.cacheDisplay(in:hosting.bounds, to:rep)
        guard let png = rep.representation(using:.png, properties:[:]) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:2, userInfo:[NSLocalizedDescriptionKey:"PNG encoding failed"])
        }
        guard let decoded = NSBitmapImageRep(data:png),
              decoded.pixelsWide == Int(size.width), decoded.pixelsHigh == Int(size.height) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:3, userInfo:[NSLocalizedDescriptionKey:"Snapshot dimensions did not match the requested viewport"])
        }
        try png.write(to:url)
        window.orderOut(nil)
        window.contentView = nil
        print("WROTE \(url.lastPathComponent)")
    }

    struct Fixture {
        let session: ExportSession
        let metadata: TrackMetadataStore
    }

    @MainActor static func makeFixture(root:URL, name:String, mode:MasteringMode,
                                       addon:ApolloAddon? = nil,
                                       stemAddon:StemAddon? = nil) -> Fixture {
        let defaults = UserDefaults(suiteName:defaultsSuiteName)!
        defaults.removePersistentDomain(forName:defaultsSuiteName)
        let addonRoot = root.appending(path:"isolated-\(name)", directoryHint:.isDirectory)
        let session = ExportSession(root:root, defaults:defaults,
            addon:addon ?? ApolloAddon(root:addonRoot), stemAddon:stemAddon)
        let base = URL(fileURLWithPath:"/Users/hotaru/Music/夜明けのアルバム")
        let names = [
            ("01 薄明.m4a", "ALAC", 268.0, "ALAC"),
            ("02 潮風.wav", "WAV", 236.0, "WAV"),
            ("03 月の舟.flac", "FLAC", 307.0, "FLAC"),
            ("04 雨のあと.m4a", "ALAC", 242.0, "ALAC"),
            ("05 帰り道.mp3", "MP3", 229.0, "MP3"),
        ]
        let metadata = TrackMetadataStore()
        let covers = makeCovers()
        var urls:[URL] = []
        for (index, item) in names.enumerated() {
            let url = base.appending(path:item.0)
            urls.append(url)
            metadata.insert(
                TrackMetadata(duration:item.2, artwork:covers[index], format:item.3),
                for:url
            )
        }
        session.source = [base]
        session.files = urls
        session.selected = Set(urls.prefix(3))
        session.destination = URL(fileURLWithPath:"/Users/Shared/Music/Masters")
        session.masteringMode = mode
        return Fixture(session:session, metadata:metadata)
    }

    static func standardOutcome() -> TrackOutcome {
        TrackOutcome(
            event:JobEvent(kind:"saved", masteringMode:"standard", restoreStatus:"standard", apolloApplied:false),
            fallbackMode:.standard
        )
    }

    static func makeCovers() -> [NSImage] {
        let specs:[([UInt32], UInt32, Int)] = [
            ([0x92AFCB, 0x3B628A, 0x1B2C49], 0xF8D7B5, 0),
            ([0xF3C9A8, 0xB8C9D9, 0x31465F], 0xFFF1D6, 1),
            ([0x8D76B5, 0x4C6392, 0x1C2947], 0xFFF4D9, 2),
            ([0x6C9D89, 0x355C5D, 0x182D35], 0xD7E8BC, 3),
            ([0xC3CBD2, 0x7D8994, 0x343C46], 0xF4F1E8, 4),
        ]
        return specs.map { colors, sun, kind in
            let size = NSSize(width:256, height:256)
            let image = NSImage(size:size)
            image.lockFocus()
            let rect = NSRect(origin:.zero, size:size)
            NSGradient(colors:colors.map { NSColor(hex:$0) })!.draw(in:rect, angle:-72)
            if kind == 0 {
                NSColor(hex:sun, 0.90).setFill()
                NSBezierPath(ovalIn:NSRect(x:158, y:148, width:52, height:52)).fill()
                NSColor(hex:0x17253B, 0.35).setFill()
                NSBezierPath(rect:NSRect(x:0, y:0, width:256, height:88)).fill()
                for i in 0..<7 {
                    let y = 16 + CGFloat(i * 11)
                    let path = NSBezierPath()
                    path.move(to:CGPoint(x:0, y:y))
                    path.curve(to:CGPoint(x:256, y:y+3), controlPoint1:CGPoint(x:80, y:y+18), controlPoint2:CGPoint(x:175, y:y-14))
                    NSColor.white.withAlphaComponent(0.10).setStroke()
                    path.lineWidth = 2
                    path.stroke()
                }
            } else if kind == 1 {
                NSColor(hex:sun, 0.88).setFill()
                NSBezierPath(ovalIn:NSRect(x:70, y:135, width:66, height:66)).fill()
                NSColor(hex:0x263A52, 0.55).setFill()
                let wave = NSBezierPath()
                wave.move(to:CGPoint(x:0, y:72))
                wave.curve(to:CGPoint(x:256, y:62), controlPoint1:CGPoint(x:72, y:125), controlPoint2:CGPoint(x:170, y:12))
                wave.line(to:CGPoint(x:256, y:0))
                wave.line(to:CGPoint(x:0, y:0))
                wave.close()
                wave.fill()
                NSColor.white.withAlphaComponent(0.24).setFill()
                NSBezierPath(ovalIn:NSRect(x:156, y:150, width:8, height:8)).fill()
            } else if kind == 2 {
                NSColor(hex:sun, 0.92).setFill()
                NSBezierPath(ovalIn:NSRect(x:162, y:162, width:34, height:34)).fill()
                NSColor(hex:0x172746, 0.58).setFill()
                let hill = NSBezierPath()
                hill.move(to:CGPoint(x:0, y:0))
                hill.line(to:CGPoint(x:0, y:72))
                hill.curve(to:CGPoint(x:150, y:54), controlPoint1:CGPoint(x:46, y:120), controlPoint2:CGPoint(x:96, y:26))
                hill.curve(to:CGPoint(x:256, y:95), controlPoint1:CGPoint(x:190, y:72), controlPoint2:CGPoint(x:220, y:112))
                hill.line(to:CGPoint(x:256, y:0))
                hill.close()
                hill.fill()
            } else if kind == 3 {
                for i in 0..<4 {
                    let path = NSBezierPath()
                    let x = CGFloat(52 + i * 44)
                    path.move(to:CGPoint(x:x, y:40))
                    path.line(to:CGPoint(x:x+38, y:168 + CGFloat(i % 2) * 25))
                    path.line(to:CGPoint(x:x+62, y:40))
                    NSColor(hex:sun, 0.34 + CGFloat(i) * 0.10).setFill()
                    path.fill()
                }
                NSColor(hex:0xF3D7AB, 0.80).setFill()
                NSBezierPath(ovalIn:NSRect(x:172, y:176, width:32, height:32)).fill()
            } else {
                NSColor(hex:0x222B36, 0.80).setFill()
                NSBezierPath(rect:NSRect(x:0, y:0, width:256, height:58)).fill()
                NSColor(hex:0x1E2731, 0.78).setStroke()
                let pole = NSBezierPath()
                pole.move(to:CGPoint(x:128, y:56))
                pole.line(to:CGPoint(x:128, y:205))
                pole.lineWidth = 5
                pole.stroke()
                let cross = NSBezierPath()
                cross.move(to:CGPoint(x:86, y:174))
                cross.line(to:CGPoint(x:170, y:174))
                cross.lineWidth = 3
                cross.stroke()
                NSColor(hex:sun, 0.7).setFill()
                NSBezierPath(ovalIn:NSRect(x:190, y:190, width:26, height:26)).fill()
            }
            NSColor.black.withAlphaComponent(0.10).setStroke()
            NSBezierPath(rect:rect.insetBy(dx:1, dy:1)).stroke()
            image.unlockFocus()
            return image
        }
    }
}

private extension NSColor {
    convenience init(hex:UInt32, _ alpha:CGFloat = 1) {
        self.init(
            srgbRed:CGFloat((hex >> 16) & 0xFF) / 255,
            green:CGFloat((hex >> 8) & 0xFF) / 255,
            blue:CGFloat(hex & 0xFF) / 255,
            alpha:alpha
        )
    }
}
