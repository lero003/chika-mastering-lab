import SwiftUI
import AppKit

private let tones = [Color(red:0.69,green:0.78,blue:1),Color(red:0.39,green:0.91,blue:0.73),Color(red:1,green:0.72,blue:0.42),Correction.maximum.tint]
private let labels = ["A","B","C","D"]
private func clock(_ value: Double) -> String { String(format:"%d:%02d",Int(value)/60,Int(value)%60) }
private func dec(_ value: Double) -> String { String(format:"%.1f",value) }

private enum ListeningMode: String, CaseIterable, Identifiable {
    case correction, noisePreview
    var id: String { rawValue }
    var name: String {
        switch self {
        case .correction: "補正の強さ"
        case .noisePreview: "ノイズ軽減（試聴）"
        }
    }
}

@main struct Lab: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var player = Player()
    @State private var preview = NoisePreview()
    @State private var queue = ImportQueue()
    @State private var hover = false
    @State private var compare = false
    @State private var listeningMode = ListeningMode.correction
    @State private var showDataManager = false
    @State private var session = ExportSession()
    var body: some Scene {
        Window("Chika Mastering Lab", id:"main") {
            VStack(spacing:0) {
                HStack {
                    Image(systemName:"waveform").foregroundStyle(tones[1]).font(.title2)
                    Text("Chika Mastering Lab").font(.headline)
                    if let version=Bundle.main.object(forInfoDictionaryKey:"ChikaReleaseVersion") as? String,
                       version.contains("-beta.") {
                        Text("Beta " + (version.components(separatedBy:"-beta.").last ?? ""))
                            .font(.caption.weight(.semibold)).foregroundStyle(tones[1])
                            .padding(.horizontal,7).padding(.vertical,3)
                            .background(tones[1].opacity(0.12),in:.capsule)
                            .help(version)
                    }
                    Spacer()
                    Picker("画面", selection:$compare) {
                        Text("マスタリング").tag(false)
                        Text("聴き比べ").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width:252).disabled(queue.busy || session.busy || session.addon.isDownloading)
                }.padding(.horizontal,24).frame(height:52)
                Divider()
                if compare { comparison }
                else { Studio(session:session) }
            }
            .frame(minWidth:1020,minHeight:820)
            .preferredColorScheme(.dark)
            .background(Color(red:0.084,green:0.092,blue:0.118))
            .onChange(of:compare) { _,showing in
                if !showing {
                    if player.playing { player.toggle() }
                    preview.leaveScreen()
                }
            }
            .onChange(of:listeningMode) { _,mode in
                if mode == .noisePreview {
                    if player.playing { player.toggle() }
                } else {
                    preview.leaveScreen()
                }
            }
            .onAppear { lifecycle.attach(queue:queue,session:session,preview:preview) }
            .sheet(isPresented:$showDataManager) {
                AppDataManagerView(player:player,session:session,queue:queue,preview:preview)
            }
        }
        .defaultSize(width:1130,height:830)
        .commands {
            CommandGroup(after:.appInfo) {
                Button("同梱ライブラリとライセンス") {
                    if let url=Bundle.main.url(forResource:"THIRD_PARTY",withExtension:"txt") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("試聴ライブラリをFinderで表示") {
                    let folder=Storage.library.appending(path:"Library")
                    do {
                        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                        NSWorkspace.shared.open(folder)
                    } catch { NSApp.presentError(error) }
                }
                Button("アプリデータを管理 / アンインストール前の削除…") {
                    showDataManager = true
                }
            }
            CommandGroup(replacing:.newItem) {
                Button(compare ? (listeningMode == .noisePreview ? "試聴する曲を開く…" : "試聴用の音源を追加…") : "インプット元を選択…") {
                    if compare {
                        if listeningMode == .noisePreview { preview.chooseFile() }
                        else { queue.choose(player,deHarsh:session.deHarsh,apollo:session.apollo) }
                    } else { session.chooseSource() }
                }.keyboardShortcut("o").disabled(queue.busy || session.busy || session.addon.isDownloading)
            }
        }
    }

    private var comparison: some View {
            HStack(spacing:0) {
                Library(player:player,queue:queue,session:session,preview:preview,mode:$listeningMode).frame(width:272)
                Divider()
                Group {
                    if listeningMode == .noisePreview {
                        NoisePreviewDesk(preview:preview)
                    } else if let song = player.song {
                        Desk(player:player,song:song,queue:queue,session:session)
                    } else {
                        ContentUnavailableView {
                            Label("音源をここにドロップ",systemImage:"waveform.badge.plus")
                        } description: {
                            Text("高域や音の密度から聴き比べる区間を選び、原音と3段階の比較版を順番に収録します。")
                        } actions: {
                            Button("音源を追加") { queue.choose(player,deHarsh:session.deHarsh,apollo:session.apollo) }.disabled(queue.busy || session.addon.isDownloading)
                        }
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }
            .background(Color(red:0.084,green:0.092,blue:0.118))
            .preferredColorScheme(.dark)
            .frame(minWidth:1020,minHeight:685)
            .overlay {
                if hover {
                    ZStack {
                        RoundedRectangle(cornerRadius:16).fill(.black.opacity(0.88))
                        RoundedRectangle(cornerRadius:16).strokeBorder(tones[1],style:StrokeStyle(lineWidth:2,dash:[8,5]))
                        VStack(spacing:14) {
                            Image(systemName:"arrow.down.doc").font(.system(size:48)).foregroundStyle(tones[1])
                            Text((queue.busy || session.addon.isDownloading) ? "処理が終わってから追加できます"
                                : (listeningMode == .noisePreview ? "ここにドロップしてノイズ軽減を試聴" : "ここにドロップして自動サンプリング")).font(.title2.bold())
                            Text(listeningMode == .noisePreview ? "1曲だけを試聴します。ライブラリには追加しません" : "元ファイルは変更しません").foregroundStyle(.secondary)
                        }
                    }.padding(12).allowsHitTesting(false)
                }
            }
            .dropDestination(for:URL.self) { urls,_ in
                guard !queue.busy,!session.addon.isDownloading,urls.contains(where: \.isFileURL) else { return false }
                if listeningMode == .noisePreview {
                    guard let file=urls.first(where:\.isFileURL) else { return false }
                    preview.openLocalFile(file)
                    return true
                }
                queue.start(urls,player,deHarsh:session.deHarsh,apollo:session.apollo)
                return true
            } isTargeted: { hover = $0 }
            .task {
                player.open()
                while !Task.isCancelled {
                    let active = player.playing || preview.playing
                    try? await Task.sleep(for:.milliseconds(active ? 40 : 140))
                    player.update()
                    preview.update()
                }
            }
    }
}

private struct Status: View {
    let queue: ImportQueue
    let player: Player
    @State private var details = false
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                if !queue.busy { Image(systemName:queue.issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundStyle(queue.issues.isEmpty ? tones[1] : tones[2]) }
                Text(queue.stopping && queue.busy ? "停止しています…" : queue.status).font(.subheadline.weight(.medium))
                Spacer()
                Button { if queue.busy { queue.cancel() } else { queue.status = "" } } label: {
                    Image(systemName:queue.busy ? "stop.circle" : "xmark")
                }.buttonStyle(.plain).help(queue.busy ? "未完了の処理を中止" : "閉じる")
                .accessibilityLabel(queue.busy ? "処理を中止" : "結果を閉じる")
            }
            if queue.busy {
                Text(queue.file).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                ProgressView(value:queue.progress).tint(tones[1]).controlSize(.small)
            }
            if !queue.issues.isEmpty {
                Button("処理できなかった項目  \(queue.issues.count) 件") { details = true }
                    .buttonStyle(.link).popover(isPresented:$details) {
                        ScrollView { Text(queue.issues.joined(separator:"\n\n")).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding() }
                            .frame(width:360,height:220)
                    }
            }
            if !queue.busy, let key=queue.lastIDs.first, let imported = player.songs.first(where:{$0.id==key}) {
                Button("曲を表示  ›  "+imported.title) { player.select(imported) }
                    .buttonStyle(.link).lineLimit(1)
            }
        }.font(.caption).padding(12).background(.white.opacity(0.055),in:.rect(cornerRadius:10))
    }
}

