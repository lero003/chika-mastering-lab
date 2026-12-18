import Foundation
import AVFoundation
import AppKit

@main struct ImportFlow {
    @MainActor static func main() async throws {
        let root=URL(filePath:FileManager.default.currentDirectoryPath)
        let fm=FileManager.default
        let work=root.appending(path:".build/test-"+UUID().uuidString)
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:work) }
        let fixtures=work.appending(path:"試験 音源")
        try fm.createDirectory(at:fixtures,withIntermediateDirectories:true)
        let source=root.appending(path:".build/fixtures/1.wav")
        for name in ["01 音.wav","02 音.wav"] {
            try fm.copyItem(at:source,to:fixtures.appending(path:name))
        }
        try fm.copyItem(at:root.appending(path:".build/fixtures/2.wav"),to:fixtures.appending(path:"03.wav"))
        let player=Player()
        player.root=work
        let q=ImportQueue()
        q.start([fixtures],player)
        while q.busy { try await Task.sleep(for:.milliseconds(100)) }
        print(q.status,q.issues)
        precondition(q.issues.isEmpty && q.skipped==1 && q.added==2)
        let restored=Player()
        restored.root=work
        restored.open()
        precondition(restored.songs.count==2)
        for s in restored.songs {
            let a=try AudioSet(s,root:work)
            precondition(a.buffers.count==4)
            for cue in s.cues {
                let f=try AVAudioFile(forReading:work.appending(path:restored.sampleFile(cue)))
                precondition(f.length==415*4800)
            }
        }
        let dhRoot=work.appending(path:"DeHarsh 比較")
        try fm.createDirectory(at:dhRoot,withIntermediateDirectories:true)
        let dhSource=dhRoot.appending(path:"04 DeHarsh.wav")
        try fm.copyItem(at:source,to:dhSource)
        let dhPlayer=Player()
        dhPlayer.root=dhRoot
        let dhQueue=ImportQueue()
        dhQueue.start([dhSource],dhPlayer,deHarsh:.gentle,comparison:.deHarsh)
        while dhQueue.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(dhQueue.issues.isEmpty && dhQueue.added==1 && dhQueue.lastIDs.count==1)
        let dhSong=try dhPlayer.readImport(dhQueue.lastIDs[0])
        precondition(dhSong.comparesDeHarsh && dhSong.versionName(1)=="トゲ抜き 弱")
        precondition(dhSong.comparisonDescription.contains("トゲ抜き"))
        precondition(dhSong.outputs.count==3)
        precondition(dhSong.sources[1].hasSuffix("B トゲ抜き弱.m4a"))
        precondition(dhSong.sources[2].hasSuffix("C トゲ抜き中.m4a"))
        precondition(dhSong.sources[3].hasSuffix("D トゲ抜き強.m4a"))
        let dhAudio=try AudioSet(dhSong,root:dhRoot)
        precondition(dhAudio.buffers.count==4)
        print("PASS Swift → ChikaEngine → library → A/B/C/D → sample")
        print("PASS Swift ComparisonAxis.deHarsh → engine four-stage comparison")
        let songJSON=dhRoot.appending(path:"Library").appending(path:dhSong.id).appending(path:"song.json")
        let coverFile=dhRoot.appending(path:"Library").appending(path:dhSong.id).appending(path:"cover.jpg")
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:2,pixelsHigh:2,bitsPerSample:8,samplesPerPixel:4,
                                    hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let fakeCover=bitmap.representation(using:.jpeg,properties:[:])!
        try fakeCover.write(to:coverFile)
        var record=try JSONSerialization.jsonObject(with:Data(contentsOf:songJSON)) as! [String:Any]
        record["cover"]="Library/\(dhSong.id)/cover.jpg"
        try JSONSerialization.data(withJSONObject:record).write(to:songJSON,options:.atomic)
        let dhSongWithCover=try dhPlayer.readImport(dhSong.id)
        let originalInfo=dhSongWithCover.sourceInfo
        let originalAdded=dhSongWithCover.added
        let originalA=try Data(contentsOf:dhRoot.appending(path:dhSong.sources[0]))
        dhPlayer.picks[dhSong.id]=2
        UserDefaults.standard.set(dhPlayer.picks,forKey:"picks")
        dhQueue.rebuild(dhSongWithCover,dhPlayer,deHarsh:.strong,comparison:.correction)
        while dhQueue.busy { try await Task.sleep(for:.milliseconds(100)) }
        print(dhQueue.status,dhQueue.issues)
        precondition(dhQueue.issues.isEmpty && dhQueue.added==1 && dhPlayer.songs.count==1)
        precondition(dhQueue.status=="作り直し完了")
        let rebuilt=try dhPlayer.readImport(dhQueue.lastIDs[0])
        precondition(!rebuilt.comparesDeHarsh && rebuilt.deHarshSetting == .strong)
        precondition(rebuilt.outputs.count==3 && rebuilt.sources[1].hasSuffix("B 自然補正.m4a"))
        precondition(rebuilt.sourceInfo==originalInfo && rebuilt.added==originalAdded)
        let rebuiltA=try Data(contentsOf:dhRoot.appending(path:rebuilt.sources[0]))
        precondition(rebuiltA==originalA)
        precondition(rebuilt.cover=="Library/\(dhSong.id)/cover.jpg")
        let rebuiltCover=try Data(contentsOf:dhRoot.appending(path:rebuilt.cover))
        precondition(rebuiltCover==fakeCover)
        precondition(dhPlayer.picks[dhSong.id]==nil)
        precondition(dhPlayer.song?.id==rebuilt.id && dhPlayer.song?.comparesDeHarsh==false)
        print("PASS rebuild keeps sourceInfo/added/original ALAC/cover and clears stale picks")

        let libraryFolder=dhRoot.appending(path:"Library").appending(path:rebuilt.id)
        try fm.removeItem(at:libraryFolder)
        dhQueue.start([dhSource],dhPlayer,deHarsh:.gentle,comparison:.deHarsh)
        while dhQueue.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(dhQueue.issues.isEmpty && dhQueue.added==1 && dhPlayer.songs.count==1)
        let reimported=try dhPlayer.readImport(dhQueue.lastIDs[0])
        precondition(reimported.comparesDeHarsh && dhPlayer.song?.comparesDeHarsh==true)

        try fm.removeItem(at:libraryFolder)
        try fm.createDirectory(at:libraryFolder,withIntermediateDirectories:true)
        try Data("leftover".utf8).write(to:libraryFolder.appending(path:".DS_Store"))
        dhQueue.start([dhSource],dhPlayer,deHarsh:.off,comparison:.deHarsh)
        while dhQueue.busy { try await Task.sleep(for:.milliseconds(100)) }
        precondition(dhQueue.issues.isEmpty && dhQueue.added==1 && dhPlayer.songs.count==1)
        let partial=try dhPlayer.readImport(dhQueue.lastIDs[0])
        precondition(partial.comparesDeHarsh && partial.deHarshSetting == .off)
        print("PASS deleted or partial library folder re-imports without app restart")
    }
}
