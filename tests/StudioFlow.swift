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
        let session=ExportSession(root:root)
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
        }
        session.format="flac"
        session.highpass=true
        session.target = -14
        session.selected=Set(session.files)
        session.start()
        while session.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(session.written.count==2 && session.written.values.allSatisfy { $0.pathExtension=="flac" })
        precondition(session.belowTarget==2 && session.results.count==2 && session.progress==1)
        session.load([dir])
        while session.scanning {try await Task.sleep(for:.milliseconds(50))}
        precondition(session.files.count==2)
        session.start()
        session.stop()
        while session.busy {try await Task.sleep(for:.milliseconds(100))}
        precondition(session.written.isEmpty && session.result==nil)
        print("PASS selected source, each preset, destination, rescan, cancellation")
    }
    static func tryCheck(_ directory: URL) -> Bool {
        let entries=try? FileManager.default.contentsOfDirectory(atPath:directory.path)
        return entries?.count==1
    }
}