private struct Library: View {
    let player: Player
    let queue: ImportQueue
    @Bindable var session: ExportSession
    let preview: NoisePreview
    @Binding var mode: ListeningMode
    @State private var query = ""
    @State private var filter = 0
    private var noiseMode: Bool { mode == .noisePreview }
    private var focusID: String? { noiseMode ? preview.source?.libraryKey : player.song?.id }
    var filtered: [Song] {
        player.songs.filter { song in
            (filter==0 || (filter==1 && song.added != nil) || (filter==2 && player.picks[song.id] != nil)) &&
            (query.isEmpty || (song.title+" "+song.album).localizedStandardContains(query))
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Image(systemName:"waveform").font(.title2.bold()).foregroundStyle(tones[1])
                    Text("聴き比べライブラリ").font(.headline)
                    Spacer()
                    Text("04").font(.caption.monospaced()).foregroundStyle(.secondary)
                }.padding(.top,6)
                Picker("聴き比べモード",selection:$mode) {
                    ForEach(ListeningMode.allCases) { item in
                        Text(item.name).tag(item)
                    }
                }.labelsHidden().pickerStyle(.segmented)
                if noiseMode {
                    Button { preview.chooseFile() } label: {
                        Label("曲を選ぶ",systemImage:"folder.badge.plus").font(.headline).foregroundStyle(Color.black)
                            .frame(maxWidth:.infinity).frame(height:36)
                            .background(tones[1],in:.rect(cornerRadius:9)).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("ローカル音源を1曲開く ⌘O")
                    Text("1曲だけを試聴します。ライブラリには追加しません。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Button { queue.choose(player,deHarsh:session.deHarsh,apollo:session.apollo) } label: {
                        Label("試聴用に追加",systemImage:"plus").font(.headline).foregroundStyle(Color.black)
                            .frame(maxWidth:.infinity).frame(height:36)
                            .background(tones[1],in:.rect(cornerRadius:9)).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(queue.busy || session.addon.isDownloading).opacity(queue.busy ? 0.45 : 1).help("ファイル・フォルダを選択 ⌘O")
                    if !queue.status.isEmpty { Status(queue:queue,player:player) }
                    else { Text("曲やフォルダをドロップして自動解析").font(.caption).foregroundStyle(.secondary) }
                    VStack(alignment:.leading,spacing:6) {
                        HStack(alignment:.firstTextBaseline) {
                            Text("自動トゲ抜き").font(.caption.weight(.semibold))
                            Spacer()
                            Text(session.deHarsh.hint).font(.caption2)
                                .foregroundStyle(session.deHarsh == .extreme ? DeHarsh.extreme.tint : .secondary)
                                .lineLimit(1)
                        }
                        DeHarshPicker(selection:$session.deHarsh,compact:true)
                        Text("B / C / D に共通適用（マスタリングと連動）")
                            .font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .padding(10)
                    .background(.white.opacity(0.04),in:.rect(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(session.deHarsh == .off ? .white.opacity(0.08) : session.deHarsh.tint.opacity(0.35)))
                    .disabled(queue.busy || session.busy || session.addon.isDownloading)
                    .onChange(of:session.deHarsh) { _, _ in session.reset() }
                    VStack(alignment:.leading,spacing:6) {
                        HStack(alignment:.firstTextBaseline) {
                            Text("AI 帯域復元（Apollo）").font(.caption.weight(.semibold))
                            Spacer()
                            Text(session.addon.isInstalled ? (session.apollo ? "ON" : "OFF") : "未導入")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(session.addon.isInstalled && session.apollo ? tones[1] : .secondary)
                        }
                        if session.addon.isInstalled {
                            HStack(spacing:8) {
                                Toggle("AI 帯域復元（Apollo）",isOn:$session.apollo)
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(tones[1])
                                Text(session.apollo ? "B / C / D に共通適用（マスタリングと連動）" : "原音 A のまま。B / C / D は Apollo なし")
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.85)
                            }
                        } else {
                            Text("マスタリング画面の「AI 帯域復元（Apollo）」から導入できます。")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    .padding(10)
                    .background(.white.opacity(0.04),in:.rect(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(session.apollo ? tones[1].opacity(0.35) : .white.opacity(0.08)))
                    .disabled(queue.busy || session.busy || session.addon.isDownloading)
                    .onChange(of:session.apollo) { _, _ in session.reset() }
                }
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("曲名・アルバムを検索",text:$query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query="" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("検索をクリア")
                    }
                }.padding(8).background(.white.opacity(0.055),in:.rect(cornerRadius:8))
                Picker("表示",selection:$filter) {
                    Text("すべて").tag(0)
                    Text("追加曲").tag(1)
                    Text("候補").tag(2)
                }.labelsHidden().pickerStyle(.segmented)
            }.padding(.horizontal,14).padding(.top,13)
            ScrollViewReader { proxy in
                let tracks=filtered
                let groups=Dictionary(grouping:tracks,by: \.album)
                let albums=groups.keys.sorted { (groups[$0]?.first?.added ?? 0) > (groups[$1]?.first?.added ?? 0) ||
                    ((groups[$0]?.first?.added ?? 0) == (groups[$1]?.first?.added ?? 0) && $0 < $1) }
                let order = albums.flatMap { groups[$0] ?? [] }.map(\.id)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:3) {
                        if tracks.isEmpty {
                            Text(query.isEmpty ? (filter==2 ? "好きな版に星を付けるとここに表示されます。" : (noiseMode ? "まだ試聴できる曲がありません。「曲を選ぶ」からローカル音源を開けます。" : "音源を追加するとここに表示されます。")) : "一致する曲はありません。")
                                .foregroundStyle(.secondary).padding(12)
                        }
                        ForEach(albums,id:\.self) { album in
                            Text(album).foregroundStyle(.secondary).font(.subheadline.weight(.semibold))
                                .lineLimit(1).padding(.leading,10).padding(.top,12).padding(.bottom,4)
                            ForEach(groups[album] ?? []) { song in
                                SongRow(player:player,song:song,preview:noiseMode ? preview : nil,root:player.root).id(song.id)
                            }
                        }
                    }.padding(.horizontal,9)
                }.onChange(of:order,initial:true) { _, ids in player.visibleIDs = ids }
                .onChange(of:focusID) { _,id in
                    if let id {
                        if !filtered.contains(where:{$0.id==id}) { query="";filter=0 }
                        proxy.scrollTo(id,anchor:.center)
                    }
                }
            }
            Divider()
            HStack {
                Label("\(filtered.count) / \(player.songs.count) 曲",systemImage:"music.note.list")
                Spacer()
                Text("候補  \(player.songs.filter { player.picks[$0.id] != nil }.count) 曲")
            }.font(.caption).foregroundStyle(.secondary).padding([.bottom,.horizontal],16)
        }.background(.black.opacity(0.17))
    }
}
private struct SongRow: View {
    let player: Player
    let song: Song
    var preview: NoisePreview? = nil
    var root: URL? = nil
    var body: some View {
        let previewMode = preview != nil
        let current = previewMode ? preview?.source?.libraryKey == song.id : song.id==player.song?.id
        let tone = previewMode ? tones[1] : tones[player.version]
        Button {
            if let preview, let root { preview.useLibrarySong(song, root: root) }
            else if !current || !player.ready { player.select(song) }
        } label: {
            HStack(spacing:8) {
                if current { Image(systemName:"waveform").foregroundStyle(tone).frame(width:17) }
                else { Text(song.track>0 ? String(format:"%02d",song.track) : "–").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width:17) }
                Text(song.title).lineLimit(1)
                Spacer(minLength:0)
                if let pick=player.picks[song.id],labels.indices.contains(pick) {
                    Text(labels[pick]).foregroundStyle(tones[pick]).font(.caption.bold())
                } else { Text(clock(song.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }.padding(.horizontal,10).frame(height:33)
                .background(.white.opacity(current ? 0.13 : 0),in:.rect(cornerRadius:7)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(song.title)
    }
}
private struct Desk: View {
    let player: Player
    let song: Song
    let queue: ImportQueue
    let session: ExportSession
    var tone: Color { tones[player.version] }
    private var rebuildIsCurrent: Bool {
        !song.comparesDeHarsh && song.deHarshSetting == session.deHarsh && song.isApollo == session.apollo
    }
    private var songConditionLabel: String {
        let base = song.comparesDeHarsh
            ? "旧比較 · トゲ抜き 弱→中→強"
            : (song.deHarshSetting == .off ? "トゲ抜き OFF" : "B/C/D 共通 · トゲ抜き \(song.deHarshSetting.name)")
        return song.isApollo ? base+"・帯域復元 ON" : base
    }
    private var songConditionTint: Color {
        if song.comparesDeHarsh { return DeHarsh.strong.tint }
        if song.isApollo { return tones[1] }
        return song.deHarshSetting.tint
    }
    private var songHasCondition: Bool {
        song.comparesDeHarsh || song.isApollo || song.deHarshSetting != .off
    }
    private var rebuildLabel: String {
        if rebuildIsCurrent { return "現在の設定で作成済み" }
        return "トゲ抜き「\(session.deHarsh.name)」\(session.apollo ? "＋帯域復元" : "")で作り直す"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(spacing:16) {
                if !song.cover.isEmpty, let cover = NSImage(contentsOf:player.root.appending(path:song.cover)) {
                    Image(nsImage:cover).resizable().scaledToFill().frame(width:80,height:80).clipShape(.rect(cornerRadius:8))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius:10).fill(LinearGradient(colors:[tones[0].opacity(0.56),tones[1].opacity(0.23),.black],startPoint:.topLeading,endPoint:.bottomTrailing))
                        Image(systemName:"waveform").font(.largeTitle)
                    }.frame(width:80,height:80)
                }
                VStack(alignment:.leading,spacing:5) {
                    Text(song.album).foregroundStyle(.secondary).lineLimit(1)
                    Text(song.title).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    HStack(spacing:8) {
                        Text(song.sourceInfo.map { "入力  "+$0 } ?? "ALAC   /   48 kHz   /   24 bit   /   Stereo")
                            .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        Text(songConditionLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(songHasCondition ? songConditionTint : .secondary)
                            .padding(.horizontal,8).padding(.vertical,2)
                            .background(songConditionTint.opacity(songHasCondition ? 0.14 : 0.10),in:.capsule)
                            .overlay(Capsule().stroke(songConditionTint.opacity(songHasCondition ? 0.45 : 0.22)))
                            .fixedSize()
                    }
                }
                Spacer()
                Button { player.reveal(song.sources[player.version]) } label: {
                    Label("版を表示",systemImage:"folder")
                }.help("選んだ版のフル音源をFinderで表示")
            }
            HStack(spacing:10) {
                ForEach(Array(song.sources.indices),id:\.self) { n in
                    let selected = player.version == n
                    Button { player.version = n } label: {
                        VStack(alignment:.leading,spacing:8) {
                            HStack {
                                Text(labels[n]).font(.headline.monospaced()).foregroundStyle(tones[n])
                                Text(song.versionName(n)).font(.headline)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                                Spacer()
                                if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(tones[n]) }
                            }
                            Text(n==0 ? (song.added == nil ? "比較用に音量調整" : "試聴用コピー") : "高域  \(dec(song.outputs[n-1].high)) dB")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                            .background(tones[n].opacity(selected ? 0.12 : 0.035),in:.rect(cornerRadius:11))
                            .overlay(RoundedRectangle(cornerRadius:11).stroke(tones[n].opacity(selected ? 0.8 : 0.1)))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).keyboardShortcut(KeyEquivalent(Character(labels[n].lowercased())),modifiers:[])
                }
            }
            Timeline(player:player,song:song).disabled(!player.ready)
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:8) {
                    Label("自動サンプリング",systemImage:"waveform.badge.magnifyingglass").font(.subheadline.weight(.semibold))
                    Text(player.loopLength == 10 ? "前後 10 秒をループ" : "曲全体をループ")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        ForEach(song.cues) { cue in
                            Button(cue.label+"  ·  "+clock(cue.time)) { player.reveal(player.sampleFile(cue)) }
                        }
                    } label: { Label("比較 WAV",systemImage:"folder") }
                        .fixedSize().help("比較用WAVをFinderで表示")
                }
                HStack(spacing:8) {
                    ForEach(song.cues) { cue in
                        let active = player.sampleIndex == song.cues.firstIndex { $0.id == cue.id }
                        Button { player.setCue(cue) } label: {
                            HStack(spacing:6) {
                                Image(systemName:active ? "repeat.circle.fill" : "repeat").font(.caption)
                                Text(cue.label).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength:0)
                                Text(clock(cue.time)).font(.caption.monospacedDigit().weight(.medium))
                            }
                            .foregroundStyle(active ? tone : Color.white.opacity(0.88))
                            .padding(.horizontal,9)
                            .frame(maxWidth:.infinity,minHeight:28,alignment:.leading)
                            .background(active ? tone.opacity(0.14) : Color.white.opacity(0.055),in:.rect(cornerRadius:7))
                            .overlay(RoundedRectangle(cornerRadius:7).stroke(active ? tone.opacity(0.72) : .clear))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.disabled(!player.ready)
            }
            if !player.error.isEmpty {
                Text(player.error).foregroundStyle(.orange).textSelection(.enabled).lineLimit(2)
            } else if let index = player.sampleIndex, song.cues.indices.contains(index) {
                let cue = song.cues[index]
                let range = clock(player.loop ?? 0)+" → "+clock((player.loop ?? 0)+player.loopLength)
                HStack {
                    Text(range).monospacedDigit()
                    Divider().frame(height:12)
                    Text("この箇所の高域差")
                    if cue.delta.count>=2 {
                        Text("B  "+dec(cue.delta[0])+" dB").foregroundStyle(tones[1])
                        Text("C  "+dec(cue.delta[1])+" dB").foregroundStyle(tones[2])
                    }
                    if cue.delta.count==3 {
                        Text("D  "+dec(cue.delta[2])+" dB").foregroundStyle(tones[3])
                    }
                    Spacer()
                    Button("比較 WAV を表示") { player.reveal(player.sampleFile(cue)) }.buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary)
            } else {
                Text(song.outputs.count == 3 ? "A → B → C → D。\(song.comparisonDescription)。試聴は鑑賞用・低域フィルターなしです。" : "旧形式の比較 WAV には A → B → C が収録されています。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text("比較再生  \(dec(song.matched)) LUFS").font(.subheadline.weight(.medium))
                    Text("ファイル値   \(dec(song.level(player.version))) LUFS    \(dec(song.peak(player.version))) dBTP")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    queue.rebuild(song,player,deHarsh:session.deHarsh,comparison:.correction,apollo:session.apollo)
                } label: {
                    let activeTint = session.apollo ? tones[1] : (session.deHarsh == .off ? Color.white.opacity(0.9) : session.deHarsh.tint)
                    Label(rebuildLabel,systemImage:rebuildIsCurrent ? "checkmark" : "arrow.clockwise")
                        .font(.callout.weight(rebuildIsCurrent ? .regular : .semibold))
                        .padding(.horizontal,13).frame(height:28)
                        .foregroundStyle(rebuildIsCurrent ? Color.secondary : activeTint)
                        .background(rebuildIsCurrent ? Color.white.opacity(0.05) : activeTint.opacity(0.16),in:.rect(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).stroke(rebuildIsCurrent ? Color.white.opacity(0.10) : activeTint.opacity(0.75)))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .disabled(queue.busy || session.busy || session.addon.isDownloading || rebuildIsCurrent)
                    .opacity(rebuildIsCurrent ? 0.55 : 1)
                    .help(rebuildIsCurrent ? "この曲は左の「自動トゲ抜き」と「AI 帯域復元（Apollo）」の現在の設定と同じ条件で作成済みです。"
                            : "この曲を「補正の強さ（自然・強め・最高）＋トゲ抜き \(session.deHarsh.name)\(session.apollo ? "＋AI 帯域復元" : "")」で作り直します。")
                let chosen = player.picks[song.id] == player.version
                Button { player.choose() } label: { Label(chosen ? "候補を解除" : "この版を候補に",systemImage:chosen ? "star.fill" : "star") }
                .controlSize(.large)
            }
        }.padding(28)
    }
}
private struct Timeline: View {
    @Bindable var player: Player
    let song: Song
    var body: some View {
        VStack(spacing:14) {
            Canvas { c,size in
                let tone = tones[player.version]
                let width = size.width, mid = size.height/2
                let pos = player.time/song.duration*width
                if let start = player.loop {
                    c.fill(Path(CGRect(x:start/song.duration*width,y:0,width:player.loopLength/song.duration*width,height:size.height)),with:.color(tone.opacity(0.2)))
                }
                let count = max(1,Int(width/3))
                for i in 0..<count {
                    let x = width*Double(i)/Double(count)
                    let h = max(1,mid*sqrt(song.wave[min(song.wave.count-1,i*song.wave.count/count)]))
                    c.fill(Path(CGRect(x:x,y:mid-h,width:2,height:h*2)),with:.color(tone.opacity(x<pos ? 1 : 0.48)))
                }
                for cue in song.cues {
                    c.fill(Path(CGRect(x:cue.time/song.duration*width,y:0,width:2,height:10)),with:.color(.white.opacity(0.75)))
                }
                c.fill(Path(CGRect(x:pos,y:0,width:2,height:size.height)),with:.color(.white))
            }.frame(minHeight:86,maxHeight:170).contentShape(Rectangle())
                .overlay { GeometryReader { g in
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { d in
                        player.seek(d.location.x/g.size.width*song.duration)
                    })
                } }
                .accessibilityLabel("原音の波形").accessibilityValue(clock(player.time))
                .accessibilityAdjustableAction { direction in player.seek(player.time+(direction == .increment ? 5 : -5)) }
            HStack(spacing:14) {
                Button { player.move(-1) } label: { Image(systemName:"backward.end.fill") }
                    .buttonStyle(.plain).disabled((player.visibleIDs?.count ?? 0)<2).accessibilityLabel("前の曲").keyboardShortcut(.leftArrow,modifiers:.command)
                Button { player.toggle() } label: {
                    Image(systemName:player.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size:40))
                }.buttonStyle(.plain).keyboardShortcut(.space,modifiers:[]).accessibilityLabel(player.playing ? "一時停止" : "再生")
                Button { player.move(1) } label: { Image(systemName:"forward.end.fill") }
                    .buttonStyle(.plain).disabled((player.visibleIDs?.count ?? 0)<2).accessibilityLabel("次の曲").keyboardShortcut(.rightArrow,modifiers:.command)
                Text(clock(player.time)+" / "+clock(song.duration)).monospacedDigit()
                Button { player.seek(player.time,repeating:player.loop == nil) } label: {
                    Label(player.loop == nil ? (player.loopLength==10 ? "10 秒ループ" : "全体ループ") : "ループ解除",systemImage:"repeat")
                }.tint(player.loop == nil ? .secondary : tones[player.version]).keyboardShortcut("l",modifiers:[])
                Spacer()
                if !player.ready && player.error.isEmpty { ProgressView().controlSize(.small) }
                Image(systemName:"speaker.wave.2").foregroundStyle(.secondary)
                Slider(value:$player.volume,in:0...1).frame(width:105).accessibilityLabel("試聴音量").tint(tones[player.version])
            }
        }
    }
}

private struct NoisePreviewDesk: View {
    @Bindable var preview: NoisePreview
    @State private var showDetails = false

