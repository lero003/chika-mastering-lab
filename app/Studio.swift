import SwiftUI
import AppKit

private let mint = Correction.natural.tint

struct Studio: View {
    let session: ExportSession
    @State private var hovering=false
    @State private var details=false

    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                HStack {
                    Text("マスタリング").font(.system(size:26,weight:.bold))
                    Spacer()
                    Label("原音を保持",systemImage:"lock").font(.subheadline).foregroundStyle(.secondary)
                }
                VStack(spacing:6) {
                    LocationRow(label:"インプット元",icon:"folder.badge.plus",title:session.sourceTitle,
                                path:session.sourcePath,action:session.chooseSource)
                    LocationRow(label:"アウトプット先",icon:"square.and.arrow.down",title:session.destination.lastPathComponent,
                                path:session.destination.path,action:session.chooseDestination)
                }.disabled(session.busy || session.addon.isDownloading)
                MasteringModeSettings(session:session)
                VStack(alignment:.leading,spacing:8) {
                    HStack(alignment:.firstTextBaseline) {
                        Text("補正の強さ").font(.headline)
                        Text("全体の高域バランス").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("設定を初期値に戻す") { session.restoreDefaults() }
                            .buttonStyle(.plain).font(.callout).foregroundStyle(mint)
                            .disabled(session.busy || session.measuring || session.addon.isDownloading || session.isDefault)
                            .opacity(session.isDefault ? 0.45 : 1)
                            .help("方式・補正・トゲ抜き・Apollo・音量・形式・低域フィルターを初期値に戻します。選んだ曲と保存先はそのままです。")
                    }
                    HStack(spacing:10) {
                        ForEach(Correction.allCases) { style in
                            PresetButton(style:style,selected:session.setting==style) {
                                session.reset()
                                session.setting=style
                            }
                        }
                    }.disabled(session.busy || session.addon.isDownloading)
                    Text(session.setting.advice(deHarsh:session.deHarsh,masteringMode:session.masteringMode,apollo:session.apollo,highpass:session.highpass))
                        .font(.subheadline).foregroundStyle(session.setting == .maximum ? Correction.maximum.tint : .secondary)
                }
                ApolloSettings(session:session)
                HarshSetting(session:session).disabled(session.busy || session.addon.isDownloading)
                Divider().opacity(0.45)
                DeliverySettings(session:session).disabled(session.busy || session.addon.isDownloading)
                Spacer(minLength:0)
                VStack(alignment:.leading,spacing:8) {
                    if session.busy {
                        HStack {
                            Text(session.stopping ? "停止しています…" : session.phase).font(.headline)
                            Spacer()
                            Text(session.progress,format:.percent.precision(.fractionLength(0))).monospacedDigit()
                        }
                        ProgressView(value:session.progress).tint(mint)
                    } else {
                        HStack {
                            if !session.message.isEmpty {
                                Label(session.message,systemImage:session.result == nil ? "info.circle" : "checkmark.circle.fill")
                                    .foregroundStyle(session.result == nil ? Color.orange : mint)
                            } else {
                                Text(session.format=="mp3" ? "MP3  ·  48 kHz  ·  320 kbps" : session.format.uppercased()+"  ·  48 kHz  ·  24 bit").monospacedDigit()
                                Spacer()
                                Text("上限  −1.0 dBTP").monospacedDigit()
                            }
                            if !session.issues.isEmpty {
                                Spacer()
                                Button("詳細 \(session.issues.count) 件") { details=true }
                                    .popover(isPresented:$details) {
                                        ScrollView { Text(session.issues.joined(separator:"\n\n")).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding() }
                                            .frame(width:370,height:200)
                                    }
                            }
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }
                    if session.busy {
                        Button { session.stop() } label: {
                            Label("書き出しを中止",systemImage:"stop.circle").frame(maxWidth:.infinity).frame(height:48)
                                .background(.white.opacity(0.08),in:.rect(cornerRadius:11))
                        }.buttonStyle(.plain).disabled(session.stopping)
                    } else {
                        HStack(spacing:10) {
                            if let folder=session.result {
                                Button { NSWorkspace.shared.open(folder) } label: {
                                    Label("保存先を開く",systemImage:"folder.fill").font(.headline)
                                        .frame(maxWidth:.infinity).frame(height:48)
                                        .background(mint,in:.rect(cornerRadius:11)).foregroundStyle(.black)
                                }.buttonStyle(.plain)
                            }
                            Button { session.start() } label: {
                                Label("\(session.masteringMode.name)・\(session.selected.count) 曲を書き出す",systemImage:"square.and.arrow.up")
                                    .font(.system(size:16,weight:.semibold)).frame(maxWidth:.infinity).frame(height:48)
                                    .foregroundStyle(session.result == nil ? Color.black : Color.white)
                                    .background(session.result == nil ? mint : .white.opacity(0.09),in:.rect(cornerRadius:11))
                            }.buttonStyle(.plain).disabled(!session.canExport)
                                .opacity(session.canExport ? 1 : 0.42)
                        }
                    }
                    Text(session.result?.path ?? "日時・補正名・目標音量・形式の付いた新しいフォルダに保存します。")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth:.infinity).help(session.result?.path ?? "")
                }
            }.padding(.horizontal,30).padding(.vertical,10).frame(maxWidth:.infinity)
            Divider()
            TrackQueue(session:session).frame(minWidth:300,idealWidth:340,maxWidth:365)
        }
        .background(Color(red:0.084,green:0.092,blue:0.118))
        .overlay {
            if hovering {
                ZStack {
                    RoundedRectangle(cornerRadius:15).fill(.black.opacity(0.88))
                    RoundedRectangle(cornerRadius:15).strokeBorder(mint,style:StrokeStyle(lineWidth:2,dash:[8,5]))
                    Label(session.busy ? "書き出し中です" : "ドロップしてインプット元を変更",systemImage:"tray.and.arrow.down.fill")
                        .font(.title2).foregroundStyle(mint)
                }.padding(12).allowsHitTesting(false)
            }
        }
        .dropDestination(for:URL.self) { items,_ in
            let local=items.filter(\.isFileURL)
            guard !session.busy,!session.addon.isDownloading,!local.isEmpty else { return false }
            session.load(local)
            return true
        } isTargeted: { hovering=$0 }
        .task { session.initialScan() }
    }
}

