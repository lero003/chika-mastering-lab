import AppKit
import SwiftUI

struct Studio: View {
    let session: ExportSession
    let metadata: TrackMetadataStore
    let onOpenSettings: () -> Void
    let expandRestoreOptions: Bool
    @State private var dropTargeted = false

    init(session: ExportSession, metadata: TrackMetadataStore,
         onOpenSettings: @escaping () -> Void = {}, expandRestoreOptions: Bool = false) {
        self.session = session
        self.metadata = metadata
        self.onOpenSettings = onOpenSettings
        self.expandRestoreOptions = expandRestoreOptions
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
                            QualityPane(session:session, onOpenSettings:onOpenSettings,
                                        initiallyShowingRestoreOptions:expandRestoreOptions)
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
                            QualityPane(session:session, onOpenSettings:onOpenSettings,
                                        initiallyShowingRestoreOptions:expandRestoreOptions)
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
            guard !session.controlsLocked,
                  !local.isEmpty else { return false }
            session.load(local)
            return true
        } isTargeted: { dropTargeted = $0 }
        .task {
            session.initialScan()
            session.reconcileStemVerification()
        }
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
        .onChange(of:session.stemAddon.phase) { _, _ in
            session.reconcileStemVerification()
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
    @State private var detailTarget: TrackDetailTarget?

    private var selected: Bool { session.selected.contains(url) }
    private var active: Bool { session.active.contains(url) }
    private var item: TrackMetadata? { metadata.items[url] }
    private var title: String { url.deletingPathExtension().lastPathComponent }
    private var format: String { item?.format ?? TrackMetadataStore.formatLabel(url) }

    var body: some View {
        HStack(alignment:.center, spacing:5) {
            Button {
                session.toggleSelection(url)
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.controlsLocked)
            .accessibilityLabel("\(title)を書き出す曲に含める")
            .accessibilityValue(selected ? "選択済み" : "未選択")
            .accessibilityHint(session.controlsLocked
                ? "処理中またはモデル検証中は変更できません"
                : "押すと選択を切り替えます")
            .accessibilityAddTraits(selected ? .isSelected : [])

            if let outcome = session.outcomes[url] {
                Button {
                    detailTarget = TrackDetailTarget(
                        url:url, title:title, outcome:outcome,
                        failure:session.failures[url])
                } label: {
                    VStack(spacing:3) {
                        Image(systemName:"doc.text.magnifyingglass")
                            .font(.system(size:12, weight:.semibold))
                        Text("補正内容")
                            .font(.system(size:9, weight:.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(ChikaTheme.mint)
                    .frame(width:44, height:38)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.border, lineWidth:1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("この曲の補正内容を表示")
                .accessibilityLabel("この曲の補正内容を表示")
                .accessibilityValue("\(title)、\(outcome.statusLine)")
            }
        }
        .padding(.vertical,8)
        .padding(.horizontal,3)
        .background(
            active ? ChikaTheme.mint.opacity(0.10) : (selected ? Color.white.opacity(0.025) : Color.clear),
            in:.rect(cornerRadius:9)
        )
        .task(id:MetadataLoadKey(url:url, revision:session.filesRevision)) {
            await metadata.load(url, refreshToken:session.filesRevision)
        }
        .help(helpText)
        .sheet(item:$detailTarget) { target in
            TrackDetailSheet(target:target)
        }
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
            VStack(alignment:.leading, spacing:2) {
                Text(result)
                    .font(.system(size:10.5, weight:.medium))
                    .foregroundStyle(ChikaTheme.mint.opacity(0.9))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                if let outcome = session.outcomes[url], !outcome.restoreOptionStatuses.isEmpty {
                    Text(outcome.restoreOptionStatuses.joined(separator:" ・ "))
                        .font(.system(size:9.5))
                        .foregroundStyle(ChikaTheme.secondary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .fixedSize(horizontal:false, vertical:true)
                }
            }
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
            lines.append(contentsOf: outcome.restoreOptionDetails)
        }
        if let failure = session.failures[url] { lines.append("失敗: \(failure)") }
        return lines.joined(separator:"\n")
    }
}

// MARK: - 02 Quality

struct TrackDetailTarget: Identifiable {
    let url: URL
    let title: String
    let outcome: TrackOutcome
    let failure: String?
    var id: URL { url }
}

private extension TrackOptionState {
    var icon: String {
        switch self {
        case .applied: "checkmark.circle.fill"
        case .skipped: "minus.circle"
        case .paused: "pause.circle"
        case .reverted: "arrow.uturn.backward.circle"
        case .failed: "xmark.octagon.fill"
        case .notEvaluated: "questionmark.circle"
        }
    }

    var tone: Color {
        switch self {
        case .applied: ChikaTheme.mint
        case .skipped: ChikaTheme.secondary
        case .paused, .reverted: ChikaTheme.warning
        case .failed: ChikaTheme.danger
        case .notEvaluated: ChikaTheme.tertiary
        }
    }
}

struct TrackDetailSheet: View {
    let target: TrackDetailTarget
    var sheetHeight: CGFloat = 620
    @Environment(\.dismiss) private var dismiss

    private var outcome: TrackOutcome { target.outcome }
    private var entries: [(key: String, event: RestoreOptionEvent)] {
        outcome.restoreOptions?.requestedOptions ?? []
    }
    private var failureText: String? {
        if let failure = target.failure, !failure.isEmpty { return failure }
        if !outcome.error.isEmpty { return outcome.error }
        return nil
    }
    private var localizedSkippedNotice: String? {
        guard !outcome.failed, outcome.restoreStatus != "fallback",
              let localized = outcome.restoreOptions?.localizedApollo,
              localized.requested == true,
              localized.applied != true,
              localized.inferenceExecuted == true else { return nil }
        return "限定Apolloでは、補完を使わない場合も通常のApollo出力ではなくApollo直前の音を後段へ渡します。後段の処理や仕上がりが変わることがあります。"
    }

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            VStack(alignment:.leading, spacing:8) {
                HStack(alignment:.firstTextBaseline, spacing:10) {
                    VStack(alignment:.leading, spacing:3) {
                        Text(target.title)
                            .font(.system(size:17, weight:.semibold))
                            .foregroundStyle(ChikaTheme.text)
                            .lineLimit(2)
                        Text("\(outcome.mode.name) ・ \(outcome.apolloText)")
                            .font(.system(size:11.5, weight:.medium))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    Spacer(minLength:8)
                    Button("閉じる") { dismiss() }
                        .buttonStyle(.plain)
                        .font(.system(size:11.5, weight:.semibold))
                        .foregroundStyle(ChikaTheme.mint)
                        .padding(.horizontal,10)
                        .frame(height:28)
                        .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("この曲の補正内容を閉じる")
                }
                HStack(spacing:7) {
                    if let count = outcome.requestedOptionCount {
                        detailBadge("選択 \(count)項目")
                    } else {
                        detailBadge("選択数は旧記録のため不明")
                    }
                    if outcome.failed {
                        detailBadge("実際の適用は未評価", tone:ChikaTheme.warning)
                    } else if outcome.requestedOptionCount != nil {
                        detailBadge("実際に適用 \(outcome.appliedOptionCount)項目")
                    } else {
                        detailBadge("適用数は旧記録のため不明")
                    }
                    if outcome.mode == .restore {
                        detailBadge(restoreStatusText)
                    }
                }
            }
            .padding(16)
            Divider().overlay(ChikaTheme.border)

            ScrollView {
                VStack(alignment:.leading, spacing:11) {
                    if outcome.failed {
                        noticeBox(
                            title:"この曲は保存されませんでした",
                            text:failureText ?? "処理を完了できませんでした。",
                            tone:ChikaTheme.danger)
                    } else if outcome.restoreStatus == "fallback" {
                        noticeBox(
                            title:"標準処理へ復帰したため、追加オプションは休止しています",
                            text:outcome.fallbackReason.isEmpty
                                ? "軽減処理を適用できませんでした。"
                                : outcome.fallbackReason,
                            tone:ChikaTheme.warning)
                    } else if outcome.mode == .restore && outcome.restoreStatus == "off" {
                        Text("ノイズ軽減は全区間見送りでした。")
                            .font(.system(size:11))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    if let localizedSkippedNotice {
                        noticeBox(
                            title:"限定Apolloについて",
                            text:localizedSkippedNotice,
                            tone:ChikaTheme.warning)
                    }

                    if !outcome.hasRestoreOptionRecord {
                        Text("この記録には追加オプションの選択・適用情報がありません。取得できる範囲の情報だけを表示しています。")
                            .font(.system(size:11.5))
                            .foregroundStyle(ChikaTheme.secondary)
                            .fixedSize(horizontal:false, vertical:true)
                    } else if entries.isEmpty {
                        Text("この書き出しでは追加オプションを選択していません。")
                            .font(.system(size:11.5))
                            .foregroundStyle(ChikaTheme.secondary)
                    } else {
                        ForEach(Array(entries.enumerated()), id:\.offset) { _, entry in
                            TrackOptionCard(key:entry.key, event:entry.event, outcome:outcome)
                        }
                    }

                    VStack(alignment:.leading, spacing:5) {
                        Text("表示について")
                            .font(.system(size:10.5, weight:.bold))
                            .foregroundStyle(ChikaTheme.secondary)
                        Text("時間は、判定または実際に音が変わった範囲です。違いが聴こえる長さを示すものではありません。")
                        Text("秒数は項目ごとの実測です。項目間で重なる場合があるため、単純に足していません。")
                        Text("設定をONにしていても、条件に合わない曲・区間では見送られます。")
                    }
                    .font(.system(size:10.5))
                    .foregroundStyle(ChikaTheme.tertiary)
                    .fixedSize(horizontal:false, vertical:true)
                }
                .padding(16)
            }
        }
        .frame(width:600, height:sheetHeight)
        .background(ChikaTheme.pane)
        .preferredColorScheme(.dark)
    }

    private var restoreStatusText: String {
        if outcome.restoreStatus == "reduced" { return "ノイズ軽減あり" }
        if outcome.restoreStatus == "off" { return "ノイズ軽減は全区間見送り" }
        if outcome.restoreStatus == "fallback" { return "標準処理へ復帰" }
        if outcome.restoreStatus == "failed" { return "失敗" }
        return outcome.restoreStatus
    }

    private func detailBadge(_ text: String, tone: Color = ChikaTheme.secondary) -> some View {
        Text(text)
            .font(.system(size:10.5, weight:.semibold))
            .foregroundStyle(tone)
            .padding(.horizontal,8)
            .frame(height:24)
            .background(ChikaTheme.field, in:.rect(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).stroke(ChikaTheme.border, lineWidth:1))
    }

    private func noticeBox(title: String, text: String, tone: Color) -> some View {
        VStack(alignment:.leading, spacing:3) {
            Text(title)
                .font(.system(size:11.5, weight:.semibold))
                .foregroundStyle(tone)
            Text(text)
                .font(.system(size:10.5))
                .foregroundStyle(ChikaTheme.secondary)
                .fixedSize(horizontal:false, vertical:true)
        }
        .padding(10)
        .frame(maxWidth:.infinity, alignment:.leading)
        .background(tone.opacity(0.075), in:.rect(cornerRadius:8))
    }
}

private struct TrackOptionCard: View {
    let key: String
    let event: RestoreOptionEvent
    let outcome: TrackOutcome
    @State private var showingRanges = false
    @State private var showingToneRanges = false

    private var guide: RestoreOptionGuide? { restoreOptionGuide(for:key) }
    private var title: String { guide?.title ?? key }
    private var state: TrackOptionState {
        outcome.optionState(for:key,event:event)
    }
    private var isPathOption: Bool {
        ["sideClarity","upperSide","presence"].contains(key)
    }
    private var hasPathInfo: Bool {
        isPathOption && (
            event.basePathApplied != nil || event.stemPathApplied != nil
            || event.metricScope != nil || event.scope != nil
            || event.basePath != nil || event.stemPath != nil
        )
    }
    private var topIsStemPath: Bool {
        event.metricScope == "stem-path-only"
            || (event.scope == "stem-instrumental" && event.basePath != nil)
    }
    private var basePathAppliedValue: Bool {
        if topIsStemPath { return event.basePath?.applied == true }
        return event.basePathApplied ?? (event.applied == true)
    }
    private var stemPathAppliedValue: Bool {
        if topIsStemPath { return event.stemPathApplied ?? (event.applied == true) }
        return event.stemPathApplied ?? (event.stemPath?.applied == true)
    }
    private var pathBaseRanges: [RestoreRangeEvent] {
        if topIsStemPath { return event.basePath?.ranges ?? [] }
        return event.ranges ?? []
    }
    private var pathStemRanges: [RestoreRangeEvent] {
        if topIsStemPath { return event.ranges ?? [] }
        return event.stemPath?.ranges ?? []
    }

    var body: some View {
        VStack(alignment:.leading, spacing:7) {
            HStack(alignment:.firstTextBaseline, spacing:7) {
                Image(systemName:state.icon)
                    .font(.system(size:12, weight:.semibold))
                    .foregroundStyle(state.tone)
                Text(state.label)
                    .font(.system(size:10.5, weight:.bold))
                    .foregroundStyle(state.tone)
                Text(title)
                    .font(.system(size:12.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                Spacer(minLength:4)
                if let guide {
                    RestoreOptionInfoButton(guide:guide)
                }
            }

            if state == .applied {
                if metricLines.isEmpty {
                    Text("時間・区間の詳細はこの記録に含まれていません。")
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                } else {
                    ForEach(metricLines, id:\.self) { line in
                        Text(line)
                            .font(.system(size:11))
                            .foregroundStyle(ChikaTheme.text)
                            .fixedSize(horizontal:false, vertical:true)
                    }
                }
            } else if state == .failed {
                Text(reasonSentence)
                    .font(.system(size:10.5))
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
            } else if state == .notEvaluated {
                Text("この曲は保存されていないか、この処理まで到達していないため未評価です。")
                    .font(.system(size:10.5))
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
            } else {
                Text(reasonSentence)
                    .font(.system(size:10.5))
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
                ForEach(skippedMetricLines, id:\.self) { line in
                    Text(line)
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                }
            }

            if state == .applied, let guide {
                ForEach(listeningSentences(guide), id:\.self) { sentence in
                    Text(sentence)
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.mint.opacity(0.9))
                        .fixedSize(horizontal:false, vertical:true)
                }
            }

            if state == .applied {
                if hasPathInfo {
                    let baseRanges = basePathAppliedValue ? pathBaseRanges : []
                    let stemRanges = stemPathAppliedValue ? pathStemRanges : []
                    if !baseRanges.isEmpty || !stemRanges.isEmpty {
                        DisclosureGroup(isExpanded:$showingRanges) {
                            VStack(alignment:.leading, spacing:5) {
                                if !baseRanges.isEmpty {
                                    Text("通常の2mix経路")
                                        .font(.system(size:10, weight:.semibold))
                                        .foregroundStyle(ChikaTheme.secondary)
                                    ForEach(Array(baseRanges.enumerated()), id:\.offset) { _, range in
                                        rangeLine(range)
                                    }
                                }
                                if !stemRanges.isEmpty {
                                    Text("伴奏経路（分離を採用）")
                                        .font(.system(size:10, weight:.semibold))
                                        .foregroundStyle(ChikaTheme.secondary)
                                    ForEach(Array(stemRanges.enumerated()), id:\.offset) { _, range in
                                        rangeLine(range)
                                    }
                                }
                            }
                            .padding(.top,4)
                        } label: {
                            Text("区間をすべて見る（\(pathRangeSummary(base:baseRanges, stem:stemRanges))）")
                                .font(.system(size:10.5, weight:.medium))
                                .foregroundStyle(ChikaTheme.secondary)
                        }
                        .tint(ChikaTheme.mint)
                    }
                } else if let ranges = primaryRanges, !ranges.isEmpty {
                    DisclosureGroup(isExpanded:$showingRanges) {
                        VStack(alignment:.leading, spacing:4) {
                            ForEach(Array(ranges.enumerated()), id:\.offset) { _, range in
                                rangeLine(range)
                            }
                        }
                        .padding(.top,4)
                    } label: {
                        Text("区間をすべて見る（\(ranges.count)区間）")
                            .font(.system(size:10.5, weight:.medium))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    .tint(ChikaTheme.mint)
                }
            }

            if state == .applied, key == "stemRepair",
               let tone = event.instrumentalTone,
               let ranges = tone.ranges, !ranges.isEmpty {
                DisclosureGroup(isExpanded:$showingToneRanges) {
                    VStack(alignment:.leading, spacing:4) {
                        ForEach(Array(ranges.enumerated()), id:\.offset) { _, range in
                            rangeLine(range)
                        }
                    }
                    .padding(.top,4)
                } label: {
                    Text("伴奏専用の中高域補正の区間（\(ranges.count)区間）")
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                }
                .tint(ChikaTheme.mint)
            }
        }
        .padding(10)
        .frame(maxWidth:.infinity, alignment:.leading)
        .background(ChikaTheme.card, in:.rect(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(ChikaTheme.border, lineWidth:1))
        .accessibilityElement(children:.contain)
    }

    private var reasonSentence: String {
        let text = event.reasonText?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        if !text.isEmpty { return text }
        if let reason = event.reason, !reason.isEmpty { return reason }
        return "理由は記録されていません。"
    }

    private var metricLines: [String] {
        var lines: [String] = []
        if hasPathInfo {
            if basePathAppliedValue {
                if topIsStemPath, let base = event.basePath {
                    appendPathMetrics(
                        label:"通常の2mix経路",
                        appliedSeconds: base.appliedSeconds,
                        changedSeconds: base.changedSeconds,
                        changedStart: base.changedStartSeconds,
                        changedEnd: base.changedEndSeconds,
                        ranges: base.ranges,
                        lines:&lines)
                } else if !topIsStemPath {
                    appendPathMetrics(
                        label:"通常の2mix経路",
                        appliedSeconds: event.appliedSeconds,
                        changedSeconds: event.changedSeconds,
                        changedStart: event.changedStartSeconds,
                        changedEnd: event.changedEndSeconds,
                        ranges: event.ranges,
                        lines:&lines)
                }
            }
            if stemPathAppliedValue {
                if !topIsStemPath, let stem = event.stemPath {
                    appendPathMetrics(
                        label:"伴奏経路（分離を採用）",
                        appliedSeconds: stem.appliedSeconds,
                        changedSeconds: stem.changedSeconds,
                        changedStart: stem.changedStartSeconds,
                        changedEnd: stem.changedEndSeconds,
                        ranges: stem.ranges,
                        lines:&lines)
                } else if topIsStemPath {
                    appendPathMetrics(
                        label:"伴奏経路（分離を採用）",
                        appliedSeconds: event.appliedSeconds,
                        changedSeconds: event.changedSeconds,
                        changedStart: event.changedStartSeconds,
                        changedEnd: event.changedEndSeconds,
                        ranges: event.ranges,
                        lines:&lines)
                }
            }
            if key == "sideClarity", !topIsStemPath, basePathAppliedValue,
               outcome.restoreOptions?.presence?.requested == true,
               let combined = event.combined,
               combined.applied == true,
               let seconds = combined.changedSeconds, seconds > 0 {
                var text = "通常の2mix経路の左右・中高域併用（重複を除く）: \(durationText(seconds))"
                if let start = combined.changedStartSeconds,
                   let end = combined.changedEndSeconds, end > start {
                    text += "（\(rangeClock(start))〜\(rangeClock(end))）"
                }
                lines.append(text)
            }
            return lines
        }
        if key == "body" {
            lines.append("曲全体")
            if let gain = event.maxGainDb ?? event.gainDb, gain > 0.0001 {
                lines.append(String(format:"中低域を最大 +%.1f dB補正", gain))
            }
            return lines
        }
        if key == "preserveAir" {
            if let before = event.cutoffBeforeHz, let after = event.cutoffAfterHz {
                if after > before + 0.01 {
                    lines.append("固定ローパス: \(frequencyText(before)) → \(frequencyText(after))")
                } else {
                    lines.append("固定ローパス: \(frequencyText(before)) のまま")
                }
            }
            if let changed = event.changedSeconds, changed > 0 {
                lines.append("実際に音が変わった時間: \(durationText(changed))")
            }
            return lines
        }
        if key == "stemRepair" {
            if let seconds = event.adoptionSeconds, seconds > 0 {
                if let count = event.adoptionRangeCount ?? event.adoptionRanges?.count {
                    lines.append("採用区間: \(count)区間・\(durationText(seconds))")
                } else {
                    lines.append("採用区間: \(durationText(seconds))")
                }
            }
            if event.instrumentalToneApplied == true,
               let seconds = event.instrumentalToneSeconds ?? event.instrumentalTone?.appliedSeconds,
               seconds > 0 {
                lines.append("伴奏専用の中高域補正: \(durationText(seconds))（採用区間とは別）")
            }
            if let changed = event.changedFromBaseSeconds, changed > 0 {
                lines.append("通常の2mix補正と比べて変わった時間: \(durationText(changed))")
            }
            if let changed = event.changedFromInputSeconds, changed > 0 {
                lines.append("入力との差（通常補正を含む全体）: \(durationText(changed))")
            } else if let changed = event.changedSeconds, changed > 0 {
                lines.append("実際に音が変わった時間: \(durationText(changed))")
            }
            return lines
        }
        if key == "localizedApollo" {
            if let candidates = event.candidateSeconds {
                lines.append(candidates > 0
                    ? "解析した候補: \(durationText(candidates))"
                    : "解析した候補: なし")
            }
            if let mixed = event.mixedSeconds, mixed > 0 {
                let count = event.ranges?.count ?? event.selectedRangeCount
                if let count {
                    lines.append("補完を混ぜた区間: \(count)区間・\(durationText(mixed))")
                } else {
                    lines.append("補完を混ぜた時間: \(durationText(mixed))")
                }
            }
            if let weight = event.maximumMixWeight {
                lines.append("最大混合率: \(Int((weight * 100).rounded()))%")
            }
            if let changed = event.changedSeconds, changed > 0 {
                lines.append("実際に音が変わった時間: \(durationText(changed))")
            }
            return lines
        }
        if let seconds = event.appliedSeconds, seconds > 0 {
            if let count = event.ranges?.count, count > 0 {
                lines.append("対象区間: \(count)区間・\(durationText(seconds))")
            } else {
                lines.append("対象時間: \(durationText(seconds))")
            }
        }
        if let changed = event.changedSeconds, changed > 0 {
            var text = "実際に音が変わった時間: \(durationText(changed))"
            if let start = event.changedStartSeconds, let end = event.changedEndSeconds, end > start {
                text += "（\(rangeClock(start))〜\(rangeClock(end))）"
            }
            lines.append(text)
        }
        if key == "sideClarity",
           outcome.restoreOptions?.presence?.requested == true,
           let combined = event.combined,
           combined.applied == true,
           let seconds = combined.changedSeconds, seconds > 0 {
            var text = "左右と中高域を併用した実際の変化（重複を除く）: \(durationText(seconds))"
            if let start = combined.changedStartSeconds, let end = combined.changedEndSeconds, end > start {
                text += "（\(rangeClock(start))〜\(rangeClock(end))）"
            }
            lines.append(text)
        }
        return lines
    }

    private func appendPathMetrics(
        label: String,
        appliedSeconds: Double?,
        changedSeconds: Double?,
        changedStart: Double?,
        changedEnd: Double?,
        ranges: [RestoreRangeEvent]?,
        lines: inout [String]
    ) {
        if let seconds = appliedSeconds, seconds > 0 {
            if let count = ranges?.count, count > 0 {
                lines.append("\(label)の対象区間: \(count)区間・\(durationText(seconds))")
            } else {
                lines.append("\(label)の対象時間: \(durationText(seconds))")
            }
        }
        if let changed = changedSeconds, changed > 0 {
            var text = "\(label)の実際の音の変化: \(durationText(changed))"
            if let start = changedStart, let end = changedEnd, end > start {
                text += "（\(rangeClock(start))〜\(rangeClock(end))）"
            }
            lines.append(text)
        }
    }

    private var skippedMetricLines: [String] {
        var lines: [String] = []
        if key == "localizedApollo", event.inferenceExecuted == true {
            if let candidates = event.candidateSeconds {
                lines.append(candidates > 0
                    ? "解析した候補: \(durationText(candidates))"
                    : "補完対象の候補は見つかりませんでした")
            }
            if let mixed = event.mixedSeconds {
                lines.append("補完を混ぜた時間: \(durationText(mixed))")
            }
        }
        if key == "preserveAir",
           let before = event.cutoffBeforeHz, let after = event.cutoffAfterHz {
            var text = "固定ローパス: \(frequencyText(before)) のまま"
            if let candidate = event.cutoffCandidateHz, abs(candidate - before) > 0.5 {
                text += "（候補: \(frequencyText(candidate))、変更せず）"
            } else if abs(after - before) <= 0.01 {
                text += ""
            }
            lines.append(text)
        }
        return lines
    }

    private var primaryRanges: [RestoreRangeEvent]? {
        if hasPathInfo {
            if basePathAppliedValue, !pathBaseRanges.isEmpty { return pathBaseRanges }
            if stemPathAppliedValue, !pathStemRanges.isEmpty { return pathStemRanges }
            return nil
        }
        if key == "body" { return nil }
        if key == "stemRepair" {
            return event.adoptionRanges ?? event.ranges
        }
        return event.ranges
    }

    private func pathRangeSummary(base: [RestoreRangeEvent], stem: [RestoreRangeEvent]) -> String {
        if !base.isEmpty && !stem.isEmpty {
            return "通常の2mix \(base.count)区間・伴奏 \(stem.count)区間"
        }
        if !base.isEmpty { return "通常の2mix \(base.count)区間" }
        return "伴奏 \(stem.count)区間"
    }

    private func rangeDuration(_ range: RestoreRangeEvent) -> Double {
        guard let start = range.startSeconds, let end = range.endSeconds else { return 0 }
        return max(0, end - start)
    }

    private func listeningSentences(_ guide: RestoreOptionGuide) -> [String] {
        let ranges = (primaryRanges ?? [])
            .filter { $0.startSeconds != nil && $0.endSeconds != nil }
            .sorted { rangeDuration($0) > rangeDuration($1) }
            .prefix(2)
        if !ranges.isEmpty {
            return ranges.compactMap { range in
                guard let start = range.startSeconds, let end = range.endSeconds else { return nil }
                return "\(rangeClock(start))〜\(rangeClock(end)) 付近で、\(guide.listenPrompt)を聴いてみてください。"
            }
        }
        if key == "body" || key == "preserveAir" {
            return ["曲全体で、\(guide.listenPrompt)を聴いてみてください。"]
        }
        return ["\(guide.listenPrompt)を聴いてみてください。"]
    }

    private func rangeLine(_ range: RestoreRangeEvent) -> some View {
        VStack(alignment:.leading, spacing:1) {
            HStack(spacing:6) {
                if let start = range.startSeconds, let end = range.endSeconds {
                    Text("\(rangeClock(start))〜\(rangeClock(end))")
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                        .monospacedDigit()
                }
                if let bands = range.targetBands, !bands.isEmpty {
                    Text(bandText(bands))
                        .font(.system(size:10))
                        .foregroundStyle(ChikaTheme.secondary)
                }
            }
            if let start = range.influenceStartSeconds, let end = range.influenceEndSeconds,
               let coreStart = range.startSeconds, let coreEnd = range.endSeconds,
               (abs(start - coreStart) > 0.02 || abs(end - coreEnd) > 0.02) {
                Text("前後を含む影響範囲: \(rangeClock(start))〜\(rangeClock(end))")
                    .font(.system(size:9.5))
                    .foregroundStyle(ChikaTheme.tertiary)
                    .monospacedDigit()
            }
        }
    }

    private func bandText(_ bands: [String]) -> String {
        bands.map { band in
            if band.contains("kHz") || band.contains("Hz") { return band }
            return band.replacingOccurrences(of:"-", with:"〜") + " kHz"
        }.joined(separator:"・")
    }

    private func frequencyText(_ hz: Double) -> String {
        if abs(hz / 1000 - (hz / 1000).rounded()) < 0.05 {
            return String(format:"%.0f kHz", hz / 1000)
        }
        return String(format:"%.1f kHz", hz / 1000)
    }

    private func durationText(_ seconds: Double) -> String {
        if seconds >= 10 {
            return "約\(Int(seconds.rounded()))秒"
        }
        return String(format:"約%.1f秒", seconds)
    }
}

private struct RestoreOptionGuide {
    let title: String
    let summary: String
    let mechanism: String
    let conditions: String
    let listen: String
    let listenPrompt: String
    let changes: String
}

private func restoreOptionGuide(for key: String) -> RestoreOptionGuide? {
    switch key {
    case "sideClarity":
        return RestoreOptionGuide(
            title:"左右の滲みを抑える",
            summary:"音が重なって左右ににじむ部分で、広がりを少し抑えます。",
            mechanism:"4秒ごとに音を調べ、左右の広がりが続く区間を見つけます。その区間の左右差分に含まれる4〜8 kHzと8〜12 kHzを、最大1.5 dB滑らかに抑えます。中央成分は変えません。",
            conditions:"2〜4 kHzの左右差分も含めて条件がそろう4秒区間だけが対象です。片側が無音になる場所や強い左右振りは保護し、前後250 msは滑らかに切り替えます。",
            listen:"サビの伴奏の輪郭、余韻や広がりが狭くなりすぎないか",
            listenPrompt:"サビの伴奏の輪郭や、余韻・広がりが狭くなりすぎていないか",
            changes:"左右の広がりや残響、声の子音の印象が変わることがあります。定位が良くなるとは限らず、変化を感じない場合もあります。"
        )
    case "upperSide":
        return RestoreOptionGuide(
            title:"超高域の広がりを整える",
            summary:"左右に散る細かなシャリつきが続く部分を抑えます。",
            mechanism:"12〜20 kHzで左右の音があまり似ておらず（相関が低く）、広い帯域に音が均等に散った状態が4秒続く区間を探します。該当区間の左右差分を、12〜20 kHzで最大1 dB滑らかに抑えます。",
            conditions:"12〜20 kHzの左右差分エネルギーが十分にあり、左右の音が似すぎていないことと平坦度が高いことが条件です。無音や帯域が少ない場所では動きません。片側無音などの保護と前後250 msの切り替えは共通です。",
            listen:"シンバルの消え際、空気感が残るか",
            listenPrompt:"シンバルの消え際や空気感が残っているか",
            changes:"高域の空気感が減ったり、シンバルの余韻が短く感じられたりする可能性があります。"
        )
    case "preserveAir":
        return RestoreOptionGuide(
            title:"高域の抜けを保つ",
            summary:"高い音が弱いときなどに、トゲ抜きで削る高音の範囲を狭めます。",
            mechanism:"トゲ抜きの動的な抑え方はそのままに、固定のローパスを弱めます。高域が暗い、またはApolloで高域が持ち上がったと判定したときだけ、固定ローパスを最大2.5 kHz緩めます。",
            conditions:"自動トゲ抜きが弱〜極のときだけ使えます。有音区間の高域が暗い、またはApollo前後の比較で高域が0.5 dB以上持ち上がった場合に限ります。無音や小さい音は判定に使いません。",
            listen:"息やハイハットの抜け。刺さる瞬間を抑える処理は続く",
            listenPrompt:"息やハイハットの抜け。刺さる瞬間を抑える処理は続くか",
            changes:"高域が明るくなる一方、耳に刺さる成分が残りやすくなる場合があります。トゲ抜きOFF時は無処理です。"
        )
    case "presence":
        return RestoreOptionGuide(
            title:"中高域の濁りを抑える",
            summary:"歌と楽器が重なる高さで、左右に広がる音を少し抑えます。",
            mechanism:"2〜4.5 kHzの左右差分が周囲より持ち上がり、平坦に広がる状態が4秒続く区間だけ、左右差分を最大1 dB抑えます。",
            conditions:"歌の子音を守るため、中央成分は変更しません。左右の滲み抑制もONのときは同じ音から両方を判定し、重なる周波数は大きい方の抑え方を一度だけ適用します。保護と切り替えは共通です。",
            listen:"子音、ギター、スネア。滲み抑制と重なる箇所は強い方を一度だけ適用",
            listenPrompt:"子音、ギター、スネアの印象",
            changes:"子音の輪郭や楽器の立ち上がりが変わることがあります。"
        )
    case "body":
        return RestoreOptionGuide(
            title:"中低域の厚みを補う",
            summary:"曲全体で低めの音が薄いとき、少し厚みを加えます。",
            mechanism:"曲全体の150〜350 Hzの量を350 Hz〜2 kHzと比べ、低めの音が継続的に薄い曲だけに、弱い低域シェルフで最大+0.5 dB加えます。",
            conditions:"一時的に編成が薄い区間や無音は判定に使いません。低域が十分にある曲、測れない曲では動きません。曲全体にかける処理です。",
            listen:"声の厚み、ベースがこもらないか",
            listenPrompt:"声の厚みや、ベースがこもっていないか",
            changes:"低域がこもったり、全体のバランスが重く感じられたりする可能性があります。"
        )
    case "localizedApollo":
        return RestoreOptionGuide(
            title:"Apolloを欠けた高域に限定",
            summary:"Apolloの補完を、高い音が急に減った区間と帯域に絞ります。",
            mechanism:"Apolloは曲全体を推論しますが、曲内の周辺と比べて8〜20 kHzが急に落ちた区間だけ、Apolloが補った差分のうち欠けた帯域（8〜12／12〜14／14〜20 kHz）を滑らかに混ぜます。",
            conditions:"有音の区間で、高域の減少・帯域ごとの崩れ・前後の変化・十分な持続がそろう必要があります。候補ごとにL／R／Mid／Sideの狭帯域ピークと欠損の改善を、前後フェードと保護を含む実際の候補音声で再検査し、問題があれば混合率を下げるか見送ります。補完は8〜20 kHzの欠損帯域に限り、外側には滑らかな遷移を設けます。7 kHzや21 kHzの帯域は変更しませんが、8〜20 kHzの境界付近は遷移域の影響を受けます。",
            listen:"通常のApolloとの違い。見送り時はApollo直前の音を次の処理に渡す",
            listenPrompt:"通常のApolloとの違い",
            changes:"通常のApolloを使う場合と比べ、補完が少なくなる分、高域の明るさや空気感が変わる場合があります。混合0秒でも後段の処理や仕上がりが変わることがあります。"
        )
    case "stemRepair":
        return RestoreOptionGuide(
            title:"歌と伴奏を分けて補正",
            summary:"歌と伴奏を推定し、伴奏を補正した部分だけ元のミックスに戻します。",
            mechanism:"ローカルのBS-RoFormerで歌と伴奏を2つに分け、伴奏側にだけ左右の滲み・超高域・中高域の補正を行い、その差分を元のミックスに戻します。歌そのものを別処理することはありません。",
            conditions:"歌と伴奏の重なりが疑われる曲だけ推論します。分離結果の長さ・極性・左右・遅延・再合成残差・分離漏れ・音量バランスを検査し、問題があればその区間は2mixの処理に戻します。モデルは別途アドオンとして導入が必要です。",
            listen:"歌の息、伴奏の輪郭、金属的な揺れ。分離が不完全な場合は声や余韻も変わり得る",
            listenPrompt:"伴奏の広がりと歌の余韻",
            changes:"分離が完全でないと、声や余韻が変わる可能性があります。歌声がそのまま保たれるとは限りません。"
        )
    default:
        return nil
    }
}

private struct RestoreOptionInfoButton: View {
    let guide: RestoreOptionGuide
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            Image(systemName:"info.circle")
                .font(.system(size:12.5, weight:.medium))
                .foregroundStyle(hovering || showing ? ChikaTheme.mint : ChikaTheme.tertiary)
                .frame(width:20, height:20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(guide.title)の詳しい説明")
        .popover(isPresented:$showing, arrowEdge:.bottom) {
            ScrollView {
                VStack(alignment:.leading, spacing:10) {
                    Text(guide.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ChikaTheme.text)
                    detailSection("仕組み", guide.mechanism)
                    detailSection("条件・上限", guide.conditions)
                    detailSection("聴きどころ", guide.listen)
                    detailSection("変わり得る音", guide.changes)
                }
                .padding(14)
                .frame(width:330, alignment:.leading)
            }
            .frame(width:330, height:390)
            .background(ChikaTheme.card)
            .preferredColorScheme(.dark)
        }
        .accessibilityLabel("\(guide.title)の詳しい説明")
        .accessibilityHint("押すと仕組み、条件、聴きどころ、変わり得る音を表示します")
    }

    private func detailSection(_ title: String, _ text: String) -> some View {
        VStack(alignment:.leading, spacing:3) {
            Text(title)
                .font(.system(size:10.5, weight:.bold))
                .foregroundStyle(ChikaTheme.mint.opacity(0.9))
            Text(text)
                .font(.system(size:11.5))
                .foregroundStyle(ChikaTheme.secondary)
                .fixedSize(horizontal:false, vertical:true)
        }
    }
}

private struct QualityPane: View {
    @Bindable var session: ExportSession
    let onOpenSettings: () -> Void
    @State private var showingStrengthPicker = false
    @State private var showingRestoreOptions = false

    init(session: ExportSession, onOpenSettings: @escaping () -> Void,
         initiallyShowingRestoreOptions: Bool = false) {
        _session = Bindable(wrappedValue: session)
        self.onOpenSettings = onOpenSettings
        _showingRestoreOptions = State(initialValue: initiallyShowingRestoreOptions)
    }

    private var locked: Bool { session.controlsLocked }
    private var resetDisabled: Bool { locked || session.isDefault }

    var body: some View {
        VStack(alignment:.leading, spacing:0) {
            ChikaPaneHeader(number:"02", title:"音質") {
                ChikaIconButton(
                    systemName:"arrow.counterclockwise",
                    accessibilityLabel:"設定を初期値に戻す",
                    help:"方式・補正・トゲ抜き・Apollo・低域・音量・形式・追加オプションを初期値に戻します。選んだ曲と保存先はそのままです。",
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

                    if session.masteringMode == .restore {
                        restoreOptionsSection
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

    private var restoreOptionsSection: some View {
        VStack(alignment:.leading, spacing:0) {
            Button {
                withAnimation(.easeOut(duration:0.15)) {
                    showingRestoreOptions.toggle()
                }
            } label: {
                HStack(spacing:9) {
                    Image(systemName:"slider.horizontal.3")
                        .font(.system(size:13, weight:.semibold))
                        .foregroundStyle(session.activeRestoreOptionCount > 0 ? ChikaTheme.mint : ChikaTheme.secondary)
                        .frame(width:20)
                    VStack(alignment:.leading, spacing:2) {
                        Text("追加オプション")
                            .font(.system(size:13.5, weight:.semibold))
                            .foregroundStyle(ChikaTheme.text)
                        Text("ON \(session.activeRestoreOptionCount)件")
                            .font(.system(size:10.5, weight:.medium))
                            .foregroundStyle(session.activeRestoreOptionCount > 0 ? ChikaTheme.mint : ChikaTheme.tertiary)
                    }
                    Spacer(minLength:4)
                    Text(showingRestoreOptions ? "閉じる" : "開く")
                        .font(.system(size:10.5, weight:.medium))
                        .foregroundStyle(ChikaTheme.secondary)
                    Image(systemName:showingRestoreOptions ? "chevron.up" : "chevron.down")
                        .font(.system(size:10, weight:.bold))
                        .foregroundStyle(ChikaTheme.secondary)
                }
                .padding(.horizontal,11)
                .frame(minHeight:46)
                .background(ChikaTheme.field, in:.rect(cornerRadius:10))
                .overlay(
                    RoundedRectangle(cornerRadius:10)
                        .stroke(session.activeRestoreOptionCount > 0 ? ChikaTheme.mint.opacity(0.3) : ChikaTheme.border, lineWidth:1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(locked)
            .opacity(locked ? 0.6 : 1)
            .accessibilityLabel("追加オプション")
            .accessibilityValue("ON \(session.activeRestoreOptionCount)件、\(showingRestoreOptions ? "開いています" : "閉じています")")
            .accessibilityHint("押すと追加オプションの説明とスイッチを表示します")

            if showingRestoreOptions {
                VStack(alignment:.leading, spacing:12) {
                    Text("ONにすると曲ごとに必要な箇所を探します。条件に合わない曲では、その補正を見送ります。")
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                        .padding(.horizontal,2)
                    restoreGroupTitle("広がり")
                    restoreOptionRow(
                        key:"sideClarity",
                        isOn:$session.sideClarity,
                        enabled:true, requirement:nil,
                        hint:"伴奏が広がってにじむ区間だけを自動で抑えます"
                    )
                    restoreOptionRow(
                        key:"upperSide",
                        isOn:$session.upperSide,
                        enabled:true, requirement:nil,
                        hint:"超高域の左右の広がりを控えめに整えます"
                    )

                    restoreGroupTitle("音色")
                    let airReady=session.deHarsh != .off
                    restoreOptionRow(
                        key:"preserveAir",
                        isOn:$session.preserveAir,
                        enabled:airReady,
                        requirement:airReady ? nil : "自動トゲ抜きON時のみ",
                        hint:"暗い曲やApolloで復元した高域を、トゲ抜きの固定ローパスから守ります"
                    )
                    restoreOptionRow(
                        key:"presence",
                        isOn:$session.presence,
                        enabled:true, requirement:nil,
                        hint:"中高域の濁りが続く区間だけ、左右の差を控えめに抑えます"
                    )
                    restoreOptionRow(
                        key:"body",
                        isOn:$session.body,
                        enabled:true, requirement:nil,
                        hint:"曲全体で中低域が薄いときだけ、厚みを控えめに補います"
                    )

                    restoreGroupTitle("AI")
                    let localizedReady=session.addon.isInstalled && session.apollo
                    let localizedRequirement:[String] = !session.addon.isInstalled
                        ? ["Apolloアドオン未導入（設定から導入）"]
                        : (session.apollo ? [] : ["AI 帯域復元（Apollo）ON時のみ"])
                    restoreOptionRow(
                        key:"localizedApollo",
                        isOn:$session.localizedApollo,
                        enabled:localizedReady,
                        requirement:localizedRequirement.first,
                        hint:"Apolloの補完を、高域が急に欠けた区間と帯域だけに限定します"
                    )
                    let stemReady=session.stemAddon.isInstalled
                    let stemRequirement = session.stemAddon.isVerifying
                        ? "2ステム補正アドオンのSHA-256を検証中"
                        : (stemReady ? nil : "2ステム補正アドオン未導入（設定から導入）")
                    restoreOptionRow(
                        key:"stemRepair",
                        isOn:$session.stemRepair,
                        enabled:stemReady,
                        requirement:stemRequirement,
                        hint:"伴奏の濁りを伴奏側だけで補正します。分離アドオンが必要です"
                    )
                    if !localizedReady || !stemReady {
                        Button {
                            onOpenSettings()
                        } label: {
                            HStack(spacing:6) {
                                Image(systemName:"gearshape")
                                Text("アドオンの設定を開く")
                                Spacer(minLength:0)
                            }
                            .font(.system(size:11, weight:.semibold))
                            .foregroundStyle(ChikaTheme.mint)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("設定でApollo・BS-RoFormerの導入や削除を確認します。自動では導入されません。")
                    }
                    Text("設定は全曲共通です。ONは設定上の選択で、実際に処理する曲・区間・強さは自動で判定します。")
                        .font(.system(size:10))
                        .foregroundStyle(ChikaTheme.tertiary)
                        .fixedSize(horizontal:false, vertical:true)
                        .padding(.horizontal,2)
                }
                .padding(.top,9)
                .transition(.opacity.combined(with:.move(edge:.top)))
            }
        }
    }

    private func restoreGroupTitle(_ title:String) -> some View {
        Text(title)
            .font(.system(size:10.5, weight:.bold))
            .foregroundStyle(ChikaTheme.secondary)
            .padding(.horizontal,2)
            .padding(.top,2)
    }

    private func restoreOptionRow(
        key:String, isOn:Binding<Bool>,
        enabled:Bool, requirement:String?, hint:String
    ) -> some View {
        let guide=restoreOptionGuide(for:key)
        let title=guide?.title ?? key
        let detail=guide?.summary ?? ""
        return HStack(alignment:.top, spacing:10) {
            VStack(alignment:.leading, spacing:4) {
                HStack(spacing:5) {
                    Text(title)
                        .font(.system(size:13, weight:.medium))
                        .foregroundStyle(ChikaTheme.text)
                    if let guide {
                        RestoreOptionInfoButton(guide:guide)
                    }
                }
                Text(detail)
                    .font(.system(size:10.5))
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
                if let requirement {
                    Text(requirement)
                        .font(.system(size:10.5, weight:.semibold))
                        .foregroundStyle(ChikaTheme.warning)
                        .fixedSize(horizontal:false, vertical:true)
                }
            }
            Spacer(minLength:4)
            Toggle(title, isOn:isOn)
                .labelsHidden()
                .toggleStyle(ChikaSwitchToggleStyle())
                .disabled(locked || !enabled)
                .opacity(enabled ? 1 : 0.55)
                .accessibilityLabel(title)
                .accessibilityValue(isOn.wrappedValue ? "ON" : "OFF")
                .accessibilityHint(enabled ? hint : "前提不足: \(requirement ?? "利用できません")。\(hint)")
        }
        .padding(10)
        .background(ChikaTheme.paneDeep, in:.rect(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(ChikaTheme.border, lineWidth:1))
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
                    .disabled(session.busy || session.addon.isDownloading
                              || session.stemAddon.isDownloading || session.stemAddon.isVerifying)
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
    @State private var showingTrackList = false
    @State private var detailTarget: TrackDetailTarget?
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
    private var savedItems: [TrackDetailTarget] {
        session.files.compactMap { url in
            guard session.written[url] != nil, let outcome = session.outcomes[url] else { return nil }
            return TrackDetailTarget(
                url:url,
                title:url.deletingPathExtension().lastPathComponent,
                outcome:outcome,
                failure:nil)
        }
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

                if !savedItems.isEmpty {
                    DisclosureGroup(isExpanded:$showingTrackList) {
                        VStack(alignment:.leading, spacing:5) {
                            ForEach(savedItems) { item in
                                Button {
                                    detailTarget = item
                                } label: {
                                    HStack(spacing:6) {
                                        Text(item.title)
                                            .font(.system(size:11, weight:.medium))
                                            .foregroundStyle(ChikaTheme.text)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength:4)
                                        Text("この曲の補正内容")
                                            .font(.system(size:10.5, weight:.semibold))
                                            .foregroundStyle(ChikaTheme.mint)
                                        Image(systemName:"chevron.right")
                                            .font(.system(size:9, weight:.bold))
                                            .foregroundStyle(ChikaTheme.secondary)
                                    }
                                    .padding(.horizontal,9)
                                    .frame(height:30)
                                    .background(ChikaTheme.field, in:.rect(cornerRadius:7))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(item.title)の補正内容を表示")
                            }
                        }
                        .padding(.top,4)
                    } label: {
                        Label("成功した曲の補正内容（\(savedItems.count)曲）",
                              systemImage:"doc.text.magnifyingglass")
                            .font(.system(size:11, weight:.semibold))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    .tint(ChikaTheme.mint)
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
            .sheet(item:$detailTarget) { target in
                TrackDetailSheet(target:target)
            }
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
    @State private var showingDetail = false
    private var chips: [String] { session.appliedSettingChips }
    private var scrollChips: [String] {
        let format = session.format.uppercased()
        let all = chips
        if let index = all.lastIndex(of: format), index == all.count - 1 {
            return Array(all.dropLast())
        }
        return all
    }

    var body: some View {
        HStack(spacing:9) {
            VStack(alignment:.leading, spacing:2) {
                Text("今回の設定")
                    .font(.system(size:12, weight:.bold))
                    .foregroundStyle(ChikaTheme.mint)
                HStack(spacing:6) {
                    Text("ON \(session.activeRestoreOptionCount)件")
                        .font(.system(size:10.5, weight:.semibold))
                        .foregroundStyle(ChikaTheme.text)
                        .monospacedDigit()
                    Text(session.format.uppercased())
                        .font(.system(size:10.5, weight:.bold))
                        .foregroundStyle(ChikaTheme.mint)
                }
            }
            .fixedSize(horizontal:true, vertical:false)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("今回の設定。設定上のON \(session.activeRestoreOptionCount)件。形式 \(session.format.uppercased())")

            ScrollView(.horizontal, showsIndicators:false) {
                HStack(spacing:7) {
                    ForEach(scrollChips, id:\.self) { chip in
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
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("今回の設定の全項目")
            .accessibilityValue(chips.joined(separator:"、"))

            Button {
                showingDetail.toggle()
            } label: {
                Text("詳細")
                    .font(.system(size:10.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.mint)
                    .padding(.horizontal,7)
                    .frame(height:24)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:6))
            }
            .buttonStyle(.plain)
            .help("今回の設定の全項目を表示")
            .popover(isPresented:$showingDetail, arrowEdge:.bottom) {
                VStack(alignment:.leading, spacing:8) {
                    Text("今回の設定（設定上の選択・全\(chips.count)項目）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ChikaTheme.text)
                    ForEach(chips, id:\.self) { chip in
                        Text(chip)
                            .font(.callout)
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    Text("ここは設定上の選択です。実際に音へ適用した内容や見送り理由は、書き出し後の「この曲の補正内容」で確認できます。")
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.tertiary)
                        .fixedSize(horizontal:false, vertical:true)
                }
                .padding(14)
                .frame(width:280, alignment:.leading)
                .background(ChikaTheme.card)
                .preferredColorScheme(.dark)
            }
            .accessibilityLabel("今回の設定の詳細")
            .accessibilityValue(chips.joined(separator:"、"))
        }
        .padding(.horizontal,16)
        .frame(height:56)
        .background(ChikaTheme.chrome)
        .overlay(alignment:.top) {
            Rectangle().fill(ChikaTheme.border.opacity(0.9)).frame(height:1)
        }
    }
}

private func clockText(_ value: Double) -> String {
    let total = max(0, Int(value.rounded(.down)))
    return String(format:"%d:%02d", total / 60, total % 60)
}

private func rangeClock(_ value: Double) -> String {
    let total = max(0, Int(value.rounded()))
    return String(format:"%d:%02d", total / 60, total % 60)
}
