import SwiftUI
import AppKit

private let tones = [Color(red:0.69,green:0.78,blue:1),Color(red:0.39,green:0.91,blue:0.73),Color(red:1,green:0.72,blue:0.42),Correction.maximum.tint]
private let labels = ["A","B","C","D"]
private func clock(_ value: Double) -> String { String(format:"%d:%02d",Int(value)/60,Int(value)%60) }
private func dec(_ value: Double) -> String { String(format:"%.1f",value) }

@main struct Lab: App {
    @NSApplicationDelegateAdaptor(AppLifecycle.self) private var lifecycle
    @State private var player = Player()
    @State private var queue = ImportQueue()
    @State private var hover = false
    @State private var compare = false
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
                if !showing && player.playing { player.toggle() }
            }
            .onAppear { lifecycle.attach(queue:queue,session:session) }
            .sheet(isPresented:$showDataManager) {
                AppDataManagerView(player:player,session:session,queue:queue)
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
                Button(compare ? "試聴用の音源を追加…" : "インプット元を選択…") {
                    if compare {queue.choose(player,deHarsh:session.deHarsh,apollo:session.apollo)} else {session.chooseSource()}
                }.keyboardShortcut("o").disabled(queue.busy || session.busy || session.addon.isDownloading)
            }
        }
    }

    private var comparison: some View {
            HStack(spacing:0) {
                Library(player:player,queue:queue,session:session).frame(width:272)
                Divider()
                if let song = player.song {
                    Desk(player:player,song:song,queue:queue,session:session)
                } else {
                    ContentUnavailableView {
                        Label("音源をここにドロップ",systemImage:"waveform.badge.plus")
                    } description: {
                        Text("高域や音の密度から聴き比べる区間を選び、原音と3段階の比較版を順番に収録します。")
                    } actions: {
                        Button("音源を追加") { queue.choose(player,deHarsh:session.deHarsh,apollo:session.apollo) }.disabled(queue.busy || session.addon.isDownloading)
                    }
                }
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
                            Text(queue.busy ? "処理が終わってから追加できます" : "ここにドロップして自動サンプリング").font(.title2.bold())
                            Text("元ファイルは変更しません").foregroundStyle(.secondary)
                        }
                    }.padding(12).allowsHitTesting(false)
                }
            }
            .dropDestination(for:URL.self) { urls,_ in
                guard !queue.busy,!session.addon.isDownloading,urls.contains(where: \.isFileURL) else { return false }
                queue.start(urls,player,deHarsh:session.deHarsh,apollo:session.apollo)
                return true
            } isTargeted: { hover = $0 }
            .task {
                player.open()
                while !Task.isCancelled {
                    try? await Task.sleep(for:.milliseconds(player.playing ? 40 : 140))
                    player.update()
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
    @State private var query = ""
    @State private var mode = 0
    var filtered: [Song] {
        player.songs.filter { song in
            (mode==0 || (mode==1 && song.added != nil) || (mode==2 && player.picks[song.id] != nil)) &&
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
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("曲名・アルバムを検索",text:$query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query="" } label: { Image(systemName:"xmark.circle.fill") }.buttonStyle(.plain).accessibilityLabel("検索をクリア")
                    }
                }.padding(8).background(.white.opacity(0.055),in:.rect(cornerRadius:8))
                Picker("表示",selection:$mode) {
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
                            Text(query.isEmpty ? (mode==2 ? "好きな版に星を付けるとここに表示されます。" : "音源を追加するとここに表示されます。") : "一致する曲はありません。")
                                .foregroundStyle(.secondary).padding(12)
                        }
                        ForEach(albums,id:\.self) { album in
                            Text(album).foregroundStyle(.secondary).font(.subheadline.weight(.semibold))
                                .lineLimit(1).padding(.leading,10).padding(.top,12).padding(.bottom,4)
                            ForEach(groups[album] ?? []) { song in
                                SongRow(player:player,song:song).id(song.id)
                            }
                        }
                    }.padding(.horizontal,9)
                }.onChange(of:order,initial:true) { _, ids in player.visibleIDs = ids }
                .onChange(of:player.song?.id) { _,id in
                    if let id {
                        if !filtered.contains(where:{$0.id==id}) { query="";mode=0 }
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
    var body: some View {
        let current = song.id==player.song?.id
        Button { if !current || !player.ready { player.select(song) } } label: {
            HStack(spacing:8) {
                if current { Image(systemName:"waveform").foregroundStyle(tones[player.version]).frame(width:17) }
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