private struct LocationRow: View {
    let label: String
    let icon: String
    let title: String
    let path: String
    let action: () -> Void
    @State private var hover=false
    var body: some View {
        Button(action:action) {
            HStack(spacing:16) {
                Image(systemName:icon).font(.system(size:22,weight:.medium))
                    .foregroundStyle(mint).frame(width:42,height:42).background(mint.opacity(0.09),in:.rect(cornerRadius:10))
                VStack(alignment:.leading,spacing:4) {
                    Text(label).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    Text(title).font(.system(size:17,weight:.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength:0)
                Text("選択…").font(.headline).padding(.horizontal,14).padding(.vertical,8)
                    .background(.white.opacity(0.09),in:.rect(cornerRadius:8))
            }.padding(.horizontal,16).frame(minHeight:64,idealHeight:66,maxHeight:66)
                .background(.white.opacity(hover ? 0.085 : 0.042),in:.rect(cornerRadius:13))
                .overlay(RoundedRectangle(cornerRadius:13).stroke(hover ? mint.opacity(0.65) : .white.opacity(0.10)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover=$0 }.help(path)
        .accessibilityLabel(label+"を選択").accessibilityValue(path)
    }
}

private struct MasteringModeSettings: View {
    @Bindable var session: ExportSession
    var body: some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(alignment:.center,spacing:10) {
                Text("マスタリング方式").font(.headline)
                Spacer()
                Picker("マスタリング方式",selection:$session.masteringMode) {
                    ForEach(MasteringMode.allCases) { mode in
                        Text(mode.name).tag(mode)
                    }
                }.labelsHidden().pickerStyle(.segmented).frame(width:230).tint(mint)
            }
            Text(session.masteringMode.caption)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
        .padding(.horizontal,14).padding(.vertical,8)
        .background(.white.opacity(0.042),in:.rect(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).stroke(session.masteringMode == .restore ? mint.opacity(0.42) : .white.opacity(0.10)))
        .disabled(session.busy || session.scanning || session.measuring || session.addon.isDownloading)
        .help("方式を切り替えても選曲・出力先・補正・Apollo・音量・形式はそのままです。書き出しはボタンを押したときだけ始まります。")
    }
}

private struct PresetButton: View {
    let style: Correction
    let selected: Bool
    let action: () -> Void
    private var heights: [CGFloat] {
        switch style {
        case .none: [3,5,8,4,6,3,5,3]
        case .natural: [5,9,16,8,12,6,10,5]
        case .strong: [7,15,22,11,18,9,14,7]
        case .maximum: [9,18,28,15,25,12,21,10]
        }
    }
    var body: some View {
        Button(action:action) {
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:3) {
                    ForEach(heights.indices,id:\.self) { i in
                        Capsule().fill(style.tint).frame(width:3,height:heights[i])
                    }
                    Spacer()
                    Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected ? style.tint : .secondary)
                }.frame(height:29).accessibilityHidden(true)
                Text(style.name).font(.system(size:16,weight:.semibold))
                Text(style.caption).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                .background(style.tint.opacity(selected ? 0.11 : 0.025),in:.rect(cornerRadius:12))
                .overlay(RoundedRectangle(cornerRadius:12).stroke(selected ? style.tint.opacity(0.9) : .white.opacity(0.10),lineWidth:selected ? 1.5 : 1))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct DeHarshPicker: View {
    @Binding var selection: DeHarsh
    var compact = false
    var body: some View {
        HStack(spacing:compact ? 3 : 4) {
            ForEach(DeHarsh.allCases) { level in
                let selected = selection == level
                Button { selection = level } label: {
                    Text(level.name)
                        .font(compact ? .caption.weight(selected ? .bold : .medium) : .subheadline.weight(selected ? .bold : .medium))
                        .frame(maxWidth:.infinity)
                        .frame(height:compact ? 25 : 29)
                        .foregroundStyle(selected ? (level == .off ? Color.white : level.tint) : Color.secondary)
                        .background(selected ? level.tint.opacity(level == .off ? 0.22 : 0.16) : Color.clear, in:.rect(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).stroke(selected ? level.tint.opacity(level == .off ? 0.65 : 0.85) : .clear, lineWidth:1.2))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(level.hint)
            }
        }
        .padding(3)
        .background(.black.opacity(0.28), in:.rect(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(.white.opacity(0.08)))
    }
}

private struct ApolloSettings: View {
    @Bindable var session: ExportSession
    @State private var confirmingDelete=false
    private let licenseURL=URL(string:"https://creativecommons.org/licenses/by-sa/4.0/")!
    private let modelPageURL=URL(string:"https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/6cfb9fb92f11caa4c99665eff95f9ed44daad818/Apollo-GGUF")!

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                Text("AI 帯域復元（Apollo）").font(.headline)
                Text(session.addon.isInstalled
                     ? "高域を AI で復元"
                     : "未導入 — ボタンを押したときだけ Hugging Face から 66,398,592 バイト（約 63 MB）を取得")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.82)
                Spacer()
                if session.addon.isInstalled {
                    Text(session.apollo ? "ON" : "OFF")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(session.apollo ? mint : .secondary)
                        .padding(.horizontal,7).padding(.vertical,2)
                        .background((session.apollo ? mint : Color.secondary).opacity(0.14),in:.capsule)
                }
            }
            phaseContent
        }
        .padding(.horizontal,14).padding(.vertical,8)
        .background(.white.opacity(0.042),in:.rect(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).stroke(session.apollo ? mint.opacity(0.42) : .white.opacity(0.10)))
        .onChange(of:session.apollo) { _, _ in session.reset() }
        .help("Apollo モデルで高域を補ってから、自動トゲ抜き・高域補正・音量調整へ進みます。OFF は従来の処理と完全に同じです。")
        .confirmationDialog("Apollo アドオンを削除しますか？",isPresented:$confirmingDelete,titleVisibility:.visible) {
            Button("削除",role:.destructive) { session.deleteApolloAddon() }
            Button("キャンセル",role:.cancel) {}
        } message: {
            Text("ダウンロード済みの Apollo モデル（約 63 MB）を削除します。AI 帯域復元は OFF になります。あとで再ダウンロードできます。")
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch session.addon.phase {
        case .missing:
            installOffer(message:nil)
        case .failed(let message):
            installOffer(message:message)
        case .downloading(let progress):
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:10) {
                    ProgressView(value:progress).tint(mint).controlSize(.small)
                    Text(progress,format:.percent.precision(.fractionLength(0))).monospacedDigit().frame(width:42,alignment:.trailing)
                    Button("キャンセル") { session.addon.cancelDownload() }
                        .buttonStyle(.link)
                }
                Text("Hugging Face からダウンロード中… 約 63 MB").font(.caption).foregroundStyle(.secondary)
            }
        case .installed(let bytes):
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:10) {
                    Toggle("AI 帯域復元（Apollo）",isOn:$session.apollo)
                        .labelsHidden().toggleStyle(.switch).tint(mint)
                        .disabled(session.busy)
                        .accessibilityLabel("AI 帯域復元（Apollo）を有効にする")
                    Text(session.apollo ? "ON" : "OFF").font(.caption.weight(.semibold)).foregroundStyle(session.apollo ? mint : .secondary)
                    Text("44.1 kHz で帯域を復元してから、トゲ抜き・高域補正へ")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength:4)
                    Text(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    Button("アドオンを削除") { confirmingDelete=true }
                        .buttonStyle(.link).font(.caption).disabled(session.busy)
                }
            }
        }
    }

    private func installOffer(message:String?) -> some View {
        VStack(alignment:.leading,spacing:6) {
            if let message {
                Label(message,systemImage:"exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).lineLimit(3)
            }
            HStack(spacing:10) {
                Button { session.startApolloDownload() } label: {
                    Label("導入する（約 63 MB）",systemImage:"arrow.down.circle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(Color.black)
                        .padding(.horizontal,11).frame(height:30)
                        .background(mint,in:.rect(cornerRadius:7))
                }.buttonStyle(.plain).disabled(session.busy || session.scanning)
                Spacer(minLength:4)
                Link("JusperLee/Apollo",destination:modelPageURL)
                Link("CC BY-SA 4.0",destination:licenseURL)
            }.font(.caption)
        }
    }
}

private struct HarshSetting: View {
    @Bindable var session: ExportSession
    var body: some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:3) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text("自動トゲ抜き").font(.headline)
                    Text("サ行・シンバルの鋭い刺さり").font(.caption).foregroundStyle(.secondary)
                }
                Text(session.deHarsh.hint)
                    .font(.caption)
                    .foregroundStyle(session.deHarsh == .extreme ? DeHarsh.extreme.tint : .secondary)
            }
            Spacer(minLength:8)
            DeHarshPicker(selection:$session.deHarsh).frame(width:264)
        }
        .padding(.horizontal,14).padding(.vertical,8)
        .background(.white.opacity(0.042),in:.rect(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).stroke(session.deHarsh == .off ? .white.opacity(0.10) : session.deHarsh.tint.opacity(0.42)))
        .onChange(of:session.deHarsh) { _, _ in session.reset() }
        .help("超高域を穏やかに整え、刺さる高音のピークだけを自動で抑えます。OFF は従来の音と完全に同じです。")
    }
}