    private var info: NoisePreviewResultInfo? { preview.result?.info }
    private var interval: NoisePreview.Interval? { preview.shownInterval }
    private var wholeTrack: Bool { preview.source != nil && !preview.canMoveInterval }
    private var bSetting: String {
        guard let info else { return preview.busy ? "準備中" : "未設定" }
        if info.mode == .weak { return "弱（手動）" }
        switch info.autoChoice {
        case .off: return "見送り・原音と同じ"
        case .weak: return "弱（自動）"
        case .vpStrong: return "声を保護して強め（自動）"
        }
    }
    private var outcomeText: String {
        guard let info else { return "" }
        if info.mode == .weak {
            let auto = info.autoChoice == .weak ? "自動と同じ弱" : "自動判定: \(info.autoChoice.name)"
            return "手動で弱を適用しました（\(auto)）"
        }
        switch info.autoChoice {
        case .off: return "この区間では自動軽減を見送りました"
        case .weak: return "自動で弱を適用しました"
        case .vpStrong: return "自動で声を保護して強めを適用しました"
        }
    }
    private var playbackState: String {
        if preview.busy { return "解析中…" }
        guard preview.result != nil else { return preview.scrubbing ? "区間を選択中" : "停止中" }
        if preview.playing { return preview.selectedVersion == 1 ? "Bを再生中" : "Aを再生中" }
        return preview.selectedVersion == 1 ? "停止中・Bを選択" : "停止中・Aを選択"
    }
    private var intervalLabel: String {
        guard let interval else { return "" }
        return interval.frames < 12 * 48_000 ? String(format:"曲全体（%.1f 秒）",interval.seconds) : "12 秒区間"
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if let source = preview.source { header(source) }
            else { emptyState }
            if preview.source != nil {
                versionCards
                modePicker
                statusArea
                if (preview.source?.frames ?? 0) > 0 {
                    detailsDisclosure
                    intervalPicker
                    playback
                }
            } else if preview.busy || preview.errorMessage != nil {
                statusArea
            }
            Spacer(minLength:0)
            Text("この試聴は選んだ区間だけの比較です。マスタリングや書き出しには適用されず、全曲へ自動適用もしません。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(28)
    }

    private func header(_ source: NoisePreview.Source) -> some View {
        HStack(spacing:16) {
            if let coverPath = source.coverPath, let cover = NSImage(contentsOfFile:coverPath) {
                Image(nsImage:cover).resizable().scaledToFill().frame(width:80,height:80).clipShape(.rect(cornerRadius:8))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius:10).fill(LinearGradient(colors:[tones[0].opacity(0.56),tones[1].opacity(0.23),.black],startPoint:.topLeading,endPoint:.bottomTrailing))
                    Image(systemName:"waveform.badge.minus").font(.largeTitle)
                }.frame(width:80,height:80)
            }
            VStack(alignment:.leading,spacing:5) {
                Text(source.album.isEmpty ? "ローカル音源" : source.album).foregroundStyle(.secondary).lineLimit(1)
                Text(source.title).font(.title.bold()).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing:8) {
                    Text(source.isLibrary ? "ライブラリの A を読み取り専用で使用" : "選択したファイルを読み取り専用で使用")
                    Text("曲全体 \(clock(preview.totalDuration))")
                }.font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { preview.chooseFile() } label: { Label("別の曲を選ぶ…",systemImage:"folder") }
                .help("ローカル音源を1曲開き直します。ライブラリは変更しません。")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("ノイズ軽減を聴き比べる",systemImage:"waveform.badge.minus")
        } description: {
            Text("ローカル音源を1曲開くか、左のライブラリから曲を選びます。気になる位置の12秒区間で、軽減前後の音量を揃えて比較できます。")
        } actions: {
            Button("曲を選ぶ…") { preview.chooseFile() }
        }.frame(maxWidth:.infinity,minHeight:420)
    }

