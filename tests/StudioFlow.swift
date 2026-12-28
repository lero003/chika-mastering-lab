import Foundation
import CryptoKit
@main struct StudioCheck {
    @MainActor static func main() async throws {
        let fm=FileManager.default
        let root=URL(filePath:fm.currentDirectoryPath)
        let dir=root.appending(path:".build/studio-test-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
        // Startup model verification runs asynchronously.  Let the shared
        // verifier cache settle before the setup-lock assertions below.
        let startupStem=StemAddon()
        await startupStem.waitForVerification()
        let album=dir.appending(path:"曲のフォルダ")
        let fixture=root.appending(path:".build/fixtures/1.wav")
        try fm.createDirectory(at:album,withIntermediateDirectories:true)
        for title in ["01 夕方","02 朝"] {
            try fm.copyItem(at:fixture,to:album.appending(path:title+".wav"))
        }
        let name="StudioCheck-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        defaults.set("unknown",forKey:"exportCorrection")
        defaults.set("unknown",forKey:"exportDeHarsh")
        defaults.set(47,forKey:"exportTarget")
        defaults.set("other",forKey:"exportFormat")
        defaults.set("unknown",forKey:"exportMasteringMode")
        defaults.set("invalid",forKey:"exportHighpass")
        defaults.set("invalid",forKey:"exportMatchSelection")
        defaults.set("invalid",forKey:"exportApollo")
        defaults.set("invalid",forKey:"exportIntraTrackLevel")
        defaults.set("invalid",forKey:"exportSideClarity")
        defaults.set("invalid",forKey:"exportUpperSide")
        defaults.set("invalid",forKey:"exportPreserveAir")
        defaults.set("invalid",forKey:"exportPresence")
        defaults.set("invalid",forKey:"exportBody")
        defaults.set("invalid",forKey:"exportLocalizedApollo")
        defaults.set("invalid",forKey:"exportStemRepair")
        let session=ExportSession(root:root,defaults:defaults)
        precondition(session.isDefault)
        precondition(session.masteringMode == .standard)
        precondition(session.setting == .natural && session.deHarsh == .gentle)
        precondition(session.deHarshStrength == .gentle && !session.apollo)
        precondition(session.target == -14 && session.highpass && session.matchSelection && session.format == "alac")
        precondition(!session.intraTrackLevel)
        precondition(!session.sideClarity)
        precondition(!session.upperSide && !session.preserveAir && !session.presence
            && !session.body && !session.localizedApollo && !session.stemRepair)
        let boolDefaultsName="StudioBool-"+UUID().uuidString
        let boolDefaults=UserDefaults(suiteName:boolDefaultsName)!
        defer { boolDefaults.removePersistentDomain(forName:boolDefaultsName) }
        boolDefaults.set(1,forKey:"exportIntraTrackLevel")
        precondition(!ExportSession(root:root,defaults:boolDefaults).intraTrackLevel)
        boolDefaults.set(0,forKey:"exportIntraTrackLevel")
        precondition(!ExportSession(root:root,defaults:boolDefaults).intraTrackLevel)
        boolDefaults.set(true,forKey:"exportIntraTrackLevel")
        precondition(ExportSession(root:root,defaults:boolDefaults).intraTrackLevel)
        boolDefaults.set(false,forKey:"exportIntraTrackLevel")
        precondition(!ExportSession(root:root,defaults:boolDefaults).intraTrackLevel)
        boolDefaults.set(1,forKey:"exportSideClarity")
        precondition(!ExportSession(root:root,defaults:boolDefaults).sideClarity)
        boolDefaults.set(0,forKey:"exportSideClarity")
        precondition(!ExportSession(root:root,defaults:boolDefaults).sideClarity)
        boolDefaults.set(true,forKey:"exportSideClarity")
        precondition(ExportSession(root:root,defaults:boolDefaults).sideClarity)
        boolDefaults.set(false,forKey:"exportSideClarity")
        precondition(!ExportSession(root:root,defaults:boolDefaults).sideClarity)
        session.intraTrackLevel = true
        precondition(!session.isDefault && ExportSession(root:root,defaults:defaults).intraTrackLevel)
        precondition(session.appliedSettingChips.contains("曲内音量補正"))
        session.message = "前回の結果"
        session.result = dir
        session.progress = 0.4
        session.intraTrackLevel = false
        precondition(session.message.isEmpty && session.result == nil && session.progress == 0)
        precondition(!ExportSession(root:root,defaults:defaults).intraTrackLevel)
        session.intraTrackLevel = true
        session.restoreDefaults()
        precondition(!session.intraTrackLevel && session.isDefault)
        precondition(!ExportSession(root:root,defaults:defaults).intraTrackLevel)
        session.masteringMode = .restore
        precondition(!session.isDefault && ExportSession(root:root,defaults:defaults).masteringMode == .restore)
        session.masteringMode = .standard
        precondition(session.isDefault)
        precondition(Correction.none.advice(deHarsh:.off,apollo:false,highpass:false) == "高域補正を通さず、音量調整を行います。")
        let restoreNone=Correction.none.advice(deHarsh:.gentle,masteringMode:.restore,apollo:true,highpass:true)
        precondition(restoreNone.contains("ノイズ軽減") && restoreNone.contains("30 Hz 以下の軽減")
            && restoreNone.contains("AI 帯域復元（Apollo）") && restoreNone.contains("自動トゲ抜き（弱）")
            && restoreNone.contains("音量調整"))
        let restoreSteps=["ノイズ軽減","AI 帯域復元（Apollo）","30 Hz 以下の軽減","自動トゲ抜き（弱）","音量調整"]
        let stepPositions=restoreSteps.map { restoreNone.range(of:$0)?.lowerBound }
        precondition(stepPositions.allSatisfy { $0 != nil })
        precondition(zip(stepPositions,stepPositions.dropFirst()).allSatisfy { $0.0! < $0.1! })
        session.deHarsh = .gentle
        precondition(session.isDefault)
        session.setDeHarshStrength(.strong)
        precondition(session.deHarsh == .strong && !session.isDefault)
        session.setDeHarshEnabled(false)
        precondition(session.deHarsh == .off && session.deHarshStrength == .strong)
        let savedOff=ExportSession(root:root,defaults:defaults)
        precondition(savedOff.deHarsh == .off && savedOff.deHarshStrength == .strong && !savedOff.isDefault)
        savedOff.setDeHarshEnabled(true)
        precondition(savedOff.deHarsh == .strong)
        session.deHarsh = .off
        precondition(!session.isDefault)
        session.restoreDefaults()
        precondition(session.isDefault && session.deHarsh == .gentle && session.deHarshStrength == .gentle)
        session.setting = .strong
        session.deHarsh = .extreme
        let strongExtremeWarnings = session.qualityWarnings
        precondition(strongExtremeWarnings.count == 1
            && strongExtremeWarnings[0].contains("強め補正＋トゲ抜き「極」")
            && strongExtremeWarnings[0].contains("高域") && strongExtremeWarnings[0].contains("こもり")
            && !strongExtremeWarnings.joined().contains("強め補正を試してください"))
        session.setting = .none
        precondition(session.qualityWarnings.contains { $0.contains("トゲ抜き「極」") && $0.contains("こもり") })
        session.restoreDefaults()
        precondition(session.isDefault)
        var sample=JobEvent(kind:"saved",message:"-14.0 LUFS · -1.2 dBTP",reduction:0.099)
        precondition(ExportSession.summary(sample)==sample.message)
        sample.reduction=0.1
        precondition(ExportSession.summary(sample)?.hasSuffix("GR 0.1 dB")==true)
        session.destination=dir
        session.load([dir,album])
        while session.scanning {try await Task.sleep(for:.milliseconds(50))}
        precondition(session.files.count==2 && session.selected.count==2)
        let selected=session.files[0]
        session.selected=[selected]
        let second=dir.appending(path:"別アルバム")
        try fm.createDirectory(at:second,withIntermediateDirectories:true)
        let added=second.appending(path:"01 夕方.wav")
        try fm.copyItem(at:fixture,to:added)
        session.load([album,second],adding:true)
        while session.scanning { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.files.count==3 && session.selected==[selected,added])
        session.matchSelection=true
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.written.count==2 && session.matchedLevel != nil)
        precondition(session.message.contains("共通") && session.results.count==2)
        precondition(session.completionState == .completed && !session.wasCancelled)
        precondition(ExportSession(root:root,defaults:defaults).matchSelection)
        session.restoreDefaults()
        precondition(session.matchSelection && session.isDefault)
        precondition(session.target == -14 && session.highpass && session.deHarsh == .gentle)
        session.matchSelection = false
        try fm.removeItem(at:second)
        session.load([album])
        while session.scanning { try await Task.sleep(for:.milliseconds(50)) }
        session.selected=[selected]
        session.matchSelection = true
        precondition(!session.appliedSettingChips.contains("音量統一"))
        session.selected=Set(session.files)
        precondition(session.appliedSettingChips.contains("音量統一"))
        session.selected=[selected]
        session.matchSelection = false
        print("PASS append without reselecting, selection loudness, reset")
        for preset in Correction.allCases {
            session.setting=preset
            session.start()
            while session.busy { try await Task.sleep(for:.milliseconds(100)) }
            print(session.message,session.issues)
            precondition(session.issues.isEmpty && session.written.count==1)
            precondition(session.result!.lastPathComponent.contains(preset.name))
            precondition(fm.fileExists(atPath:session.written[selected]!.path))
            precondition(tryCheck(session.result!))
            precondition(session.result!.lastPathComponent.contains("-14 LUFS ALAC"))
        }
        session.deHarsh = .medium
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.issues.isEmpty && session.written.count==1)
        precondition(session.result!.lastPathComponent.contains("トゲ抜き中"))
        precondition(session.written[selected]?.deletingLastPathComponent().lastPathComponent.contains("トゲ抜き中") == true)
        session.format="flac"
        session.highpass=true
        session.target = -14
        let reopened=ExportSession(root:root,defaults:defaults)
        precondition(reopened.setting == .maximum && reopened.deHarsh == .medium && reopened.deHarshStrength == .medium
            && reopened.highpass && reopened.format=="flac" && reopened.target == -14 && !reopened.matchSelection)
        session.deHarsh = .off
        session.selected=Set(session.files)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.written.count==2 && session.written.values.allSatisfy { $0.pathExtension=="flac" })
        precondition(session.belowTarget==2 && session.results.count==2 && session.progress==1)
        precondition(session.results.values.allSatisfy { $0.contains("GR ") })
        precondition(session.result!.lastPathComponent.contains("最高補正 -14 LUFS FLAC"))
        let reference=session.written[selected]!
        session.target = -10
        precondition(ExportSession(root:root,defaults:defaults).target == -10)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.written.count==2 && session.belowTarget==2)
        precondition(session.result!.lastPathComponent.contains("最高補正 -10 LUFS FLAC"))
        precondition(session.results.values.allSatisfy { $0.contains("GR 8.0 dB") })
        for _ in 0..<8 {
            session.measureReference(dir.appending(path:"missing.wav"))
            try await waitForReference(session)
            precondition(!session.canExport)
        }
        session.clearReference()
        precondition(session.canExport)
        session.measureReference(reference)
        precondition(!session.canExport)
        try await waitForReference(session)
        let goal=session.reference.target!
        precondition(goal < -14 && session.canExport)
        precondition(ExportSession(root:root,defaults:defaults).reference.target == nil)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.result!.lastPathComponent.contains(String(format:"%g LUFS FLAC",goal)))
        precondition(session.written.count==2 && session.belowTarget==0)
        precondition(ExportSession.Reference.measured("loud",-6).target == -8)
        session.restoreDefaults()
        precondition(session.reference.target==nil)
        precondition(session.deHarsh == .gentle)
        precondition(ExportSession(root:root,defaults:defaults).isDefault && session.destination==dir && session.selected.count==2)
        print("PASS stored settings, defaults, GR threshold and output folder")
        session.load([dir])
        while session.scanning {try await Task.sleep(for:.milliseconds(50))}
        precondition(session.files.count==2)
        session.start()
        session.stop()
        while session.busy {try await Task.sleep(for:.milliseconds(100))}
        precondition(session.written.isEmpty && session.result==nil)
        precondition(session.wasCancelled && session.completionState == .cancelled
            && session.message.contains("中止しました") && session.message.contains("未処理 2 曲"))
        print("PASS selected source, each preset, destination, rescan, cancellation")

        session.deHarsh = .gentle
        session.target = -14
        session.highpass = true
        session.format = "wav"
        session.matchSelection = true
        session.selected=[session.files[0]]
        session.message="前回の結果"
        session.results[session.files[0]]="前回の値"
        let beforeSource=session.source, beforeFiles=session.files, beforeSelected=session.selected
        let beforeDestination=session.destination, beforeFormat=session.format
        session.masteringMode = .restore
        precondition(session.message.isEmpty && session.results.isEmpty && session.outcomes.isEmpty && session.runMode == nil)
        precondition(!session.busy)
        precondition(session.source==beforeSource && session.files==beforeFiles && session.selected==beforeSelected
            && session.destination==beforeDestination && session.format==beforeFormat)
        precondition(session.setting == .natural && session.deHarsh == .gentle && session.target == -14
            && session.highpass && session.matchSelection && !session.apollo)
        precondition(ExportSession(root:root,defaults:defaults).masteringMode == .restore)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        let restoreFile=session.files[0]
        precondition(session.written.count==1 && session.failures.isEmpty && session.result != nil)
        precondition(session.matchedLevel == nil)
        precondition(session.result!.lastPathComponent.contains("リストア β"))
        precondition(session.message.contains("リストア β"))
        guard let restoreOutcome=session.outcomes[restoreFile] else { preconditionFailure("restore outcome missing") }
        precondition(restoreOutcome.mode == .restore && !restoreOutcome.failed)
        precondition(restoreOutcome.restoreStatus == "off" || restoreOutcome.restoreStatus == "reduced")
        precondition(restoreOutcome.statusLine.contains("リストア β") && restoreOutcome.statusLine.contains("Apollo: OFF"))
        precondition(session.results[restoreFile] != nil && tryCheck(session.result!))
        let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:session.result!.appending(path:"export.json"))) as? [String:Any]
        precondition(manifest?["masteringMode"] as? String == "restore")
        precondition((manifest?["tracks"] as? [[String:Any]])?.first?["restoreStatus"] as? String == restoreOutcome.restoreStatus)
        let restoreFiles=session.files, restoreSelected=session.selected
        session.masteringMode = .standard
        precondition(!session.busy && session.written.isEmpty && session.results.isEmpty && session.outcomes.isEmpty
            && session.result == nil && session.message.isEmpty && session.runMode == nil)
        precondition(session.files==restoreFiles && session.selected==restoreSelected && session.format=="wav"
            && session.deHarsh == .gentle && session.target == -14 && session.highpass && session.matchSelection)
        session.restoreDefaults()
        precondition(session.masteringMode == .standard && session.isDefault)
        precondition(ExportSession(root:root,defaults:defaults).masteringMode == .standard)
        print("PASS mastering mode switch preserves selection/settings, clears old results, records restore outcome")

        let legacyName="StudioLegacy-"+UUID().uuidString
        let legacyDefaults=UserDefaults(suiteName:legacyName)!
        defer { legacyDefaults.removePersistentDomain(forName:legacyName) }
        legacyDefaults.set(false,forKey:"exportHighpass")
        legacyDefaults.set("off",forKey:"exportDeHarsh")
        legacyDefaults.set(false,forKey:"exportMatchSelection")
        legacyDefaults.set(-17.5,forKey:"exportTarget")
        legacyDefaults.set("wav",forKey:"exportFormat")
        legacyDefaults.set("strong",forKey:"exportSetting")
        legacyDefaults.set("strong",forKey:"exportCorrection")
        legacyDefaults.set("restore",forKey:"exportMasteringMode")
        legacyDefaults.set(2,forKey:"exportIntraTrackLevel")
        let legacy=ExportSession(root:root,defaults:legacyDefaults)
        precondition(legacy.masteringMode == .restore && legacy.setting == .strong)
        precondition(legacy.deHarsh == .off && legacy.highpass == false && legacy.matchSelection == false)
        precondition(!legacy.intraTrackLevel)
        precondition(legacy.target == -17.5 && legacy.format == "wav" && !legacy.isDefault)
        legacy.setDeHarshEnabled(true)
        precondition(legacy.deHarsh == .gentle)
        legacy.setDeHarshStrength(.extreme)
        legacy.setDeHarshEnabled(false)
        let legacyReopened=ExportSession(root:root,defaults:legacyDefaults)
        precondition(legacyReopened.deHarsh == .off && legacyReopened.deHarshStrength == .extreme)
        legacyReopened.setDeHarshEnabled(true)
        precondition(legacyReopened.deHarsh == .extreme)
        legacyReopened.restoreDefaults()
        precondition(legacyReopened.isDefault && legacyReopened.deHarsh == .gentle
            && legacyReopened.deHarshStrength == .gentle && legacyReopened.target == -14
            && legacyReopened.highpass && legacyReopened.matchSelection
            && !legacyReopened.intraTrackLevel && legacyReopened.format == "alac")
        print("PASS legacy OFF and valid old values survive, invalid values use v6 defaults")

        let sideDefaultsName="StudioSide-"+UUID().uuidString
        let sideDefaults=UserDefaults(suiteName:sideDefaultsName)!
        defer { sideDefaults.removePersistentDomain(forName:sideDefaultsName) }
        sideDefaults.set("invalid",forKey:"exportSideClarity")
        precondition(!ExportSession(root:root,defaults:sideDefaults).sideClarity)
        sideDefaults.set(1,forKey:"exportSideClarity")
        precondition(!ExportSession(root:root,defaults:sideDefaults).sideClarity)
        let sideSession=ExportSession(root:root,defaults:sideDefaults)
        precondition(!sideSession.sideClarity)
        sideSession.sideClarity = true
        precondition(sideSession.sideClarity && !sideSession.isDefault)
        precondition(ExportSession(root:root,defaults:sideDefaults).sideClarity)
        precondition(sideSession.masteringMode == .standard && sideSession.activeRestoreOptions.isEmpty)
        precondition(!sideSession.appliedSettingChips.contains("左右の滲み抑制"))
        sideSession.masteringMode = .restore
        precondition(sideSession.activeRestoreOptions == ["sideClarity": true])
        precondition(sideSession.activeRestoreOptionCount == 1)
        precondition(sideSession.appliedSettingChips.contains("左右の滲み抑制"))
        sideSession.message="前回の結果"
        sideSession.result=dir
        sideSession.progress=0.4
        sideSession.sideClarity=false
        precondition(sideSession.message.isEmpty && sideSession.result == nil && sideSession.progress == 0)
        precondition(sideSession.activeRestoreOptionCount == 0)
        sideSession.sideClarity=true
        sideSession.masteringMode = .standard
        precondition(sideSession.sideClarity && sideSession.activeRestoreOptions.isEmpty)
        precondition(!sideSession.appliedSettingChips.contains("左右の滲み抑制"))
        sideSession.masteringMode = .restore
        precondition(sideSession.activeRestoreOptions == ["sideClarity": true])
        sideSession.restoreDefaults()
        precondition(sideSession.isDefault && !sideSession.sideClarity && sideSession.masteringMode == .standard)
        precondition(!ExportSession(root:root,defaults:sideDefaults).sideClarity)
        let appliedEvent=JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"off",
            restoreOptions:RestoreOptionsEvent(sideClarity:RestoreOptionEvent(
                requested:true, applied:true, status:"applied", reason:"applied", reasonText:"適用"
            ))
        )
        let appliedOutcome=TrackOutcome(event:appliedEvent,fallbackMode:.restore)
        precondition(appliedOutcome.sideClarityRequested && appliedOutcome.sideClarityApplied)
        precondition(appliedOutcome.statusLine.contains("全区間見送り")
            && appliedOutcome.statusLine.contains("左右の滲みを抑制"))
        let skippedEvent=JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"off",
            restoreOptions:RestoreOptionsEvent(sideClarity:RestoreOptionEvent(
                requested:true, applied:false, status:"no-multiband-block", reason:"no-multiband-block",
                reasonText:"複数帯域条件に該当する4秒区間なし"
            ))
        )
        let skippedOutcome=TrackOutcome(event:skippedEvent,fallbackMode:.restore)
        precondition(skippedOutcome.statusLine.contains("左右の滲み見送り"))
        precondition(skippedOutcome.restoreOptionDetail == "複数帯域条件に該当する4秒区間なし")
        let fallbackEvent=JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"fallback", fallbackReason:"軽減処理を適用できませんでした",
            restoreOptions:RestoreOptionsEvent(sideClarity:RestoreOptionEvent(
                requested:true, applied:false, status:"restore-fallback", reason:"restore-fallback",
                reasonText:"標準処理へ復帰したため休止"
            ))
        )
        let fallbackOutcome=TrackOutcome(event:fallbackEvent,fallbackMode:.restore)
        precondition(fallbackOutcome.statusLine.contains("左右の滲み休止"))
        let localizedEvent=JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"off",
            apolloRequested:true, apolloApplied:false, apolloInferenceExecuted:true,
            restoreOptions:RestoreOptionsEvent(localizedApollo:RestoreOptionEvent(
                requested:true, applied:false, status:"no-deficit-improvement",
                reason:"no-deficit-improvement",
                reasonText:"Apolloで解析しましたが、補正が必要な高域の落ち込みは見つかりませんでした",
                changedSeconds:0, inferenceExecuted:true, candidateSeconds:7.4, mixedSeconds:0
            ))
        )
        let localizedOutcome=TrackOutcome(event:localizedEvent,fallbackMode:.restore)
        precondition(localizedOutcome.requestedOptionCount == 1
            && localizedOutcome.appliedOptionCount == 0
            && localizedOutcome.apolloInferenceExecuted && !localizedOutcome.apolloApplied)
        precondition(localizedOutcome.apolloText == "Apollo限定: 見送り")
        precondition(localizedOutcome.optionState(
            for:"localizedApollo",
            event:localizedOutcome.restoreOptions!.localizedApollo!) == .skipped)
        let stemReverted=TrackOutcome(event:JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"off",
            restoreOptions:RestoreOptionsEvent(stemRepair:RestoreOptionEvent(
                requested:true, applied:false, reason:"runtime-failed",
                reasonText:"分離ランタイムが失敗したため2mixへ復帰"
            ))
        ), fallbackMode:.restore)
        precondition(stemReverted.optionState(
            for:"stemRepair",
            event:stemReverted.restoreOptions!.stemRepair!) == .reverted)
        let failedTrackOutcome=TrackOutcome(event:JobEvent(
            kind:"failed", message:"保存できません", masteringMode:"restore", restoreStatus:"failed",
            restoreOptions:RestoreOptionsEvent(body:RestoreOptionEvent(
                requested:true, applied:true, reason:"applied", reasonText:"適用"
            ))
        ), fallbackMode:.restore, failed:true)
        precondition(failedTrackOutcome.optionState(
            for:"body",
            event:failedTrackOutcome.restoreOptions!.body!) == .notEvaluated)
        let oldOutcome=TrackOutcome(event:JobEvent(
            kind:"saved", masteringMode:"restore", restoreStatus:"off"
        ), fallbackMode:.restore)
        precondition(oldOutcome.requestedOptionCount == nil
            && oldOutcome.appliedOptionCount == 0
            && !oldOutcome.hasRestoreOptionRecord)
        print("PASS sideClarity persists as Boolean, is dormant in standard, resets results, and status labels distinguish apply/skip/fallback")

        let deterministicOutA=dir.appending(path:"deterministic-a")
        let deterministicOutB=dir.appending(path:"deterministic-b")
        try fm.createDirectory(at:deterministicOutA,withIntermediateDirectories:true)
        try fm.createDirectory(at:deterministicOutB,withIntermediateDirectories:true)
        session.load([fixture])
        while session.scanning { try await Task.sleep(for:.milliseconds(50)) }
        session.setting = .natural
        session.deHarsh = .gentle
        session.target = -14
        session.highpass = true
        session.format = "wav"
        session.matchSelection = false
        session.destination = deterministicOutA
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.written.count == 1 && session.failures.isEmpty)
        let firstAudio = try Data(contentsOf:session.written.values.first!)
        let firstResult = session.results.values.first
        session.destination = deterministicOutB
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.written.count == 1 && session.failures.isEmpty)
        let secondAudio = try Data(contentsOf:session.written.values.first!)
        precondition(session.results.values.first == firstResult && firstResult != nil)
        let pcmDelta = maxPCMDelta(firstAudio,secondAudio)
        precondition(pcmDelta != nil && pcmDelta! <= 2,"De-Harsh output drifted by \(String(describing:pcmDelta)) 24-bit steps")
        session.deHarsh = .off
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.written.count == 1 && session.failures.isEmpty)
        let offFirst = try Data(contentsOf:session.written.values.first!)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.written.count == 1 && session.failures.isEmpty)
        let offSecond = try Data(contentsOf:session.written.values.first!)
        precondition(offFirst == offSecond)
        print("PASS identical v6 settings produce matching measurements, <=2 LSB with De-Harsh, and identical OFF WAV bytes")

        session.intraTrackLevel = true
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(session.written.count == 1 && session.failures.isEmpty && session.result != nil)
        precondition(session.result!.lastPathComponent.contains("・曲内音量補正"))
        let intraManifest = try JSONSerialization.jsonObject(
            with:Data(contentsOf:session.result!.appending(path:"export.json"))
        ) as? [String:Any]
        precondition(intraManifest?["intraTrackLevel"] as? Bool == true)
        let intraTrack = (intraManifest?["tracks"] as? [[String:Any]])?.first?["intraTrackLevel"] as? [String:Any]
        precondition(intraTrack?["requested"] as? Bool == true)
        if intraTrack?["applied"] as? Bool == true {
            precondition((intraTrack?["maxReductionDb"] as? Double ?? 0) > 0)
            precondition(((intraTrack?["segments"] as? [[String:Any]])?.isEmpty == false))
        } else {
            precondition((intraTrack?["skipReason"] as? String)?.isEmpty == false)
        }
        session.intraTrackLevel = false
        print("PASS intra-track setting produces the folder suffix and per-track export record")

        let sideExportDefaultsName="StudioSideExport-"+UUID().uuidString
        let sideExportDefaults=UserDefaults(suiteName:sideExportDefaultsName)!
        defer { sideExportDefaults.removePersistentDomain(forName:sideExportDefaultsName) }
        let sideOut=dir.appending(path:"side-export")
        try fm.createDirectory(at:sideOut,withIntermediateDirectories:true)
        let sideExport=ExportSession(root:root,defaults:sideExportDefaults)
        sideExport.destination=sideOut
        sideExport.load([fixture])
        while sideExport.scanning { try await Task.sleep(for: .milliseconds(50)) }
        sideExport.selected=Set(sideExport.files)
        sideExport.masteringMode = .restore
        sideExport.sideClarity = true
        sideExport.setting = .natural
        sideExport.deHarsh = .off
        sideExport.target = -14
        sideExport.highpass = true
        sideExport.format = "wav"
        sideExport.matchSelection = false
        sideExport.intraTrackLevel = false
        sideExport.start()
        while sideExport.busy { try await Task.sleep(for: .milliseconds(50)) }
        precondition(sideExport.written.count == 1 && sideExport.failures.isEmpty && sideExport.result != nil)
        precondition(sideExport.result!.lastPathComponent.contains("左右の滲み抑制"))
        guard let sideOutcome=sideExport.outcomes.values.first else { preconditionFailure("side outcome missing") }
        precondition(sideOutcome.sideClarityRequested && !sideOutcome.sideClarityApplied)
        precondition(sideOutcome.statusLine.contains("左右の滲み"))
        precondition(sideExport.message.contains("滲み"))
        let sideManifest=try JSONSerialization.jsonObject(
            with:Data(contentsOf:sideExport.result!.appending(path:"export.json"))
        ) as? [String:Any]
        let manifestOptions=sideManifest?["restoreOptions"] as? [String:Any]
        precondition(manifestOptions?["sideClarity"] as? Bool == true)
        let manifestSide=((sideManifest?["tracks"] as? [[String:Any]])?.first?["restoreOptions"] as? [String:Any])?["sideClarity"] as? [String:Any]
        precondition(manifestSide?["requested"] as? Bool == true && manifestSide?["applied"] as? Bool == false)
        precondition((manifestSide?["reason"] as? String)?.isEmpty == false)
        let onAudio=try Data(contentsOf:sideExport.written.values.first!)
        sideExport.sideClarity = false
        sideExport.start()
        while sideExport.busy { try await Task.sleep(for: .milliseconds(50)) }
        precondition(sideExport.written.count == 1 && sideExport.failures.isEmpty && sideExport.result != nil)
        let offOutcome=sideExport.outcomes.values.first
        precondition(offOutcome?.sideClarityRequested == false)
        let offManifest=try JSONSerialization.jsonObject(
            with:Data(contentsOf:sideExport.result!.appending(path:"export.json"))
        ) as? [String:Any]
        precondition(offManifest?["restoreOptions"] == nil)
        let offAudio=try Data(contentsOf:sideExport.written.values.first!)
        let sidePCMDelta=maxPCMDelta(onAudio,offAudio)
        precondition(sidePCMDelta == 0, "skipped sideClarity PCM differs from OFF: \(String(describing:sidePCMDelta))")
        print("PASS sideClarity export wiring, folder suffix, manifest record, and skipped-OFF PCM compatibility")

        let outcomeDefaultsName="StudioOutcome-"+UUID().uuidString
        let outcomeDefaults=UserDefaults(suiteName:outcomeDefaultsName)!
        defer { outcomeDefaults.removePersistentDomain(forName:outcomeDefaultsName) }
        let outcomeOut=dir.appending(path:"outcome-exports")
        try fm.createDirectory(at:outcomeOut,withIntermediateDirectories:true)
        let outcomeSession=ExportSession(root:root,defaults:outcomeDefaults)
        outcomeSession.destination=outcomeOut
        outcomeSession.deHarsh = .off
        outcomeSession.matchSelection = false
        let valid=dir.appending(path:"valid.wav")
        let broken=dir.appending(path:"broken.mp3")
        try fm.copyItem(at:fixture,to:valid)
        try Data("broken".utf8).write(to:broken)
        outcomeSession.load([valid,broken])
        while outcomeSession.scanning { try await Task.sleep(for:.milliseconds(50)) }
        precondition(outcomeSession.files.count == 2)
        outcomeSession.start()
        while outcomeSession.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(outcomeSession.written.count == 1 && outcomeSession.failures.count == 1
            && outcomeSession.completionState == .partial && !outcomeSession.wasCancelled)
        print("PASS completion state: partial failure")

        let allBroken=dir.appending(path:"all-broken")
        try fm.createDirectory(at:allBroken,withIntermediateDirectories:true)
        for index in 0..<2 {
            try fm.copyItem(at:broken,to:allBroken.appending(path:"broken-\(index).mp3"))
        }
        outcomeSession.load([allBroken])
        while outcomeSession.scanning { try await Task.sleep(for:.milliseconds(50)) }
        precondition(outcomeSession.files.count == 2)
        outcomeSession.start()
        while outcomeSession.busy { try await Task.sleep(for:.milliseconds(50)) }
        precondition(outcomeSession.written.isEmpty && outcomeSession.failures.count == 2
            && outcomeSession.result == nil && outcomeSession.completionState == .failed
            && !outcomeSession.wasCancelled && outcomeSession.message.contains("失敗 2 曲"))
        print("PASS completion state: all failed")

        let cancelFolder=dir.appending(path:"cancel-many")
        try fm.createDirectory(at:cancelFolder,withIntermediateDirectories:true)
        for index in 1...12 {
            try fm.copyItem(at:fixture,to:cancelFolder.appending(path:String(format:"cancel-%02d.wav",index)))
        }
        outcomeSession.load([cancelFolder])
        while outcomeSession.scanning { try await Task.sleep(for:.milliseconds(50)) }
        precondition(outcomeSession.files.count == 12)
        outcomeSession.start()
        let cancelDeadline=ContinuousClock.now.advanced(by:.seconds(60))
        while outcomeSession.busy && outcomeSession.written.isEmpty && ContinuousClock.now < cancelDeadline {
            try await Task.sleep(for:.milliseconds(5))
        }
        precondition(outcomeSession.busy && !outcomeSession.written.isEmpty,
            "expected at least one saved track before requesting cancellation")
        outcomeSession.stop()
        while outcomeSession.busy { try await Task.sleep(for:.milliseconds(20)) }
        precondition(outcomeSession.wasCancelled && outcomeSession.completionState == .cancelled
            && outcomeSession.message.contains("中止しました")
            && outcomeSession.message.contains("未処理 \(12 - outcomeSession.written.count) 曲"))
        precondition(outcomeSession.written.count >= 1 && outcomeSession.written.count < 12)
        precondition(outcomeSession.result != nil)
        print("PASS completion state: cancelled after partial save")

        let edgeDefaultsName="StudioCompletionEdge-"+UUID().uuidString
        let edgeDefaults=UserDefaults(suiteName:edgeDefaultsName)!
        defer { edgeDefaults.removePersistentDomain(forName:edgeDefaultsName) }
        let edgeSession=ExportSession(root:root,defaults:edgeDefaults)
        let edgeFolder=dir.appending(path:"completion-edge")
        try fm.createDirectory(at:edgeFolder,withIntermediateDirectories:true)
        let edgeTracks=(0..<3).map { dir.appending(path:"edge-\($0).wav") }
        let edgeWritten=Dictionary(uniqueKeysWithValues:edgeTracks.enumerated().map { index,url in
            (url,edgeFolder.appending(path:"track-\(index+1).wav"))
        })
        edgeSession.applyCompletionFixture(mode:.standard,cancelled:true,runError:nil,runTotal:3,written:edgeWritten)
        precondition(edgeSession.completionState == .cancelled
            && edgeSession.result?.standardizedFileURL.path == edgeFolder.standardizedFileURL.path,
            "cancel must win and keep saved output accessible even after every track was written")
        edgeSession.applyCompletionFixture(
            mode:.standard,
            cancelled:false,
            runError:"export.json を書き込めません",
            runTotal:3,
            written:edgeWritten
        )
        precondition(edgeSession.completionState == .failed
            && edgeSession.result?.standardizedFileURL.path == edgeFolder.standardizedFileURL.path,
            "overall error must win and keep saved output accessible after every track was written")
        edgeSession.applyCompletionFixture(mode:.standard,cancelled:false,runError:nil,runTotal:3,written:edgeWritten)
        precondition(edgeSession.completionState == .completed
            && edgeSession.result?.standardizedFileURL.path == edgeFolder.standardizedFileURL.path)
        print("PASS completion precedence: cancel and overall error win over saved files while result stays accessible")

        let guardRoot=dir.appending(path:"data-guard")
        let guardLibrary=guardRoot.appending(path:"Library")
        let guardAnalysis=guardRoot.appending(path:"analysis")
        let guardAddons=guardRoot.appending(path:"Addons/Apollo")
        for folder in [guardLibrary,guardAnalysis,guardAddons] {
            try fm.createDirectory(at:folder,withIntermediateDirectories:true)
        }
        let normalImport=guardLibrary.appending(path:String(repeating:"a",count:64))
        try fm.createDirectory(at:normalImport,withIntermediateDirectories:true)
        try Data("{}".utf8).write(to:normalImport.appending(path:"song.json"))
        precondition(!AppDataSafety.containsExportedWorks(in:guardLibrary))
        let guardAddon=ApolloAddon(root:guardRoot)
        let protectedDestinations=[
            guardLibrary,guardLibrary.appending(path:"new/nested"),guardAnalysis,
            guardAnalysis.appending(path:"new"),guardAddons,guardAddons.appending(path:"new"),
        ]
        precondition(protectedDestinations.allSatisfy {
            AppDataSafety.isProtectedDestination($0,addonRoot:guardRoot,addonFolder:guardAddon.folderURL)
        })
        let libraryLink=dir.appending(path:"library-symlink")
        try fm.createSymbolicLink(at:libraryLink,withDestinationURL:guardLibrary)
        precondition(AppDataSafety.isProtectedDestination(libraryLink,addonRoot:guardRoot,addonFolder:guardAddon.folderURL))
        precondition(!AppDataSafety.isProtectedDestination(dir.appending(path:"safe-output"),addonRoot:guardRoot,addonFolder:guardAddon.folderURL))

        let guardDefaultsName="StudioGuard-"+UUID().uuidString
        let guardDefaults=UserDefaults(suiteName:guardDefaultsName)!
        defer { guardDefaults.removePersistentDomain(forName:guardDefaultsName) }
        guardDefaults.set(guardLibrary,forKey:"masterDestination")
        let guardSession=ExportSession(root:dir,defaults:guardDefaults,addon:guardAddon)
        precondition(guardSession.destination == dir.appending(path:"output",directoryHint:.isDirectory))
        precondition(guardDefaults.object(forKey:"masterDestination") == nil)
        guardSession.destination=guardLibrary
        guardSession.load([fixture])
        while guardSession.scanning { try await Task.sleep(for:.milliseconds(50)) }
        guardSession.selected=Set(guardSession.files)
        guardSession.start()
        precondition(!guardSession.busy && guardSession.written.isEmpty && guardSession.message.contains("保存先"))
        print("PASS protected destinations reject managed folders, nested paths, symlinks and saved defaults")

        let exported=guardLibrary.appending(path:"2026-12-27 120000 自然補正 -17.5 LUFS ALAC")
        try fm.createDirectory(at:exported,withIntermediateDirectories:true)
        try Data("{}".utf8).write(to:exported.appending(path:"export.json"))
        let legacyExport=guardAnalysis.appending(path:"2026-12-27 120001 補正なし -14 LUFS WAV")
        try fm.createDirectory(at:legacyExport,withIntermediateDirectories:true)
        let addonExport=guardAddons.appending(path:"2026-12-27 120002 最高補正 -10 LUFS FLAC")
        try fm.createDirectory(at:addonExport,withIntermediateDirectories:true)
        try Data("{}".utf8).write(to:addonExport.appending(path:"export.json"))
        precondition(AppDataSafety.containsExportedWorks(in:guardLibrary))
        precondition(AppDataSafety.containsExportedWorks(in:guardAnalysis))
        precondition(AppDataSafety.containsExportedWorks(in:guardAddon.folderURL))
        let keep=guardAddons.appending(path:"keep.txt")
        try Data("keep".utf8).write(to:keep)
        guardAddon.delete()
        precondition(fm.fileExists(atPath:keep.path) &&
            fm.fileExists(atPath:addonExport.appending(path:"export.json").path))
        guardSession.message=""
        guardSession.deleteApolloAddon()
        precondition(guardSession.message.contains("Apollo") && fm.fileExists(atPath:keep.path))
        print("PASS mixed exported works are detected and block add-on deletion")

        let optionRoot=dir.appending(path:"option-addons")
        let optionApolloFolder=optionRoot.appending(path:"Addons/Apollo")
        let optionStemFolder=optionRoot.appending(path:"Addons/Stems")
        try fm.createDirectory(at:optionApolloFolder,withIntermediateDirectories:true)
        try fm.createDirectory(at:optionStemFolder,withIntermediateDirectories:true)
        let apolloPayload=Data(repeating:3,count:4096)
        try apolloPayload.write(to:optionApolloFolder.appending(path:"apollo-orig.gguf"))
        let apolloSpec=ApolloAddonSpec(downloadURL:URL(string:"https://example.invalid/apollo.gguf")!,
            byteCount:Int64(apolloPayload.count),sha256:String(repeating:"0",count:64))
        let stemPayload=Data(repeating:9,count:4096)
        let stemDigest=SHA256.hash(data:stemPayload).map { String(format:"%02x",$0) }.joined()
        try stemPayload.write(to:optionStemFolder.appending(path:"bs-roformer-ep368-q8_0.gguf"))
        let stemSpec=StemAddonSpec(downloadURL:URL(string:"https://example.invalid/stem.gguf")!,
            byteCount:Int64(stemPayload.count),sha256:stemDigest)
        let optionAddon=ApolloAddon(root:optionRoot,spec:apolloSpec)
        setenv("CHIKA_TEST_STEM_VERIFY_DELAY_MS","250",1)
        let optionStem=StemAddon(root:optionRoot,spec:stemSpec)
        precondition(optionStem.isVerifying, "startup verification must be asynchronous")
        let pendingDefaultsName="StudioPendingStem-"+UUID().uuidString
        let pendingDefaults=UserDefaults(suiteName:pendingDefaultsName)!
        defer { pendingDefaults.removePersistentDomain(forName:pendingDefaultsName) }
        pendingDefaults.set(true,forKey:"exportStemRepair")
        let pendingSession=ExportSession(root:root,defaults:pendingDefaults,
            addon:optionAddon,stemAddon:optionStem)
        pendingSession.masteringMode = .restore
        precondition(pendingSession.stemRepair
            && pendingDefaults.object(forKey:"exportStemRepair") as? Bool == true,
            "verification must not erase the saved ON preference")
        precondition(pendingSession.locked
            && !pendingSession.activeRestoreOptions.keys.contains("stemRepair"),
            "the option stays held while verification runs")
        let lockedDestination=pendingSession.destination
        pendingSession.restoreDefaults()
        precondition(pendingSession.masteringMode == .restore,
            "reset must be blocked while add-on verification runs")
        pendingSession.load([fixture])
        precondition(pendingSession.files.isEmpty,
            "input selection must be blocked while add-on verification runs")
        pendingSession.measureReference(fixture)
        if case .none = pendingSession.reference {} else {
            preconditionFailure("reference measurement must be blocked while verification runs")
        }
        pendingSession.clearReference()
        precondition(pendingSession.destination == lockedDestination)
        pendingSession.files=[fixture]
        pendingSession.selected=[]
        pendingSession.toggleSelection(fixture)
        precondition(pendingSession.selected.isEmpty,
            "queue selection must be blocked while verification runs")
        await optionStem.waitForVerification()
        unsetenv("CHIKA_TEST_STEM_VERIFY_DELAY_MS")
        precondition(!pendingSession.locked
            && pendingSession.activeRestoreOptions.keys.contains("stemRepair")
            && optionAddon.isInstalled && optionStem.isInstalled)
        pendingSession.toggleSelection(fixture)
        precondition(pendingSession.selected.contains(fixture),
            "queue selection resumes after verification completes")
        pendingSession.load([fixture])
        while pendingSession.scanning { try await Task.sleep(for:.milliseconds(50)) }
        precondition(pendingSession.files.count == 1,
            "input selection resumes after verification completes")
        pendingSession.target = ExportSession.cdTarget
        pendingSession.measureReference(fixture)
        try await waitForReference(pendingSession)
        precondition(pendingSession.reference.target != nil,
            "reference measurement resumes after verification completes")
        pendingSession.clearReference()
        pendingSession.restoreDefaults()
        precondition(pendingSession.masteringMode == .standard && pendingSession.isDefault,
            "reset resumes after verification completes")
        let optionDefaultsName="StudioAllOptions-"+UUID().uuidString
        let optionDefaults=UserDefaults(suiteName:optionDefaultsName)!
        defer { optionDefaults.removePersistentDomain(forName:optionDefaultsName) }
        let optionSession=ExportSession(root:root,defaults:optionDefaults,addon:optionAddon,stemAddon:optionStem)
        precondition(optionSession.activeRestoreOptions.isEmpty)
        optionSession.sideClarity=true
        optionSession.upperSide=true
        optionSession.preserveAir=true
        optionSession.presence=true
        optionSession.body=true
        optionSession.localizedApollo=true
        optionSession.stemRepair=true
        optionSession.apollo=true
        optionSession.masteringMode = .restore
        precondition(optionSession.activeRestoreOptionCount==7)
        precondition(Set(optionSession.activeRestoreOptions.keys)==[
            "sideClarity","upperSide","preserveAir","presence","body","localizedApollo","stemRepair"])
        for chip in ["左右の滲み抑制","超高域の広がり","高域の抜け","中高域の濁り抑制",
                     "中低域の厚み","Apollo限定","2ステム補正"] {
            precondition(optionSession.appliedSettingChips.contains(chip),chip)
        }
        let reopenedOptions=ExportSession(root:root,defaults:optionDefaults,
            addon:ApolloAddon(root:optionRoot,spec:apolloSpec),
            stemAddon:StemAddon(root:optionRoot,spec:stemSpec))
        precondition(reopenedOptions.masteringMode == .restore
            && reopenedOptions.upperSide && reopenedOptions.preserveAir
            && reopenedOptions.presence && reopenedOptions.body
            && reopenedOptions.localizedApollo && reopenedOptions.stemRepair
            && reopenedOptions.apollo && reopenedOptions.activeRestoreOptionCount==7)
        optionSession.masteringMode = .standard
        precondition(optionSession.activeRestoreOptions.isEmpty)
        precondition(!optionSession.appliedSettingChips.contains("2ステム補正"))
        optionSession.masteringMode = .restore
        precondition(optionSession.activeRestoreOptionCount==7)
        optionSession.deHarsh = .off
        precondition(optionSession.preserveAir && !optionSession.activeRestoreOptions.keys.contains("preserveAir")
            && optionSession.activeRestoreOptionCount==6
            && !optionSession.appliedSettingChips.contains("高域の抜け"))
        optionSession.deHarsh = .gentle
        precondition(optionSession.activeRestoreOptionCount==7)
        optionSession.apollo = false
        precondition(optionSession.localizedApollo
            && !optionSession.activeRestoreOptions.keys.contains("localizedApollo")
            && optionSession.activeRestoreOptionCount==6)
        optionSession.apollo = true
        precondition(optionSession.activeRestoreOptionCount==7)
        optionSession.busy=true
        precondition(optionSession.locked && optionSession.controlsLocked)
        optionSession.deleteApolloAddon()
        optionSession.deleteStemAddon()
        precondition(ApolloAddon(root:optionRoot,spec:apolloSpec).isInstalled
            && StemAddon(root:optionRoot,spec:stemSpec).isInstalled
            && optionSession.localizedApollo && optionSession.stemRepair)
        optionSession.busy=false
        optionSession.deleteApolloAddon()
        precondition(!optionAddon.isInstalled && !optionSession.apollo && !optionSession.localizedApollo)
        precondition(StemAddon(root:optionRoot,spec:stemSpec).isInstalled)
        optionSession.deleteStemAddon()
        precondition(!optionStem.isInstalled && !optionSession.stemRepair)
        optionSession.restoreDefaults()
        precondition(optionSession.isDefault && optionSession.activeRestoreOptions.isEmpty)
        precondition(!optionSession.sideClarity && !optionSession.upperSide && !optionSession.preserveAir
            && !optionSession.presence && !optionSession.body && !optionSession.localizedApollo
            && !optionSession.stemRepair)
        // A failed verification must not leave the saved ON value active.
        let failedRoot=dir.appending(path:"failed-options")
        let failedFile=failedRoot.appending(path:"Addons/Stems/bs-roformer-ep368-q8_0.gguf")
        try fm.createDirectory(at:failedFile.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(repeating:7,count:stemPayload.count).write(to:failedFile)
        let failedDefaultsName="StudioFailedStem-"+UUID().uuidString
        let failedDefaults=UserDefaults(suiteName:failedDefaultsName)!
        defer { failedDefaults.removePersistentDomain(forName:failedDefaultsName) }
        failedDefaults.set(true,forKey:"exportStemRepair")
        setenv("CHIKA_TEST_STEM_VERIFY_DELAY_MS","250",1)
        let failedStem=StemAddon(root:failedRoot,spec:stemSpec)
        let failedSession=ExportSession(root:root,defaults:failedDefaults,
            addon:ApolloAddon(root:failedRoot,spec:apolloSpec),stemAddon:failedStem)
        precondition(failedStem.isVerifying && failedSession.stemRepair)
        await failedStem.waitForVerification()
        unsetenv("CHIKA_TEST_STEM_VERIFY_DELAY_MS")
        guard case .failed = failedStem.phase else {
            preconditionFailure("bad digest should fail verification: \(failedStem.phase)")
        }
        failedSession.reconcileStemVerification()
        precondition(!failedSession.stemRepair
            && failedDefaults.object(forKey:"exportStemRepair") as? Bool == false,
            "a failed verification clears the held option")

        let emptyRoot=dir.appending(path:"empty-options")
        let missingDefaultsName="StudioMissingAddons-"+UUID().uuidString
        let missingDefaults=UserDefaults(suiteName:missingDefaultsName)!
        defer { missingDefaults.removePersistentDomain(forName:missingDefaultsName) }
        missingDefaults.set(true,forKey:"exportLocalizedApollo")
        missingDefaults.set(true,forKey:"exportStemRepair")
        let missingSession=ExportSession(root:root,defaults:missingDefaults,
            addon:ApolloAddon(root:emptyRoot,spec:apolloSpec),
            stemAddon:StemAddon(root:emptyRoot,spec:stemSpec))
        precondition(!missingSession.localizedApollo && !missingSession.stemRepair)
        precondition(!missingSession.activeRestoreOptions.keys.contains("localizedApollo")
            && !missingSession.activeRestoreOptions.keys.contains("stemRepair"))
        precondition(missingDefaults.object(forKey:"exportLocalizedApollo") as? Bool == false)
        precondition(missingDefaults.object(forKey:"exportStemRepair") as? Bool == false)
        print("PASS all seven stored options, dependency gating, chips, reset, missing add-ons and delete locks")
    }
    @MainActor static func waitForReference(_ session: ExportSession) async throws {
        let deadline=ContinuousClock.now.advanced(by:.seconds(15))
        while session.measuring {
            precondition(ContinuousClock.now < deadline,"Reference measurement did not finish")
            try await Task.sleep(for:.milliseconds(50))
        }
    }
    static func tryCheck(_ directory: URL) -> Bool {
        let entries=try? FileManager.default.contentsOfDirectory(atPath:directory.path)
        guard let entries else { return false }
        return entries.contains("export.json") && entries.filter { $0 != "export.json" }.count == 1
    }
    static func wavPCM(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, String(bytes:bytes[0..<4],encoding:.ascii) == "RIFF",
              String(bytes:bytes[8..<12],encoding:.ascii) == "WAVE" else { return nil }
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = String(bytes:bytes[offset..<offset+4],encoding:.ascii)
            let size = Int(bytes[offset+4]) | Int(bytes[offset+5]) << 8
                | Int(bytes[offset+6]) << 16 | Int(bytes[offset+7]) << 24
            let start = offset + 8
            guard size >= 0, start + size <= bytes.count else { return nil }
            if id == "data" { return Data(bytes[start..<start+size]) }
            offset = start + size + (size & 1)
        }
        return nil
    }
    static func maxPCMDelta(_ first: Data, _ second: Data) -> Int? {
        guard let a = wavPCM(first), let b = wavPCM(second), a.count == b.count, a.count % 3 == 0 else { return nil }
        let x = [UInt8](a), y = [UInt8](b)
        var largest = 0
        for offset in stride(from:0, to:x.count, by:3) {
            let vx = Int(x[offset]) | Int(x[offset+1]) << 8 | Int(x[offset+2]) << 16
            let vy = Int(y[offset]) | Int(y[offset+1]) << 8 | Int(y[offset+2]) << 16
            let sx = (vx & 0x800000) != 0 ? vx - 0x1000000 : vx
            let sy = (vy & 0x800000) != 0 ? vy - 0x1000000 : vy
            largest = max(largest,abs(sx-sy))
        }
        return largest
    }
}