private struct TrackQueue: View {
    let session: ExportSession
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("書き出す曲").font(.title3.bold())
                Spacer()
                Text("\(session.selected.count) / \(session.files.count) 曲").font(.callout.monospacedDigit()).foregroundStyle(mint)
            }.padding(.top,24)
            HStack {
                Button { session.chooseSource(adding:true) } label: {
                    Label("追加",systemImage:"plus")
                }.disabled(session.locked)
                    .help("今のチェックを残して、別の曲やフォルダを追加します。")
                Button(session.selected.count==session.files.count ? "すべて解除" : "すべて選択") {
                    session.reset()
                    session.selected=session.selected.count==session.files.count ? [] : Set(session.files)
                }.disabled(session.locked || session.files.isEmpty)
                Spacer()
                Button { session.load(session.source) } label: { Label("再読み込み",systemImage:"arrow.clockwise") }
                    .disabled(session.locked || session.source.isEmpty)
            }.buttonStyle(.plain).foregroundStyle(.secondary)
            Divider()
            if session.scanning {
                Spacer()
                ProgressView("曲を確認中…").frame(maxWidth:.infinity)
                Spacer()
            } else if session.files.isEmpty {
                ContentUnavailableView("音源を選択",systemImage:"music.note.list",description:Text("M4A、WAV、FLAC、MP3、AIFF などに対応"))
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:5) {
                            ForEach(session.files,id:\.self) { url in
                                QueueRow(session:session,url:url).id(url)
                            }
                        }
                    }.onChange(of:session.current) { _,url in
                        if let url { reader.scrollTo(url,anchor:.center) }
                    }
                }
            }
            Text("ファイルやフォルダのドロップで入れ替え").font(.caption).foregroundStyle(.secondary).padding(.bottom,18)
        }.padding(.horizontal,20).background(.black.opacity(0.17))
    }
}