    private var versionCards: some View {
        HStack(spacing:10) {
            versionCard(index:0,title:"A",name:"軽減前",subtitle:"入力そのまま（音量は B と共通）",tone:tones[0])
            versionCard(index:1,title:"B",name:"軽減後",subtitle:"Bの設定: \(bSetting)",tone:tones[1])
        }
    }

    private var modePicker: some View {
        HStack(spacing:10) {
            Text("ノイズ軽減").font(.subheadline.weight(.semibold))
            Spacer()
            Picker("Bの軽減",selection:Binding(get:{preview.mode},set:{preview.setMode($0)})) {
                Text("自動").tag(NoiseReductionMode.auto)
                Text("弱を試す").tag(NoiseReductionMode.weak)
            }.pickerStyle(.segmented).frame(width:210).disabled(!preview.canChangeMode)
        }
    }

    private func versionCard(index:Int,title:String,name:String,subtitle:String,tone:Color) -> some View {
        let ready = preview.result != nil
        let selected = preview.selectedVersion == index
        return Button { preview.selectVersion(index) } label: {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(title).font(.headline.monospaced()).foregroundStyle(tone)
                    Text(name).font(.headline)
                    Spacer()
                    if selected && ready { Image(systemName:"checkmark.circle.fill").foregroundStyle(tone) }
                }
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.85)
                Text(index == 0 ? "原音の波形" : (ready ? "音量を A と揃えて試聴" : "まだ準備できていません"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(14).frame(maxWidth:.infinity,minHeight:92,alignment:.leading)
                .background(tone.opacity(selected && ready ? 0.12 : 0.035),in:.rect(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(tone.opacity(selected && ready ? 0.8 : 0.1)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .keyboardShortcut(KeyEquivalent(Character(title.lowercased())),modifiers:[])
            .disabled(!ready)
            .opacity(ready ? 1 : 0.6)
    }

    private var statusArea: some View {
        Group {
            if preview.busy { busyStatus }
            else if let message = preview.errorMessage { errorStatus(message) }
            else if let reason = preview.unanalyzable { unanalyzableStatus(reason) }
            else if preview.result != nil { readyStatus }
            else { idleStatus }
        }
        .padding(12)
        .frame(maxWidth:.infinity,minHeight:92,maxHeight:92,alignment:.topLeading)
        .background(.white.opacity(0.04),in:.rect(cornerRadius:10))
    }

    private var busyStatus: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                ProgressView(value:min(max(preview.progress,0),1)).progressViewStyle(.linear).tint(tones[1])
                Button("中止") { preview.cancel() }
            }
            Text(preview.phase.isEmpty ? "準備中…" : preview.phase).font(.callout.weight(.medium))
        }
    }

    private func errorStatus(_ message: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label("処理できませんでした",systemImage:"exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.subheadline.weight(.semibold))
                Spacer()
                if preview.source == nil {
                    Button("別の曲を選ぶ…") { preview.chooseFile() }
                } else {
                    Button("もう一度試す") { preview.retry() }
                }
            }
            Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
        }
    }

