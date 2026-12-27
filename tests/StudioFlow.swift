import Foundation
@main struct StudioCheck {
    @MainActor static func main() async throws {
        let fm=FileManager.default
        let root=URL(filePath:fm.currentDirectoryPath)
        let dir=root.appending(path:".build/studio-test-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:dir) }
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
        let session=ExportSession(root:root,defaults:defaults)
        precondition(session.isDefault)
        precondition(session.masteringMode == .standard)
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
        precondition(!session.isDefault)
        session.deHarsh = .off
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
        precondition(!ExportSession(root:root,defaults:defaults).matchSelection)
        session.restoreDefaults()
        precondition(!session.matchSelection && session.isDefault)
        try fm.removeItem(at:second)
        session.load([album])
        while session.scanning { try await Task.sleep(for:.milliseconds(50)) }
        session.selected=[selected]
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
            precondition(session.result!.lastPathComponent.contains("-17.5 LUFS ALAC"))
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
        precondition(reopened.setting == .maximum && reopened.deHarsh == .medium && reopened.highpass && reopened.format=="flac" && reopened.target == -14)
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
        precondition(session.deHarsh == .off)
        precondition(ExportSession(root:root,defaults:defaults).isDefault && session.destination==dir && session.selected.count==2)
        print("PASS stored settings, defaults, GR threshold and output folder")
        session.load([dir])
        while session.scanning {try await Task.sleep(for:.milliseconds(50))}
        precondition(session.files.count==2)
        session.start()
        session.stop()
        while session.busy {try await Task.sleep(for:.milliseconds(100))}
        precondition(session.written.isEmpty && session.result==nil)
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
}