private struct QueueRow: View {
    let session: ExportSession
    let url:URL
    var body: some View {
        HStack(spacing:10) {
            Toggle(isOn:Binding(get:{session.selected.contains(url)},set:{ value in
                session.reset()
                if value {session.selected.insert(url)} else {session.selected.remove(url)}
            })) {
                VStack(alignment:.leading,spacing:4) {
                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(session.results[url] ?? (url.deletingLastPathComponent().lastPathComponent+"   ·   "+url.pathExtension.uppercased()))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        .lineLimit(session.results[url] == nil ? 1 : 2).minimumScaleFactor(0.9)
                        .truncationMode(.middle)
                    if let outcome=session.outcomes[url] {
                        Text(outcome.statusLine)
                            .font(.caption2).foregroundStyle(outcome.failed ? .orange : .secondary)
                            .lineLimit(2).minimumScaleFactor(0.82)
                            .truncationMode(.middle)
                    }
                }.padding(.leading,4).frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.checkbox).tint(mint).disabled(session.busy)
                .help((session.results[url].map { $0 + "\nGR はリミッターがピークを抑えた最大量です。0.1 dB 以上のときに表示します。" } ?? url.path)
                    + (session.outcomes[url].map { "\n" + $0.statusLine } ?? ""))
            if let saved=session.written[url] {
                Button { NSWorkspace.shared.activateFileViewerSelecting([saved]) } label: {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(mint)
                }.buttonStyle(.plain).accessibilityLabel("保存した曲を表示").help(saved.path)
            } else if let reason=session.failures[url] {
                Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange).help(reason)
            } else if session.active.contains(url) {
                ProgressView().controlSize(.small)
            }
        }.frame(minHeight:43).padding(.horizontal,7)
            .background(mint.opacity(session.active.contains(url) ? 0.09 : 0),in:.rect(cornerRadius:7))
    }
}

