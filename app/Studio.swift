import AppKit
import SwiftUI

struct Studio: View {
    let session: ExportSession
    let metadata: TrackMetadataStore
    let onOpenSettings: () -> Void
    @State private var dropTargeted = false

    init(session: ExportSession, metadata: TrackMetadataStore, onOpenSettings: @escaping () -> Void = {}) {
        self.session = session
        self.metadata = metadata
        self.onOpenSettings = onOpenSettings
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let wide = width >= 1280
            let divider: CGFloat = 1
            if wide {
                let selection = (width * 0.245).rounded(.down)
                let quality = (width * 0.245).rounded(.down)
                let volume = (width * 0.235).rounded(.down)
                let left = selection + quality + volume + divider * 2
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            SelectionPane(session:session, metadata:metadata)
                                .frame(width:selection)
                            PaneDivider()
                            QualityPane(session:session, onOpenSettings:onOpenSettings)
                                .frame(width:quality)
                            PaneDivider()
                            VolumePane(session:session)
                                .frame(width:volume)
                        }
                        SettingSummaryBar(session:session)
                    }
                    PaneDivider()
                    OutputPane(session:session, combined:false)
                        .frame(width:max(1, width - left - divider))
                }
            } else {
                let selection = (width * 0.30).rounded(.down)
                let quality = (width * 0.325).rounded(.down)
                let left = selection + quality + divider
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            SelectionPane(session:session, metadata:metadata)
                                .frame(width:selection)
                            PaneDivider()
                            QualityPane(session:session, onOpenSettings:onOpenSettings)
                                .frame(width:quality)
                        }
                        SettingSummaryBar(session:session)
                    }
                    PaneDivider()
                    OutputPane(session:session, combined:true)
                        .frame(width:max(1, width - left - divider))
                }
            }
        }
        .frame(maxWidth:.infinity, maxHeight:.infinity)
        .background(ChikaTheme.canvas)
        .overlay {
            if dropTargeted {
                dropOverlay
            }
        }
        .dropDestination(for:URL.self) { items,_ in
            let local = items.filter(\.isFileURL)
            guard !session.busy, !session.addon.isDownloading, !local.isEmpty else { return false }
            session.load(local)
            return true
        } isTargeted: { dropTargeted = $0 }
        .task { session.initialScan() }
        .onChange(of:session.setting) { _, _ in session.reset() }
        .onChange(of:session.deHarsh) { _, _ in session.reset() }
        .onChange(of:session.apollo) { _, _ in session.reset() }
        .onChange(of:session.highpass) { _, _ in session.reset() }
        .onChange(of:session.target) { _, _ in session.reset() }
        .onChange(of:session.matchSelection) { _, _ in session.reset() }
        .onChange(of:session.format) { _, _ in session.reset() }
        .onChange(of:session.files) { _, files in
            if !session.scanning { metadata.retain(Set(files)) }
        }
        .onChange(of:session.scanning) { _, scanning in
            if !scanning { metadata.retain(Set(session.files)) }
        }
        .onDisappear { metadata.retain([]) }
    }

    private var dropOverlay: some View {
        ZStack {
            Color.black.opacity(0.46)
            VStack(spacing:10) {
                Image(systemName:session.busy ? "hourglass" : "tray.and.arrow.down.fill")
                    .font(.system(size:34, weight:.medium))
                    .foregroundStyle(ChikaTheme.mint)
                Text(session.busy ? "書き出し中です" : "ドロップしてインプット元を入れ替え")
                    .font(.system(size:20, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                if !session.busy {
                    Text("今の一覧とチェックは、ドロップした曲・フォルダに入れ替わります。")
                        .font(.callout)
                        .foregroundStyle(ChikaTheme.secondary)
                }
            }
            .padding(.horizontal,32).padding(.vertical,26)
            .background(ChikaTheme.pane.opacity(0.97), in:.rect(cornerRadius:16))
            .overlay(
                RoundedRectangle(cornerRadius:16)
                    .strokeBorder(ChikaTheme.mint, style:StrokeStyle(lineWidth:2, dash:[8,5]))
            )
        }
        .padding(14)
        .allowsHitTesting(false)
    }
}

private struct PaneDivider: View {
    var body: some View {
        Rectangle()
            .fill(ChikaTheme.border.opacity(0.85))
            .frame(width:1)
            .frame(maxHeight:.infinity)
    }
}

// MARK: - 01 Selection

private struct SelectionPane: View {
    let session: ExportSession
    let metadata: TrackMetadataStore

    private var allSelected: Bool {
        !session.files.isEmpty && session.selected.count == session.files.count
    }
    private var controlsLocked: Bool { session.controlsLocked }

    var body: some View {
        VStack(alignment:.leading, spacing:11) {
            ChikaPaneHeader(number:"01", title:"選曲") {
                ChikaIconButton(
                    systemName:"plus",
                    accessibilityLabel:"曲やフォルダを追加",
                    help:"チェックを残したまま曲・フォルダを追加します",
                    size:30
                ) {
                    session.chooseSource(adding:true)
                }
                .disabled(controlsLocked)
                .opacity(controlsLocked ? 0.35 : 1)
            }

            Button(action:session.chooseSource) {
                HStack(spacing:9) {
                    Image(systemName:"folder")
                        .font(.system(size:15, weight:.semibold))
                        .foregroundStyle(ChikaTheme.mint)
                    Text(session.sourceTitle)
                        .font(.system(size:13, weight:.semibold))
                        .foregroundStyle(ChikaTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength:4)
                    Image(systemName:"chevron.down")
                        .font(.system(size:11, weight:.bold))
                        .foregroundStyle(ChikaTheme.secondary)
                }
                .padding(.horizontal,11)
                .frame(height:38)
                .background(ChikaTheme.field, in:.rect(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(ChikaTheme.borderStrong.opacity(0.85), lineWidth:1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(controlsLocked)
            .opacity(controlsLocked ? 0.65 : 1)
            .help(session.sourcePath.isEmpty ? "曲またはフォルダを選択" : session.sourcePath + "\nクリックで入力元を変更（一覧は入れ替わります）")
            .accessibilityLabel("入力元を選択")
            .accessibilityValue(session.sourceTitle)

            HStack(alignment:.firstTextBaseline, spacing:6) {
                Text("\(session.selected.count) / \(session.files.count) 曲を選択")
                    .font(.system(size:11.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.secondary)
                    .monospacedDigit()
                Spacer(minLength:4)
                if session.scanning {
                    ProgressView().controlSize(.mini)
                } else if !session.files.isEmpty {
                    Text("\(session.selected.count == session.files.count ? "全曲" : "チェック済み")")
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.tertiary)
                }
            }

            if session.scanning {
                VStack(spacing:10) {
                    ProgressView().controlSize(.small)
                    Text("曲を確認中…").font(.callout).foregroundStyle(ChikaTheme.secondary)
                }
                .frame(maxWidth:.infinity, maxHeight:.infinity)
            } else if session.files.isEmpty {
                VStack(spacing:10) {
                    ZStack {
                        RoundedRectangle(cornerRadius:14)
                            .fill(ChikaTheme.card)
                        Image(systemName:"music.note.list")
                            .font(.system(size:28, weight:.medium))
                            .foregroundStyle(ChikaTheme.mint)
                    }
                    .frame(width:58, height:58)
                    Text("音源を選択").font(.system(size:15, weight:.semibold)).foregroundStyle(ChikaTheme.text)
                    Text("曲やフォルダをここにドロップするか、\n上の入力元から選んでください。")
                        .font(.caption).foregroundStyle(ChikaTheme.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal:false, vertical:true)
                    Button("曲を選ぶ…") { session.chooseSource() }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ChikaTheme.mintInk)
                        .padding(.horizontal,14).frame(height:30)
                        .background(ChikaTheme.mint, in:.rect(cornerRadius:8))
                        .disabled(controlsLocked)
                        .padding(.top,2)
                }
                .frame(maxWidth:.infinity, maxHeight:.infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(session.files, id:\.self) { url in
                            QueueRow(session:session, metadata:metadata, url:url)
                            if url != session.files.last {
                                Divider().overlay(ChikaTheme.border.opacity(0.55)).padding(.leading,4)
                            }
                        }
                    }
                    .padding(.bottom,4)
                }
                .frame(maxHeight:.infinity)
                .scrollIndicators(.automatic)
            }

            Divider().overlay(ChikaTheme.border)

            HStack(spacing:12) {
                Button {
                    session.reset()
                    session.selected = allSelected ? [] : Set(session.files)
                } label: {
                    Text(allSelected ? "すべて解除" : "すべて選択")
                        .font(.system(size:12, weight:.semibold))
                        .foregroundStyle(ChikaTheme.mint)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(controlsLocked || session.files.isEmpty)
                .opacity(session.files.isEmpty ? 0.4 : 1)

                Spacer()

                ChikaIconButton(
                    systemName:"arrow.clockwise",
                    accessibilityLabel:"一覧を再読み込み",
                    help:"入力元を読み込み直します",
                    size:26
                ) {
                    session.load(session.source)
                }
                .disabled(controlsLocked || session.source.isEmpty)
                .opacity(controlsLocked || session.source.isEmpty ? 0.35 : 1)
            }

            Text("＋ は選択を保って追加 ・ ドロップで入れ替え")
                .font(.system(size:10.5))
                .foregroundStyle(ChikaTheme.tertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal,16)
        .padding(.top,15)
        .padding(.bottom,11)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .background(ChikaTheme.paneDeep)
    }
}

private struct MetadataLoadKey: Hashable {
    let url: URL
    let revision: Int
}

private struct QueueRow: View {
    let session: ExportSession
    let metadata: TrackMetadataStore
    let url: URL

    private var selected: Bool { session.selected.contains(url) }
    private var active: Bool { session.active.contains(url) }
    private var item: TrackMetadata? { metadata.items[url] }
    private var title: String { url.deletingPathExtension().lastPathComponent }
    private var format: String { item?.format ?? TrackMetadataStore.formatLabel(url) }

    var body: some View {
        Button {
            guard !session.busy else { return }
            session.reset()
            if selected { session.selected.remove(url) } else { session.selected.insert(url) }
        } label: {
            HStack(alignment:.center, spacing:9) {
                Image(systemName:selected ? "checkmark.square.fill" : "square")
                    .font(.system(size:17, weight:.medium))
                    .foregroundStyle(selected ? ChikaTheme.mint : ChikaTheme.tertiary)
                    .frame(width:19)

                artwork

                VStack(alignment:.leading, spacing:2) {
                    Text(title)
                        .font(.system(size:13.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    statusLine
                }
                .frame(maxWidth:.infinity, alignment:.leading)

                VStack(alignment:.trailing, spacing:5) {
                    Text(durationLabel)
                        .font(.system(size:11.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                        .monospacedDigit()
                    stateIcon
                }
                .frame(minWidth:36, alignment:.trailing)
            }
            .padding(.vertical,8)
            .padding(.horizontal,3)
            .background(
                active ? ChikaTheme.mint.opacity(0.10) : (selected ? Color.white.opacity(0.025) : Color.clear),
                in:.rect(cornerRadius:9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session.busy)
        .task(id:MetadataLoadKey(url:url, revision:session.filesRevision)) {
            await metadata.load(url, refreshToken:session.filesRevision)
        }
        .help(helpText)
        .accessibilityLabel("\(title)を書き出す曲に含める")
        .accessibilityValue(selected ? "選択済み" : "未選択")
        .accessibilityHint(session.busy ? "書き出し中は変更できません" : "押すと選択を切り替えます")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var artwork: some View {
        ZStack {
            if let artwork = item?.artwork {
                Image(nsImage:artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors:[Color(hex:0x344F6D), Color(hex:0x233650), Color(hex:0x121C2B)],
                    startPoint:.topLeading, endPoint:.bottomTrailing
                )
                Image(systemName:"music.note")
                    .font(.system(size:16, weight:.semibold))
                    .foregroundStyle(Color.white.opacity(0.72))
                if item == nil {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.62)
                        .offset(x:14, y:14)
                }
            }
        }
        .frame(width:42, height:42)
        .clipShape(.rect(cornerRadius:7))
        .overlay(RoundedRectangle(cornerRadius:7).stroke(Color.white.opacity(0.09), lineWidth:1))
        .accessibilityHidden(true)
    }

    private var durationLabel: String {
        guard let duration = item?.duration else { return "—:—" }
        return clockText(duration)
    }

    @ViewBuilder private var statusLine: some View {
        if let failure = session.failures[url] {
            Text("失敗 — \(failure)")
                .font(.system(size:10.5, weight:.medium))
                .foregroundStyle(ChikaTheme.warning)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
        } else if let result = session.results[url] {
            Text(result)
                .font(.system(size:10.5, weight:.medium))
                .foregroundStyle(ChikaTheme.mint.opacity(0.9))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        } else if active {
            Text("処理中…")
                .font(.system(size:10.5, weight:.medium))
                .foregroundStyle(ChikaTheme.mint)
        } else if let outcome = session.outcomes[url] {
            Text(outcome.statusLine)
                .font(.system(size:10.5))
                .foregroundStyle(outcome.failed ? ChikaTheme.warning : ChikaTheme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        } else {
            Text(format)
                .font(.system(size:10.5, weight:.medium))
                .foregroundStyle(ChikaTheme.tertiary)
        }
    }

    @ViewBuilder private var stateIcon: some View {
        if active {
            ProgressView().controlSize(.mini).scaleEffect(0.72)
        } else if session.written[url] != nil {
            Image(systemName:"checkmark.circle.fill")
                .font(.system(size:12, weight:.semibold))
                .foregroundStyle(ChikaTheme.mint)
                .accessibilityLabel("書き出し完了")
        } else if session.failures[url] != nil {
            Image(systemName:"exclamationmark.triangle.fill")
                .font(.system(size:11.5, weight:.semibold))
                .foregroundStyle(ChikaTheme.warning)
                .accessibilityLabel("書き出し失敗")
        }
    }

    private var helpText: String {
        var lines = [url.path]
        if let item, let duration = item.duration {
            lines.append("\(item.format) ・ \(clockText(duration))")
        }
        if let result = session.results[url] {
            lines.append(result)
            lines.append("GR はリミッターがピークを抑えた最大量です。0.1 dB 以上のときに表示します。")
        }
        if let outcome = session.outcomes[url] {
            lines.append(outcome.statusLine)
            if !outcome.fallbackReason.isEmpty {
                lines.append("標準処理へ復帰した理由: \(outcome.fallbackReason)")
            }
        }
        if let failure = session.failures[url] { lines.append("失敗: \(failure)") }
        return lines.joined(separator:"\n")
    }
}

// MARK: - 02 Quality

private struct QualityPane: View {
    @Bindable var session: ExportSession
    let onOpenSettings: () -> Void
    @State private var showingStrengthPicker = false

    private var locked: Bool { session.controlsLocked }
    private var resetDisabled: Bool { locked || session.isDefault }

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            ChikaPaneHeader(number:"02", title:"音質") {
                ChikaIconButton(
                    systemName:"arrow.counterclockwise",
                    accessibilityLabel:"設定を初期値に戻す",
                    help:"方式・補正・トゲ抜き・Apollo・低域・音量・形式を初期値に戻します。選んだ曲と保存先はそのままです。",
                    size:30
                ) {
                    session.restoreDefaults()
                }
                .disabled(resetDisabled)
                .opacity(resetDisabled ? 0.35 : 1)
            }

            ScrollView {
                VStack(alignment:.leading, spacing:15) {
                    VStack(alignment:.leading, spacing:8) {
                        fieldLabel(
                            "マスタリング方式",
                            infoLabel:"マスタリング方式",
                            info:"スタンダードは従来の音質補正です。リストア β は雑音が気になる区間だけを自動で軽減します。方式を変えても選曲や保存先はそのままです。"
                        )
                        ChikaSegmentedPicker(
                            options:MasteringMode.allCases.map { ChikaSegmentedOption(value:$0, title:$0.name) },
                            selection:Binding(get:{session.masteringMode}, set:{session.masteringMode = $0})
                        )
                        .disabled(locked)
                        .opacity(locked ? 0.6 : 1)
                    }

                    VStack(alignment:.leading, spacing:8) {
                        fieldLabel(
                            "補正の強さ",
                            infoLabel:"補正の強さ",
                            info:"高域のざらつきを整える強さです。まずは自然から試し、刺さりが残るときだけ強め・最高へ上げてください。"
                        )
                        ChikaSegmentedPicker(
                            options:Correction.allCases.map { ChikaSegmentedOption(value:$0, title:shortName($0)) },
                            selection:Binding(get:{session.setting}, set:{session.setting = $0})
                        )
                        .disabled(locked)
                        .opacity(locked ? 0.6 : 1)
                    }

                    if !session.qualityWarnings.isEmpty {
                        VStack(spacing:7) {
                            ForEach(session.qualityWarnings, id:\.self) { warning in
                                ChikaNotice(text:warning)
                            }
                        }
                    }

                    Divider().overlay(ChikaTheme.border)

                    VStack(spacing:0) {
                        ApolloQualityRow(session:session, onOpenSettings:onOpenSettings)
                        Divider().overlay(ChikaTheme.border.opacity(0.55))
                        lowpassRow
                        Divider().overlay(ChikaTheme.border.opacity(0.55))
                        harshRow
                    }
                }
                .padding(.vertical,14)
            }
        }
        .padding(.horizontal,16)
        .padding(.top,15)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .background(ChikaTheme.pane)
    }

    private func fieldLabel(_ title:String, infoLabel:String, info:String) -> some View {
        HStack(spacing:6) {
            Text(title)
                .font(.system(size:13.5, weight:.semibold))
                .foregroundStyle(ChikaTheme.text)
            ChikaInfoButton(label:infoLabel, text:info)
            Spacer(minLength:0)
        }
    }

    private func shortName(_ correction: Correction) -> String {
        switch correction {
        case .none: "なし"
        case .natural: "自然"
        case .strong: "強め"
        case .maximum: "最高"
        }
    }

    private var lowpassRow: some View {
        HStack(spacing:9) {
            Image(systemName:"waveform.path")
                .font(.system(size:14, weight:.medium))
                .foregroundStyle(ChikaTheme.secondary)
                .frame(width:20)
            Text("30 Hz 以下を低減")
                .font(.system(size:13.5, weight:.medium))
                .foregroundStyle(ChikaTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            ChikaInfoButton(
                label:"30 Hz 以下を低減",
                text:"聴こえにくい超低域を抑えます。低音の響きが変わる場合があるため、気になるときは OFF にできます。"
            )
            Spacer(minLength:4)
            Toggle("30 Hz 以下を低減", isOn:$session.highpass)
                .labelsHidden()
                .toggleStyle(ChikaSwitchToggleStyle())
                .disabled(locked)
                .accessibilityLabel("30 Hz 以下を低減")
                .accessibilityValue(session.highpass ? "ON" : "OFF")
        }
        .frame(minHeight:46)
    }

    private var harshRow: some View {
        HStack(spacing:9) {
            Image(systemName:"waveform.badge.minus")
                .font(.system(size:14, weight:.medium))
                .foregroundStyle(ChikaTheme.secondary)
                .frame(width:20)
            Text("自動トゲ抜き")
                .font(.system(size:13.5, weight:.medium))
                .foregroundStyle(ChikaTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            ChikaInfoButton(
                label:"自動トゲ抜き",
                text:"サ行やシンバルの刺さりを抑えます。まずは「弱」から。OFF から戻すと直前の強さを復元します。"
            )
            Spacer(minLength:4)
            Button {
                showingStrengthPicker.toggle()
            } label: {
                HStack(spacing:5) {
                    Text(session.deHarshStrength.name)
                        .font(.system(size:12, weight:.semibold))
                    Image(systemName:"chevron.down")
                        .font(.system(size:9, weight:.bold))
                }
                .foregroundStyle(session.deHarsh == .off ? ChikaTheme.tertiary : ChikaTheme.text)
                .padding(.horizontal,9)
                .frame(height:28)
                .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.border, lineWidth:1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked || session.deHarsh == .off)
            .opacity(session.deHarsh == .off ? 0.55 : 1)
            .popover(isPresented:$showingStrengthPicker, arrowEdge:.bottom) {
                VStack(spacing:3) {
                    ForEach(DeHarsh.allCases.filter { $0 != .off }) { level in
                        Button {
                            session.setDeHarshStrength(level)
                            showingStrengthPicker = false
                        } label: {
                            HStack(spacing:8) {
                                Text(level.name)
                                    .font(.system(size:12.5, weight:.medium))
                                    .foregroundStyle(ChikaTheme.text)
                                Spacer()
                                Text(level.hint)
                                    .font(.system(size:9.5))
                                    .foregroundStyle(ChikaTheme.tertiary)
                                    .lineLimit(1)
                                if session.deHarshStrength == level {
                                    Image(systemName:"checkmark")
                                        .font(.system(size:10.5, weight:.bold))
                                        .foregroundStyle(ChikaTheme.mint)
                                }
                            }
                            .padding(.horizontal,8)
                            .frame(width:218, height:30)
                            .background(
                                session.deHarshStrength == level ? ChikaTheme.mint.opacity(0.09) : Color.clear,
                                in:.rect(cornerRadius:6)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(7)
                .background(ChikaTheme.card)
                .preferredColorScheme(.dark)
            }
            .accessibilityLabel("トゲ抜きの強さ")
            .accessibilityValue(session.deHarshStrength.name)
            .help("トゲ抜きの強さ: \(session.deHarshStrength.name)")

            Toggle(
                "自動トゲ抜き",
                isOn:Binding(
                    get:{session.deHarsh != .off},
                    set:{session.setDeHarshEnabled($0)}
                )
            )
            .labelsHidden()
            .toggleStyle(ChikaSwitchToggleStyle())
            .disabled(locked)
            .accessibilityLabel("自動トゲ抜き")
            .accessibilityValue(session.deHarsh == .off ? "OFF" : "ON \(session.deHarsh.name)")
        }
        .frame(minHeight:46)
    }
}

private struct ApolloQualityRow: View {
    @Bindable var session: ExportSession
    let onOpenSettings: () -> Void
    private var locked: Bool { session.controlsLocked }

    var body: some View {
        HStack(spacing:9) {
            Image(systemName:"waveform.badge.plus")
                .font(.system(size:14, weight:.medium))
                .foregroundStyle(ChikaTheme.secondary)
                .frame(width:20)
            Text("AI 帯域復元（Apollo）")
                .font(.system(size:13.5, weight:.medium))
                .foregroundStyle(ChikaTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            ChikaInfoButton(
                label:"AI 帯域復元（Apollo）",
                text:"AI モデルで高域を補ってから、トゲ抜き・高域補正・音量調整へ進みます。モデルは設定画面から導入できます（約63 MB）。OFF は従来と同じ処理です。"
            )
            Spacer(minLength:4)
            switch session.addon.phase {
            case .installed:
                Toggle("AI 帯域復元（Apollo）", isOn:$session.apollo)
                    .labelsHidden()
                    .toggleStyle(ChikaSwitchToggleStyle())
                    .disabled(locked)
                    .accessibilityLabel("AI 帯域復元（Apollo）")
                    .accessibilityValue(session.apollo ? "ON" : "OFF")
            case .downloading(let progress):
                HStack(spacing:5) {
                    ProgressView(value:progress)
                        .tint(ChikaTheme.mint)
                        .frame(width:38)
                    Text(progress, format:.percent.precision(.fractionLength(0)))
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                        .monospacedDigit()
                        .frame(width:28, alignment:.trailing)
                }
                .help("設定画面で進捗と中止を確認できます")
            case .missing, .failed:
                Button("導入…") { onOpenSettings() }
                    .buttonStyle(.plain)
                    .font(.system(size:11.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                    .padding(.horizontal,10)
                    .frame(height:28)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.borderStrong, lineWidth:1))
                    .disabled(session.busy || session.addon.isDownloading)
                    .help("設定画面で容量と取得元を確認してから導入します")
                    .accessibilityLabel("AI 帯域復元のモデルを導入")
            }
        }
        .frame(minHeight:46)
    }
}

// MARK: - 03 Volume

private struct VolumePane: View {
    let session: ExportSession

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            ChikaPaneHeader(number:"03", title:"音量") { EmptyView() }
            ScrollView {
                VolumeControls(session:session, includePeak:true)
                    .padding(.vertical,14)
            }
        }
        .padding(.horizontal,16)
        .padding(.top,15)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .background(ChikaTheme.pane)
    }
}

private struct VolumeControls: View {
    @Bindable var session: ExportSession
    var includePeak: Bool
    private var locked: Bool { session.controlsLocked }

    var body: some View {
        VStack(alignment:.leading, spacing:14) {
            HStack(spacing:6) {
                Text("目標ラウドネス")
                    .font(.system(size:13.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                ChikaInfoButton(
                    label:"目標ラウドネス",
                    text:"曲全体の聴感上の音量を合わせる目標です。配信向けは −14 LUFS。CD・車用の −10 LUFS は目安で、基準曲を選ぶとその音量にも合わせられます。"
                )
                Spacer(minLength:0)
            }

            VStack(spacing:4) {
                targetRow(value:-17.5, title:"鑑賞用")
                targetRow(value:-14.0, title:"配信向け")
                targetRow(value:ExportSession.cdTarget, title:"CD・車用")
            }

            if session.target == ExportSession.cdTarget {
                referenceBlock
            }

            Divider().overlay(ChikaTheme.border)

            intraTrackControl

            Divider().overlay(ChikaTheme.border)

            matchControl

            if includePeak {
                Divider().overlay(ChikaTheme.border)
                HStack(spacing:8) {
                    Text("ピーク上限")
                        .font(.system(size:12.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                    Spacer()
                    Text("−1.0 dBTP")
                        .font(.system(size:12, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                        .monospacedDigit()
                }
            }
        }
    }

    private func targetRow(value: Double, title: String) -> some View {
        let selected = session.target == value
        let shown = value == ExportSession.cdTarget ? (session.reference.target ?? value) : value
        return Button {
            session.target = value
        } label: {
            HStack(spacing:10) {
                ZStack {
                    Circle()
                        .stroke(selected ? ChikaTheme.mint : ChikaTheme.borderStrong, lineWidth:selected ? 2 : 1.3)
                        .frame(width:17, height:17)
                    if selected {
                        Circle().fill(ChikaTheme.mint).frame(width:8, height:8)
                    }
                }
                Text(title)
                    .font(.system(size:13.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.text)
                Spacer(minLength:4)
                Text(ExportSession.signedLevel(shown) + " LUFS")
                    .font(.system(size:12.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.text)
                    .monospacedDigit()
            }
            .padding(.horizontal,9)
            .frame(height:42)
            .background(selected ? ChikaTheme.mint.opacity(0.055) : Color.clear, in:.rect(cornerRadius:9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .opacity(locked ? 0.7 : 1)
        .accessibilityLabel("\(title) \(ExportSession.signedLevel(shown)) LUFS")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var referenceBlock: some View {
        VStack(alignment:.leading, spacing:8) {
            Text("基準曲")
                .font(.system(size:11.5, weight:.semibold))
                .foregroundStyle(ChikaTheme.secondary)
            switch session.reference {
            case .none:
                VStack(alignment:.leading, spacing:8) {
                    Text("未選択（−10 LUFS の目安で書き出します）")
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                    referenceButton("基準曲を選ぶ…", action:session.chooseReference)
                }
            case .measuring:
                HStack(spacing:8) {
                    ProgressView().controlSize(.small)
                    Text("基準曲の音量を測定中…")
                        .font(.callout)
                        .foregroundStyle(ChikaTheme.secondary)
                }
            case .measured(let name, let level):
                VStack(alignment:.leading, spacing:5) {
                    Text(name)
                        .font(.system(size:12.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                    Text("\(String(format:"%.1f",level)) LUFS ・ 目標 \(ExportSession.signedLevel(session.reference.target ?? level)) LUFS")
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.mint)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    HStack(spacing:8) {
                        referenceButton("変更…", action:session.chooseReference)
                        referenceButton("解除", action:session.clearReference)
                    }
                }
            case .failed(let message):
                VStack(alignment:.leading, spacing:8) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.warning)
                        .lineLimit(3)
                        .fixedSize(horizontal:false, vertical:true)
                    HStack(spacing:8) {
                        referenceButton("再選択…", action:session.chooseReference)
                        referenceButton("−10 LUFS に戻す", action:session.clearReference)
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth:.infinity, alignment:.leading)
        .background(Color(hex:0x0C141E), in:.rect(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(ChikaTheme.border, lineWidth:1))
    }

    private func referenceButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action:action)
            .buttonStyle(.plain)
            .font(.system(size:11.5, weight:.semibold))
            .foregroundStyle(ChikaTheme.text)
            .padding(.horizontal,10)
            .frame(height:27)
            .background(ChikaTheme.field, in:.rect(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.border, lineWidth:1))
            .disabled(locked)
            .opacity(locked ? 0.5 : 1)
    }

    private var matchControl: some View {
        VStack(alignment:.leading, spacing:6) {
            HStack(spacing:7) {
                Text("アルバム単位で音量調整")
                    .font(.system(size:13.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                ChikaInfoButton(
                    label:"アルバム単位で音量調整",
                    text:"選んだ曲をひとまとめにして、曲が切り替わったときの音量差を抑えます。別のアルバムから選んだ曲も、今回チェックした全曲を1組として扱います。"
                )
                Spacer(minLength:4)
                Toggle("アルバム単位で音量調整", isOn:$session.matchSelection)
                    .labelsHidden()
                    .toggleStyle(ChikaSwitchToggleStyle())
                    .disabled(locked || session.selected.count < 2)
                    .accessibilityLabel("アルバム単位で音量調整")
                    .accessibilityValue(session.matchSelection ? "ON" : "OFF")
            }
            Text(matchDescription)
                .font(.system(size:10.5))
                .foregroundStyle(session.selected.count < 2 ? ChikaTheme.warning.opacity(0.9) : ChikaTheme.secondary)
                .fixedSize(horizontal:false, vertical:true)
        }
    }

    private var intraTrackControl: some View {
        VStack(alignment:.leading, spacing:6) {
            HStack(spacing:7) {
                Text("曲中の音量上昇を抑える")
                    .font(.system(size:13.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                ChikaInfoButton(
                    label:"曲中の音量上昇を抑える",
                    text:"急な音量上昇（最大3 dB）に加え、2番以降などに続く持続的な音量上昇（最大1.5 dB）も、合わせて最大3 dBまで緩やかに抑えます。小さな音の持ち上げや、サビなど繰り返す自然な強弱の抑制はしません。"
                )
                Spacer(minLength:4)
                Toggle("曲中の音量上昇を抑える", isOn:$session.intraTrackLevel)
                    .labelsHidden()
                    .toggleStyle(ChikaSwitchToggleStyle())
                    .disabled(locked)
                    .accessibilityLabel("曲中の音量上昇を抑える")
                    .accessibilityValue(session.intraTrackLevel ? "ON" : "OFF")
            }
            Text("急な上昇に加え、2番以降などに続く音量上昇も合わせて最大3 dBまで抑えます。静かな部分は持ち上げません。")
                .font(.system(size:10.5))
                .foregroundStyle(ChikaTheme.secondary)
                .fixedSize(horizontal:false, vertical:true)
        }
    }

    private var matchDescription: String {
        if session.selected.count < 2 { return "2曲以上で適用" }
        if session.matchSelection {
            return "今回チェックした\(session.selected.count)曲を1組として揃えます。"
        }
        return "曲ごとに目標ラウドネスへ合わせます。"
    }
}

// MARK: - 04 Output

private struct OutputPane: View {
    let session: ExportSession
    let combined: Bool

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            ChikaPaneHeader(number:combined ? "03" : "04", title:combined ? "書き出す" : "出力") { EmptyView() }
            ScrollView {
                VStack(alignment:.leading, spacing:15) {
                    if combined {
                        VolumeControls(session:session, includePeak:false)
                        Divider().overlay(ChikaTheme.border)
                    }
                    if combined && !session.busy && hasOutcomeContent {
                        ExportResultCard(session:session)
                    }
                    OutputControls(session:session)
                    if !combined && !session.busy {
                        ExportResultCard(session:session)
                    }
                }
                .padding(.vertical,14)
            }
            ExportFooter(session:session)
        }
        .padding(.horizontal,16)
        .padding(.top,15)
        .padding(.bottom,13)
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .background(ChikaTheme.pane)
    }

    private var hasOutcomeContent: Bool {
        session.completionState != .idle || session.result != nil || !session.message.isEmpty
            || !session.issues.isEmpty || !session.failures.isEmpty
    }
}

private struct OutputControls: View {
    @Bindable var session: ExportSession
    private let columns = [
        GridItem(.flexible(), spacing:8),
        GridItem(.flexible(), spacing:8),
    ]
    private var locked: Bool { session.controlsLocked }

    var body: some View {
        VStack(alignment:.leading, spacing:13) {
            Text("出力形式")
                .font(.system(size:13.5, weight:.semibold))
                .foregroundStyle(ChikaTheme.text)

            LazyVGrid(columns:columns, spacing:8) {
                ForEach(ExportSession.formats, id:\.self) { format in
                    let selected = session.format == format
                    Button {
                        session.format = format
                    } label: {
                        Text(format.uppercased())
                            .font(.system(size:12.5, weight:.semibold))
                            .foregroundStyle(selected ? ChikaTheme.text : ChikaTheme.secondary)
                            .frame(maxWidth:.infinity)
                            .frame(height:34)
                            .background(selected ? Color(hex:0x35475B) : ChikaTheme.field, in:.rect(cornerRadius:8))
                            .overlay(
                                RoundedRectangle(cornerRadius:8)
                                    .stroke(selected ? ChikaTheme.mint.opacity(0.62) : ChikaTheme.border, lineWidth:1)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(locked)
                    .opacity(locked ? 0.6 : 1)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            Text(outputSpec)
                .font(.system(size:11.5, weight:.medium))
                .foregroundStyle(ChikaTheme.secondary)
                .monospacedDigit()

            VStack(alignment:.leading, spacing:7) {
                Text("保存先")
                    .font(.system(size:13.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                Button(action:session.chooseDestination) {
                    HStack(spacing:9) {
                        Image(systemName:"folder")
                            .font(.system(size:14, weight:.semibold))
                            .foregroundStyle(ChikaTheme.mint)
                        VStack(alignment:.leading, spacing:1) {
                            Text(session.destination.lastPathComponent)
                                .font(.system(size:12.5, weight:.semibold))
                                .foregroundStyle(ChikaTheme.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(session.destination.path)
                                .font(.system(size:9.5))
                                .foregroundStyle(ChikaTheme.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength:4)
                        Image(systemName:"ellipsis")
                            .font(.system(size:13, weight:.bold))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    .padding(.horizontal,11)
                    .frame(height:48)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(ChikaTheme.borderStrong.opacity(0.85), lineWidth:1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(locked)
                .opacity(locked ? 0.6 : 1)
                .help(session.destination.path + "\nクリックで保存先を変更")
                .accessibilityLabel("保存先を選択")
                .accessibilityValue(session.destination.path)
            }
        }
    }

    private var outputSpec: String {
        session.format == "mp3" ? "48 kHz ・ 320 kbps" : "48 kHz ・ 24 bit"
    }
}

private struct TrackIssueItem: Identifiable {
    let url: URL
    let detail: String
    var id: URL { url }
    var title: String { url.deletingPathExtension().lastPathComponent }
}

private extension ExportSession.CompletionState {
    var title: String {
        switch self {
        case .idle: "確認事項"
        case .completed: "書き出し完了"
        case .partial: "一部の曲を書き出しました"
        case .cancelled: "書き出しを中止しました"
        case .failed: "書き出しに失敗しました"
        }
    }
    var icon: String {
        switch self {
        case .idle, .partial: "exclamationmark.triangle.fill"
        case .completed: "checkmark.circle.fill"
        case .cancelled: "stop.circle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }
    var tone: Color {
        switch self {
        case .completed: ChikaTheme.mint
        case .failed: ChikaTheme.danger
        case .idle, .partial, .cancelled: ChikaTheme.warning
        }
    }
}

private struct ExportResultCard: View {
    let session: ExportSession
    @State private var showingDetails = false
    private var state: ExportSession.CompletionState { session.completionState }

    private var failureItems: [TrackIssueItem] {
        session.files.compactMap { url in
            guard let failure = session.failures[url] else { return nil }
            return TrackIssueItem(url:url, detail:failure.isEmpty ? "書き出せませんでした" : failure)
        }
    }
    private var fallbackItems: [TrackIssueItem] {
        session.files.compactMap { url in
            guard let outcome = session.outcomes[url], !outcome.failed, outcome.restoreStatus == "fallback" else { return nil }
            let reason = outcome.fallbackReason.isEmpty ? "軽減処理を適用できませんでした" : outcome.fallbackReason
            return TrackIssueItem(url:url, detail:reason)
        }
    }
    private var hasContent: Bool {
        state != .idle || !session.message.isEmpty || !failureItems.isEmpty || !session.issues.isEmpty
    }
    private var borderTone: Color {
        if state == .failed { return ChikaTheme.danger.opacity(0.45) }
        if state == .partial || state == .cancelled { return state.tone.opacity(0.42) }
        if !failureItems.isEmpty || !fallbackItems.isEmpty { return ChikaTheme.warning.opacity(0.38) }
        return ChikaTheme.border
    }

    var body: some View {
        if hasContent {
            VStack(alignment:.leading, spacing:10) {
                if state != .idle {
                    HStack(spacing:8) {
                        Image(systemName:state.icon)
                            .foregroundStyle(state.tone)
                        Text(state.title)
                            .font(.system(size:12.5, weight:.semibold))
                            .foregroundStyle(ChikaTheme.text)
                        Spacer(minLength:0)
                    }
                    .accessibilityElement(children:.combine)
                    .accessibilityLabel(state.title)
                    if !session.message.isEmpty {
                        Text(session.message)
                            .font(.caption)
                            .foregroundStyle(ChikaTheme.secondary)
                            .fixedSize(horizontal:false, vertical:true)
                    }
                    if let matched = session.matchedLevel, state == .completed || state == .partial {
                        VStack(alignment:.leading, spacing:3) {
                            HStack(alignment:.firstTextBaseline, spacing:6) {
                                Text("共通の実測目標")
                                    .font(.system(size:11.5, weight:.medium))
                                    .foregroundStyle(ChikaTheme.secondary)
                                Spacer(minLength:4)
                                Text(ExportSession.signedLevel(matched) + " LUFS")
                                    .font(.system(size:14, weight:.bold))
                                    .foregroundStyle(ChikaTheme.mint)
                                    .monospacedDigit()
                            }
                            Text("曲ごとの実測値は「選曲」の各行に表示しています。")
                                .font(.system(size:10))
                                .foregroundStyle(ChikaTheme.tertiary)
                                .fixedSize(horizontal:false, vertical:true)
                        }
                        .padding(.horizontal,10).padding(.vertical,8)
                        .background(ChikaTheme.mint.opacity(0.085), in:.rect(cornerRadius:8))
                        .overlay(RoundedRectangle(cornerRadius:8).stroke(ChikaTheme.mint.opacity(0.25), lineWidth:1))
                    }
                } else if !session.message.isEmpty {
                    ChikaNotice(
                        text:session.message,
                        tone:ChikaTheme.warning,
                        icon:"exclamationmark.triangle.fill"
                    )
                }

                if !fallbackItems.isEmpty {
                    issueGroup(
                        title:"標準処理へ復帰 \(fallbackItems.count)曲",
                        icon:"arrow.uturn.backward.circle.fill",
                        tone:ChikaTheme.warning,
                        items:fallbackItems
                    )
                }

                if !failureItems.isEmpty {
                    issueGroup(
                        title:"失敗 \(failureItems.count)曲",
                        icon:"xmark.octagon.fill",
                        tone:state == .failed ? ChikaTheme.danger : ChikaTheme.warning,
                        items:failureItems
                    )
                }

                if !session.issues.isEmpty {
                    Button {
                        showingDetails.toggle()
                    } label: {
                        HStack(spacing:6) {
                            Image(systemName:"list.bullet.rectangle")
                            Text(state == .idle ? "確認事項 \(session.issues.count)件を表示" : "処理の内訳 \(session.issues.count)件")
                            Spacer(minLength:0)
                            Image(systemName:"chevron.right").font(.caption2)
                        }
                        .font(.system(size:11, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                        .padding(.horizontal,9).frame(height:28)
                        .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.border, lineWidth:1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented:$showingDetails, arrowEdge:.leading) {
                        ScrollView {
                            Text(session.issues.joined(separator:"\n\n"))
                                .font(.caption)
                                .foregroundStyle(ChikaTheme.text)
                                .textSelection(.enabled)
                                .frame(maxWidth:.infinity, alignment:.leading)
                                .padding(14)
                        }
                        .frame(width:370, height:220)
                        .background(ChikaTheme.card)
                        .preferredColorScheme(.dark)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth:.infinity, alignment:.leading)
            .background(ChikaTheme.card, in:.rect(cornerRadius:11))
            .overlay(
                RoundedRectangle(cornerRadius:11)
                    .stroke(borderTone, lineWidth:1)
            )
        }
    }

    private func issueGroup(title:String, icon:String, tone:Color, items:[TrackIssueItem]) -> some View {
        VStack(alignment:.leading, spacing:6) {
            Label(title, systemImage:icon)
                .font(.system(size:11.5, weight:.semibold))
                .foregroundStyle(tone)
            ForEach(items) { item in
                VStack(alignment:.leading, spacing:1) {
                    Text(item.title)
                        .font(.system(size:11, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.detail)
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth:.infinity, alignment:.leading)
        .background(tone.opacity(0.075), in:.rect(cornerRadius:8))
    }
}

private struct ExportFooter: View {
    @Bindable var session: ExportSession

    private var buttonHelp: String {
        if session.selected.isEmpty { return "書き出す曲を選んでください。" }
        if session.measuring { return "基準曲の音量測定が終わるまでお待ちください。" }
        if session.apollo && !session.addon.isInstalled { return "Apollo モデルを導入するか、AI 帯域復元を OFF にしてください。" }
        if case .failed = session.reference { return "基準曲を選び直すか、−10 LUFS に戻してください。" }
        return "選択した\(session.selected.count)曲を書き出します。"
    }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            HStack(spacing:7) {
                Image(systemName:"lock.fill")
                    .font(.system(size:11, weight:.semibold))
                    .foregroundStyle(ChikaTheme.secondary)
                Text("原音を保持")
                    .font(.system(size:12, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                Spacer(minLength:4)
                Text("入力ファイルは変更しません")
                    .font(.system(size:10))
                    .foregroundStyle(ChikaTheme.tertiary)
            }
            Divider().overlay(ChikaTheme.border.opacity(0.7))
            if session.busy {
                busyControls
            } else {
                idleControls
            }
        }
        .padding(.top,9)
        .overlay(alignment:.top) {
            Rectangle().fill(ChikaTheme.border.opacity(0.8)).frame(height:1)
        }
    }

    private var busyControls: some View {
        VStack(alignment:.leading, spacing:9) {
            HStack(spacing:8) {
                Text(session.stopping ? "停止しています…" : (session.phase.isEmpty ? "書き出し中…" : session.phase))
                    .font(.system(size:12, weight:.medium))
                    .foregroundStyle(ChikaTheme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength:4)
                Text(session.progress, format:.percent.precision(.fractionLength(0)))
                    .font(.system(size:11.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.mint)
                    .monospacedDigit()
            }
            ProgressView(value:min(max(session.progress, 0), 1))
                .tint(ChikaTheme.mint)
            Button {
                session.stop()
            } label: {
                Label("書き出しを中止", systemImage:"stop.fill")
                    .font(.system(size:12.5, weight:.semibold))
                    .frame(maxWidth:.infinity)
                    .frame(height:40)
                    .foregroundStyle(ChikaTheme.text)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:9))
                    .overlay(RoundedRectangle(cornerRadius:9).stroke(ChikaTheme.warning.opacity(0.5), lineWidth:1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.stopping)
            .opacity(session.stopping ? 0.5 : 1)
            .keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var idleControls: some View {
        if let folder = session.result {
            VStack(spacing:8) {
                HStack(spacing:8) {
                    Button {
                        NSWorkspace.shared.open(folder)
                    } label: {
                        Label("保存先を開く", systemImage:"folder.fill")
                            .font(.system(size:12.5, weight:.bold))
                            .frame(maxWidth:.infinity)
                            .frame(height:46)
                            .foregroundStyle(ChikaTheme.mintInk)
                            .background(ChikaTheme.mint, in:.rect(cornerRadius:10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        session.start()
                    } label: {
                        Label("再書き出し", systemImage:"arrow.clockwise")
                            .font(.system(size:12, weight:.semibold))
                            .frame(maxWidth:.infinity)
                            .frame(height:46)
                            .foregroundStyle(ChikaTheme.text)
                            .background(ChikaTheme.field, in:.rect(cornerRadius:10))
                            .overlay(RoundedRectangle(cornerRadius:10).stroke(ChikaTheme.borderStrong, lineWidth:1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.canExport)
                    .opacity(session.canExport ? 1 : 0.45)
                    .help(buttonHelp)
                }
                Text(folder.path)
                    .font(.system(size:9.5))
                    .foregroundStyle(ChikaTheme.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth:.infinity, alignment:.leading)
                    .help(folder.path)
            }
        } else {
            VStack(alignment:.leading, spacing:6) {
                Button {
                    session.start()
                } label: {
                    HStack(spacing:8) {
                        Image(systemName:"square.and.arrow.up")
                            .font(.system(size:15, weight:.semibold))
                        Text("\(session.selected.count)曲を書き出す")
                            .font(.system(size:14.5, weight:.bold))
                    }
                    .frame(maxWidth:.infinity)
                    .frame(height:48)
                    .foregroundStyle(session.canExport ? ChikaTheme.mintInk : ChikaTheme.secondary)
                    .background(session.canExport ? ChikaTheme.mint : ChikaTheme.field, in:.rect(cornerRadius:11))
                    .overlay(
                        RoundedRectangle(cornerRadius:11)
                            .stroke(session.canExport ? ChikaTheme.mint.opacity(0.3) : ChikaTheme.borderStrong, lineWidth:1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!session.canExport)
                .help(buttonHelp)
                .accessibilityLabel("\(session.selected.count)曲を書き出す")
                .accessibilityHint(buttonHelp)

                Text("日時と設定の付いた新しいフォルダに保存します。")
                    .font(.system(size:10))
                    .foregroundStyle(ChikaTheme.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }
}

// MARK: - Applied settings summary

private struct SettingSummaryBar: View {
    let session: ExportSession
    private var chips: [String] { session.appliedSettingChips }

    var body: some View {
        HStack(spacing:11) {
            Text("今回の設定")
                .font(.system(size:12, weight:.bold))
                .foregroundStyle(ChikaTheme.mint)
                .fixedSize()
            ScrollView(.horizontal, showsIndicators:false) {
                HStack(spacing:7) {
                    ForEach(chips, id:\.self) { chip in
                        Text(chip)
                            .font(.system(size:11.5, weight:.medium))
                            .foregroundStyle(ChikaTheme.text)
                            .lineLimit(1)
                            .padding(.horizontal,11)
                            .frame(height:27)
                            .background(ChikaTheme.card, in:.rect(cornerRadius:7))
                            .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.borderStrong.opacity(0.75), lineWidth:1))
                    }
                }
                .padding(.vertical,1)
            }
        }
        .padding(.horizontal,16)
        .frame(height:56)
        .background(ChikaTheme.chrome)
        .overlay(alignment:.top) {
            Rectangle().fill(ChikaTheme.border.opacity(0.9)).frame(height:1)
        }
        .accessibilityElement(children:.combine)
        .accessibilityLabel("今回の設定: \(chips.joined(separator:"、"))")
    }
}

private func clockText(_ value: Double) -> String {
    let total = max(0, Int(value.rounded(.down)))
    return String(format:"%d:%02d", total / 60, total % 60)
}
