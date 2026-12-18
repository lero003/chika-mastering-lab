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
        let session=ExportSession(root:root,defaults:defaults)
        precondition(session.isDefault)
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
        return entries?.count==1
    }
}