private struct DeliverySettings: View {
    @Bindable var session: ExportSession
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack(spacing:18) {
                VStack(alignment:.leading,spacing:7) {
                    Text("目標ラウドネス（LUFS）").font(.headline)
                    Picker("目標ラウドネス",selection:$session.target) {
                        Text("鑑賞用  −17.5").tag(-17.5)
                        Text("配信向け  −14").tag(-14.0)
                        Text("CD・車用  −"+String(format:"%g",abs(session.reference.target ?? ExportSession.cdTarget)))
                            .tag(ExportSession.cdTarget)
                    }.pickerStyle(.segmented).labelsHidden()
                        .disabled(session.measuring)
                }
                VStack(alignment:.leading,spacing:7) {
                    Text("出力形式").font(.headline)
                    Picker("出力形式",selection:$session.format) {
                        ForEach(ExportSession.formats,id:\.self) { format in
                            Text(format.uppercased()).tag(format)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                }
            }
            if session.target==ExportSession.cdTarget {
                ReferenceSettings(session:session)
            }
            HStack {
                Toggle("30 Hz 以下を軽減",isOn:$session.highpass)
                    .toggleStyle(.switch).tint(mint).controlSize(.small)
                    .help("30 Hz のハイパスフィルターで超低域を緩やかに抑えます。")
                Spacer()
                Toggle("選んだ曲の音量を揃える",isOn:$session.matchSelection)
                    .toggleStyle(.switch).tint(mint).controlSize(.small)
                    .disabled(session.selected.count<2)
                    .help("2曲以上の一括書き出しで、ピーク保護後の一番小さい曲に合わせます。")
                Text(session.matchSelection && session.selected.count>1
                     ? "目標に届かない曲があれば、全曲をその音量まで下げます。"
                     : "ピーク保護を優先し、目標より小さく仕上がる場合があります。")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .onChange(of:session.format) { session.reset() }
        .onChange(of:session.target) { session.reset() }
        .onChange(of:session.matchSelection) { session.reset() }
        .onChange(of:session.highpass) { session.reset() }
    }
}

private struct ReferenceSettings: View {
    let session: ExportSession
    var body: some View {
        HStack(spacing:10) {
            Button("基準曲を選ぶ…",action:session.chooseReference)
                .disabled(session.measuring)
                .help("CDから取り込んだ曲の音量を測り、今回の目標にします。")
            switch session.reference {
            case .none:
                Text("−10 LUFS は目安です。CDから取り込んだ曲の音量にも合わせられます。")
                    .foregroundStyle(.secondary)
            case .measuring:
                ProgressView().controlSize(.small)
                Text("基準曲の音量を測定中…")
            case let .measured(name,level):
                Text(name).lineLimit(1).truncationMode(.middle).help(name)
                Text(String(format:"%.1f LUFS",level)+(level > -8 ? " → 目標 −8 LUFS" : ""))
                    .monospacedDigit().foregroundStyle(mint).fixedSize()
                Spacer(minLength:0)
                Button("解除",action:session.clearReference)
            case let .failed(message):
                Text(message).foregroundStyle(.orange).lineLimit(2).help(message)
                Spacer(minLength:0)
                Button("−10 LUFS に戻す",action:session.clearReference)
            }
        }.font(.callout).controlSize(.small)
    }
}
