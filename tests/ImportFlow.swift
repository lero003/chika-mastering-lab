import Foundation
import AVFoundation

@main struct ImportFlow {
    @MainActor static func main() async throws {
        let root=URL(filePath:FileManager.default.currentDirectoryPath)
        let fm=FileManager.default
        let work=root.appending(path:".build/test-"+UUID().uuidString)
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:work) }
        try fm.copyItem(at:root.appending(path:"scripts"),to:work.appending(path:"scripts"))
        try fm.createSymbolicLink(at:work.appending(path:".venv"),withDestinationURL:root.appending(path:".venv"))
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
        print("PASS Swift → Python → library → A/B/C/D → sample")
    }
}
