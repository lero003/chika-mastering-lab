import Foundation

@main struct ApolloFlow {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 4, "usage: check-apollo engine model fixture")
        let fm = FileManager.default
        let root = URL(filePath:fm.currentDirectoryPath)
        let work = root.appending(path:".build/apollo-flow-"+UUID().uuidString)
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:work) }
        let addonFolder = work.appending(path:"Addons/Apollo")
        try fm.createDirectory(at:addonFolder,withIntermediateDirectories:true)
        try fm.copyItem(at:URL(filePath:args[2]),to:addonFolder.appending(path:"apollo-orig.gguf"))
        let fixture=URL(filePath:args[3])
        let addon=ApolloAddon(root:work)
        precondition(addon.isInstalled)

        let defaultsName="ApolloFlow-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:defaultsName)!
        defer { defaults.removePersistentDomain(forName:defaultsName) }
        let session=ExportSession(root:work,defaults:defaults,addon:addon)
        precondition(!session.apollo && session.isDefault)
        session.apollo=true
        precondition(ExportSession(root:work,defaults:defaults,addon:addon).apollo)
        session.deleteApolloAddon(queueBusy:true)
        precondition(addon.isInstalled && session.apollo
            && FileManager.default.fileExists(atPath:addon.modelURL.path),
            "Apollo must not be deleted while comparison import is busy")
        session.restoreDefaults()
        precondition(!session.apollo && session.isDefault)
        print("PASS Apollo setting persistence, default reset, installed-state gating and queue-busy delete guard")

        let exportRoot=work.appending(path:"export-result")
        try fm.createDirectory(at:exportRoot,withIntermediateDirectories:true)
        session.destination=exportRoot
        session.apollo=true
        session.load([fixture])
        while session.scanning { try await Task.sleep(for:.milliseconds(50)) }
        session.start()
        var sawChunkPhase=false
        while session.busy {
            if session.phase.contains("チャンク") { sawChunkPhase=true }
            try await Task.sleep(for:.milliseconds(20))
        }
        print(session.message,session.issues)
        precondition(session.issues.isEmpty && session.written.count==1)
        precondition(session.result!.lastPathComponent.contains("・帯域復元"))
        precondition(session.result!.lastPathComponent.contains("ALAC"))
        precondition(SourceScan.scan([exportRoot],root:exportRoot).files.isEmpty)
        precondition(sawChunkPhase,"the export progress did not expose Apollo chunk status")
        print("PASS ExportSession Apollo export uses the add-on model and suffix")

        let player=Player()
        player.root=work
        let savedPicks=UserDefaults.standard.dictionary(forKey:"picks")
        defer {
            if let savedPicks { UserDefaults.standard.set(savedPicks,forKey:"picks") }
            else { UserDefaults.standard.removeObject(forKey:"picks") }
        }
        let queue=ImportQueue()
        queue.start([fixture],player,deHarsh:.off,comparison:.correction,apollo:true)
        while queue.busy { try await Task.sleep(for:.milliseconds(100)) }
        print(queue.status,queue.issues)
        precondition(queue.issues.isEmpty && queue.added==1 && queue.lastIDs.count==1)
        let song=try player.readImport(queue.lastIDs[0])
        precondition(song.isApollo && song.outputs.count==3 && song.deHarshSetting == .off)
        precondition(song.comparisonDescription.contains("Apollo"))
        let aURL=work.appending(path:song.path)
        let originalA=try Data(contentsOf:aURL)
        let bURL=work.appending(path:song.sources[1])
        let originalB=try Data(contentsOf:bURL)
        player.picks[song.id]=2

        queue.rebuild(song,player,deHarsh:.off,comparison:.correction,apollo:false)
        while queue.busy { try await Task.sleep(for:.milliseconds(100)) }
        print(queue.status,queue.issues)
        precondition(queue.issues.isEmpty && queue.status=="作り直し完了")
        let off=try player.readImport(song.id)
        precondition(!off.isApollo && off.outputs.count==3)
        let offA=try Data(contentsOf:aURL)
        let offB=try Data(contentsOf:bURL)
        precondition(offA==originalA)
        precondition(offB != originalB)
        precondition(player.picks[song.id]==nil)
        print("PASS rebuild ON → OFF keeps original A, updates B/C/D and clears the pick")

        player.picks[off.id]=1
        queue.rebuild(off,player,deHarsh:.off,comparison:.correction,apollo:true)
        while queue.busy { try await Task.sleep(for:.milliseconds(100)) }
        print(queue.status,queue.issues)
        precondition(queue.issues.isEmpty && queue.status=="作り直し完了")
        let on=try player.readImport(off.id)
        precondition(on.isApollo && on.outputs.count==3)
        let onA=try Data(contentsOf:aURL)
        precondition(onA==originalA)
        precondition(player.picks[on.id]==nil)
        print("PASS rebuild OFF → ON keeps original A and clears the pick again")
        print("PASS complete Apollo comparison import and rebuild flow")
    }
}