    private func unanalyzableStatus(_ reason: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Label("この区間では軽減を試せません",systemImage:"exclamationmark.triangle.fill")
                    .foregroundStyle(tones[2]).font(.subheadline.weight(.semibold))
                Spacer()
                if wholeTrack { Button("別の曲を選ぶ…") { preview.chooseFile() } }
            }
            Text(unanalyzableMessage(reason)).font(.callout).lineLimit(2)
        }
    }

    private func unanalyzableMessage(_ reason: String) -> String {
        if preview.unanalyzableForcedOff {
            return wholeTrack
                ? "曲全体では軽減を試せる区間がありません。別の曲を選んでください。"
                : "無音、または有効な音が少ないため、自動・手動の弱とも停止しました。別の区間を選んでください。"
        }
        return wholeTrack ? reason + " 別の曲を選んでください。" : reason
    }

    private var idleStatus: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(preview.scrubbing ? "区間を選択中" : (preview.phase.isEmpty ? "準備中…" : preview.phase))
                    .font(.callout.weight(.medium))
                Spacer()
                if !preview.scrubbing, !preview.phase.isEmpty { Button("再解析") { preview.retry() } }
            }
            if preview.scrubbing {
                Text("指を離すと解析します。ドラッグ中は再解析しません。").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var readyStatus: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                Label("音量合わせ済み",systemImage:"checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(tones[1])
                Spacer()
                Text(playbackState).font(.caption.weight(.medium))
                    .foregroundStyle(preview.playing ? tones[1] : .secondary)
            }
            Text(outcomeText).font(.callout).lineLimit(2)
        }
    }

    private var detailsDisclosure: some View {
        DisclosureGroup(isExpanded:$showDetails) {
            VStack(alignment:.leading,spacing:4) {
                if let info {
                    Text("Bの設定: \(bSetting)")
                    if info.mode == .weak { Text("自動判定: \(info.autoChoice.name)") }
                    Text("自動判定の理由: \(info.reason)")
                    if let flat = info.features.flatHfMedian, let rel = info.features.hfFloorRelDb,
                       let iqr = info.features.flatHfIqr, let conf = info.features.confidence {
                        Text(String(format:"特徴量: 平坦度 %.3f・背景比 %.2f dB・IQR %.3f・確信度 %.2f",flat,rel,iqr,conf))
                    }
                    Text(String(format:"合わせ前 LUFS-I: A %.2f / B %.2f",info.lufsBeforeA,info.lufsBeforeB))
                    Text(String(format:"音量ゲイン: A %+.2f dB / B %+.2f dB（共通目標 %.2f LUFS）",info.gainA,info.gainB,info.targetLufs))
                    Text(String(format:"再測定 LUFS-I: A %.2f / B %.2f（差 %.2f LU）",info.lufsAfterA,info.lufsAfterB,info.lufsSpread))
                    Text(String(format:"再測定 True Peak: A %.1f / B %.1f dBTP",info.tpAfterA,info.tpAfterB))
                    Text(String(format:"処理時間: %.2f 秒",info.elapsed))
                } else if let reason = preview.unanalyzable {
                    Text("診断: \(reason)")
                } else {
                    Text("解析が終わると表示します。")
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.top,4)
        } label: {
            Label("詳細な測定結果",systemImage:"info.circle").font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .disabled(info == nil && preview.unanalyzable == nil)
    }

    private var intervalPicker: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:8) {
                Label("試聴する区間",systemImage:"selection.pin.in.out").font(.subheadline.weight(.semibold))
                Text(intervalLabel).font(.caption).foregroundStyle(.secondary)
                if preview.waveLoading {
                    ProgressView().controlSize(.mini)
                    Text("波形を準備中").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                Button { preview.nudge(by:-5) } label: { Label("5秒前",systemImage:"gobackward.5") }
                    .disabled(!preview.canMoveInterval)
                Button { preview.nudge(by:5) } label: { Label("5秒後",systemImage:"goforward.5") }
                    .disabled(!preview.canMoveInterval)
            }.buttonStyle(.borderless).font(.caption)
            NoiseIntervalTimeline(preview:preview)
            HStack(spacing:8) {
                if let interval {
                    Text("\(clock(interval.startSeconds)) – \(clock(interval.endSeconds))").monospacedDigit()
                    if preview.canMoveInterval {
                        Divider().frame(height:12)
                        Text("選択位置 \(clock(Double(preview.selectedFrame)/48_000))").monospacedDigit()
                    }
                }
                Spacer()
                Text("全曲 \(clock(preview.totalDuration))").font(.caption2)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var playback: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:14) {
                Button { preview.togglePlay() } label: {
                    Label(preview.playing ? "停止" : "再生",systemImage:preview.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.headline)
                }.buttonStyle(.plain).keyboardShortcut(.space,modifiers:[])
                    .disabled(preview.result == nil).accessibilityLabel(preview.playing ? "停止" : "再生")
                Button { preview.rewind() } label: { Label("先頭へ",systemImage:"backward.end.fill") }
                    .buttonStyle(.plain).disabled(preview.result == nil)
                Label(preview.canMoveInterval ? "12秒ループ" : "曲全体ループ",systemImage:"repeat")
                    .font(.caption).foregroundStyle(.secondary)
                Text(clock(preview.time)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Image(systemName:"speaker.wave.2").foregroundStyle(.secondary)
                Slider(value:$preview.volume,in:0...1).frame(width:115).accessibilityLabel("試聴音量").tint(tones[1])
                Text("\(Int((preview.volume*100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width:38,alignment:.trailing)
            }
            if let message = preview.playbackError {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            Text("Space 再生／停止 ・ A / B 切替 ・ 音量は A/B 共通").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

private struct NoiseIntervalTimeline: View {
    let preview: NoisePreview
    var body: some View {
        let total = max(1,preview.totalFrames)
        let duration = Double(total) / 48_000
        let interval = preview.shownInterval ?? NoisePreview.Interval(start:0,frames:0)
        Canvas { c,size in
            let w = size.width, mid = size.height / 2
            c.fill(Path(roundedRect:CGRect(x:0,y:0,width:w,height:size.height),cornerRadius:8),with:.color(.white.opacity(0.055)))
            if let wave = preview.source?.wave, !wave.isEmpty {
                let count = max(1,Int(w/3))
                for i in 0..<count {
                    let x = w*Double(i)/Double(count)
                    let h = max(1,mid*sqrt(max(0,wave[min(wave.count-1,i*wave.count/count)])))
                    c.fill(Path(CGRect(x:x,y:mid-h,width:2,height:h*2)),with:.color(.white.opacity(0.26)))
                }
            }
            let sx = Double(interval.start)/Double(total)*w
            let ew = Double(interval.frames)/Double(total)*w
            c.fill(Path(roundedRect:CGRect(x:sx,y:0,width:ew,height:size.height),cornerRadius:6),with:.color(tones[1].opacity(0.20)))
            c.stroke(Path(roundedRect:CGRect(x:sx+1,y:1,width:max(0,ew-2),height:size.height-2),cornerRadius:6),with:.color(tones[1].opacity(0.75)),lineWidth:1)
            for i in 0...12 {
                let x = w*Double(i)/12
                c.fill(Path(CGRect(x:x,y:size.height-7,width:1,height:5)),with:.color(.white.opacity(0.30)))
            }
            let cx = Double(preview.selectedFrame)/Double(total)*w
            c.fill(Path(CGRect(x:cx-1,y:0,width:2,height:10)),with:.color(tones[1]))
            let px = min(max(preview.time/duration,0),1)*w
            c.fill(Path(CGRect(x:px,y:0,width:2,height:size.height)),with:.color(.white.opacity(0.9)))
        }.frame(height:96)
            .contentShape(Rectangle())
            .overlay {
                if preview.canMoveInterval {
                    GeometryReader { g in
                        Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0)
                            .onChanged { d in
                                let fraction = min(max(d.location.x/max(g.size.width,1),0),1)
                                preview.scrub(toFrame:Int((fraction*Double(total)).rounded()))
                            }
                            .onEnded { _ in preview.commitScrub() })
                    }
                }
            }
            .accessibilityLabel("試聴区間の選択位置")
            .accessibilityValue(clock(interval.startSeconds)+" から "+clock(interval.endSeconds))
            .accessibilityAdjustableAction { direction in
                if preview.canMoveInterval { preview.nudge(by:direction == .increment ? 5 : -5) }
            }
    }
}
