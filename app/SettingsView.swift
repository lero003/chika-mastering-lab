import AppKit
import SwiftUI

struct SettingsView: View {
    let player: Player
    let queue: ImportQueue
    let preview: NoisePreview
    @Bindable var session: ExportSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirmInstall = false
    @State private var confirmDelete = false
    @State private var showAppData = false

    private let modelPageURL = URL(string:"https://huggingface.co/audio-cpp/audio.cpp-gguf/tree/6cfb9fb92f11caa4c99665eff95f9ed44daad818/Apollo-GGUF")!
    private let licenseURL = URL(string:"https://creativecommons.org/licenses/by-sa/4.0/")!

    private var resetLocked: Bool {
        session.controlsLocked || session.isDefault
    }
    private var installLocked: Bool {
        session.busy || session.scanning || session.measuring || session.addon.isDownloading
    }

    var body: some View {
        VStack(spacing:0) {
            HStack(alignment:.center, spacing:12) {
                VStack(alignment:.leading, spacing:3) {
                    Text("設定").font(.system(size:24, weight:.bold)).foregroundStyle(ChikaTheme.text)
                    Text("マスタリングの初期値、Apollo アドオン、アプリデータを管理します。")
                        .font(.caption).foregroundStyle(ChikaTheme.secondary)
                }
                Spacer()
                Button("閉じる") { dismiss() }
                    .buttonStyle(.plain)
                    .font(.system(size:12.5, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                    .padding(.horizontal,14).frame(height:30)
                    .background(ChikaTheme.field, in:.rect(cornerRadius:8))
                    .overlay(RoundedRectangle(cornerRadius:8).stroke(ChikaTheme.borderStrong, lineWidth:1))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal,22).padding(.vertical,17)
            Divider().overlay(ChikaTheme.border)

            ScrollView {
                VStack(alignment:.leading, spacing:14) {
                    defaultsCard
                    apolloCard
                    dataCard
                }
                .padding(22)
            }
        }
        .frame(width:650, height:650)
        .background(ChikaTheme.canvas)
        .preferredColorScheme(.dark)
        .onChange(of:session.apollo) { _, _ in session.reset() }
        .confirmationDialog(
            "Apollo モデルを導入しますか？",
            isPresented:$confirmInstall,
            titleVisibility:.visible
        ) {
            Button("Hugging Face から導入を開始") { session.startApolloDownload() }
            Button("キャンセル", role:.cancel) {}
        } message: {
            Text("取得元: Hugging Face（audio-cpp/audio.cpp-gguf の固定リリース）\nモデル: apollo-orig.gguf\nサイズ: 66,398,592 バイト（約 63 MB）\n\nダウンロード後にサイズと SHA-256 を確認してから保存します。通信はこの操作をしたときだけ行います。")
        }
        .confirmationDialog(
            "Apollo アドオンを削除しますか？",
            isPresented:$confirmDelete,
            titleVisibility:.visible
        ) {
            Button("削除", role:.destructive) {
                guard !queue.busy else { return }
                session.deleteApolloAddon(queueBusy:queue.busy)
            }
            Button("キャンセル", role:.cancel) {}
        } message: {
            Text("ダウンロード済みの Apollo モデル（約 63 MB）を削除し、AI 帯域復元を OFF に戻します。あとで再ダウンロードできます。")
        }
        .sheet(isPresented:$showAppData) {
            AppDataManagerView(player:player, session:session, queue:queue, preview:preview)
        }
    }

    private var defaultsCard: some View {
        ChikaCard(padding:16) {
            HStack(alignment:.center, spacing:14) {
                VStack(alignment:.leading, spacing:5) {
                    HStack(spacing:7) {
                        Image(systemName:"arrow.counterclockwise.circle.fill")
                            .foregroundStyle(ChikaTheme.mint)
                        Text("マスタリング設定")
                            .font(.system(size:14, weight:.semibold))
                            .foregroundStyle(ChikaTheme.text)
                    }
                    Text(session.appliedSettingChips.joined(separator:" ・ "))
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                    Text("選曲・曲順・保存先・導入済みの Apollo モデルは維持します。")
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.tertiary)
                        .fixedSize(horizontal:false, vertical:true)
                }
                Spacer(minLength:10)
                SettingsButton(title:"初期設定に戻す", icon:"arrow.counterclockwise", prominent:false) {
                    session.restoreDefaults()
                }
                .disabled(resetLocked)
                .opacity(resetLocked ? 0.45 : 1)
            }
        }
    }

    private var apolloCard: some View {
        ChikaCard(padding:16, highlighted:session.addon.isInstalled) {
            VStack(alignment:.leading, spacing:12) {
                HStack(alignment:.center, spacing:9) {
                    Image(systemName:"waveform.badge.plus")
                        .font(.system(size:16, weight:.semibold))
                        .foregroundStyle(ChikaTheme.mint)
                    Text("AI 帯域復元（Apollo）")
                        .font(.system(size:15, weight:.semibold))
                        .foregroundStyle(ChikaTheme.text)
                    Spacer()
                    apolloStatusPill
                }

                Text("AI モデルで高域を補ってから、自動トゲ抜き・高域補正・音量調整へ進みます。モデルはアプリに同梱せず、導入を押したときだけ取得します。OFF は従来と同じ処理です。")
                    .font(.caption)
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)

                VStack(alignment:.leading, spacing:5) {
                    specRow(label:"モデルサイズ", value:"66,398,592 バイト（約 63 MB）")
                    HStack(alignment:.firstTextBaseline, spacing:6) {
                        Text("取得元").font(.system(size:11)).foregroundStyle(ChikaTheme.tertiary).frame(width:78, alignment:.leading)
                        Link("Hugging Face ・ audio-cpp/audio.cpp-gguf", destination:modelPageURL)
                            .font(.system(size:11.5, weight:.medium))
                            .foregroundStyle(ChikaTheme.mint)
                            .lineLimit(1)
                        Link("ライセンス", destination:licenseURL)
                            .font(.system(size:10.5))
                            .foregroundStyle(ChikaTheme.secondary)
                    }
                    specRow(label:"SHA-256", value:ApolloAddonSpec.apolloOrig.sha256)
                }
                .padding(11)
                .frame(maxWidth:.infinity, alignment:.leading)
                .background(Color(hex:0x0D151F), in:.rect(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).stroke(ChikaTheme.border.opacity(0.8), lineWidth:1))

                apolloPhaseContent
            }
        }
    }

    @ViewBuilder private var apolloStatusPill: some View {
        switch session.addon.phase {
        case .installed:
            statusPill("導入済み", tone:ChikaTheme.mint)
        case .downloading:
            statusPill("ダウンロード中", tone:ChikaTheme.mint)
        case .failed:
            statusPill("導入できませんでした", tone:ChikaTheme.warning)
        case .missing:
            statusPill("未導入", tone:ChikaTheme.secondary)
        }
    }

    private func statusPill(_ text:String, tone:Color) -> some View {
        Text(text)
            .font(.system(size:10.5, weight:.bold))
            .foregroundStyle(tone)
            .padding(.horizontal,9).frame(height:22)
            .background(tone.opacity(0.12), in:.capsule)
            .overlay(Capsule().stroke(tone.opacity(0.28), lineWidth:1))
    }

    private func specRow(label:String, value:String) -> some View {
        HStack(alignment:.firstTextBaseline, spacing:6) {
            Text(label)
                .font(.system(size:11))
                .foregroundStyle(ChikaTheme.tertiary)
                .frame(width:78, alignment:.leading)
            Text(value)
                .font(.system(size:11.5, weight:.medium))
                .foregroundStyle(ChikaTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
        }
    }

    @ViewBuilder private var apolloPhaseContent: some View {
        switch session.addon.phase {
        case .missing:
            HStack(alignment:.center, spacing:10) {
                Text("モデルはまだ入っていません。容量と取得元を確認してから導入できます。")
                    .font(.caption)
                    .foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
                Spacer(minLength:8)
                SettingsButton(title:"モデルを導入…", icon:"arrow.down.circle.fill", prominent:true) {
                    confirmInstall = true
                }
                .disabled(installLocked)
                .opacity(installLocked ? 0.45 : 1)
            }
        case .failed(let message):
            VStack(alignment:.leading, spacing:9) {
                ChikaNotice(text:"導入できませんでした: \(message)", tone:ChikaTheme.warning)
                HStack {
                    Spacer()
                    SettingsButton(title:"もう一度導入…", icon:"arrow.down.circle.fill", prominent:true) {
                        confirmInstall = true
                    }
                    .disabled(installLocked)
                    .opacity(installLocked ? 0.45 : 1)
                }
            }
        case .downloading(let progress):
            VStack(alignment:.leading, spacing:9) {
                HStack(spacing:9) {
                    ProgressView(value:progress)
                        .tint(ChikaTheme.mint)
                    Text(progress, format:.percent.precision(.fractionLength(0)))
                        .font(.system(size:12, weight:.semibold))
                        .foregroundStyle(ChikaTheme.mint)
                        .monospacedDigit()
                        .frame(width:42, alignment:.trailing)
                }
                HStack(spacing:10) {
                    Text("Hugging Face からダウンロード中… 約 63 MB")
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.secondary)
                    Spacer()
                    SettingsButton(title:"ダウンロードを中止", icon:"stop.fill", prominent:false, tone:ChikaTheme.warning) {
                        session.addon.cancelDownload()
                    }
                }
            }
        case .installed(let bytes):
            VStack(alignment:.leading, spacing:10) {
                Divider().overlay(ChikaTheme.border.opacity(0.75))
                HStack(spacing:10) {
                    HStack(spacing:9) {
                        Text("AI 帯域復元を有効にする")
                            .font(.system(size:12.5, weight:.medium))
                            .foregroundStyle(ChikaTheme.text)
                        Toggle("AI 帯域復元を有効にする", isOn:$session.apollo)
                            .labelsHidden()
                            .toggleStyle(ChikaSwitchToggleStyle())
                            .disabled(session.busy)
                            .accessibilityLabel("AI 帯域復元を有効にする")
                            .accessibilityValue(session.apollo ? "ON" : "OFF")
                    }
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount:bytes, countStyle:.file)) を保存済み")
                        .font(.system(size:11))
                        .foregroundStyle(ChikaTheme.secondary)
                }
                HStack(spacing:8) {
                    Text("取り込み中・書き出し中・アドオン削除中は削除できません。")
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.tertiary)
                    Spacer()
                    SettingsButton(title:"Finder に表示", icon:"folder", prominent:false) {
                        NSWorkspace.shared.activateFileViewerSelecting([session.addon.modelURL])
                    }
                    SettingsButton(title:"削除…", icon:"trash", prominent:false, tone:ChikaTheme.warning) {
                        confirmDelete = true
                    }
                    .disabled(session.busy || session.addon.isDownloading || queue.busy)
                    .opacity(session.busy || session.addon.isDownloading || queue.busy ? 0.45 : 1)
                }
            }
        }
    }

    private var dataCard: some View {
        ChikaCard(padding:16) {
            HStack(alignment:.center, spacing:14) {
                VStack(alignment:.leading, spacing:5) {
                    HStack(spacing:7) {
                        Image(systemName:"internaldrive")
                            .foregroundStyle(ChikaTheme.mint)
                        Text("アプリデータ")
                            .font(.system(size:14, weight:.semibold))
                            .foregroundStyle(ChikaTheme.text)
                    }
                    Text("試聴ライブラリや Apollo アドオンの容量を確認し、Finder に表示・削除できます。")
                        .font(.caption)
                        .foregroundStyle(ChikaTheme.secondary)
                        .fixedSize(horizontal:false, vertical:true)
                    Text("書き出した作品と元の音源は残ります。")
                        .font(.system(size:10.5))
                        .foregroundStyle(ChikaTheme.tertiary)
                }
                Spacer(minLength:10)
                SettingsButton(title:"容量を確認・管理…", icon:"externaldrive", prominent:false) {
                    showAppData = true
                }
            }
        }
    }
}

private struct SettingsButton: View {
    let title: String
    let icon: String
    let prominent: Bool
    var tone: Color = ChikaTheme.mint
    let action: () -> Void

    var body: some View {
        Button(action:action) {
            HStack(spacing:6) {
                Image(systemName:icon).font(.system(size:11, weight:.semibold))
                Text(title).font(.system(size:11.5, weight:.semibold))
            }
            .foregroundStyle(prominent ? ChikaTheme.mintInk : ChikaTheme.text)
            .padding(.horizontal,11)
            .frame(height:30)
            .background(prominent ? tone : ChikaTheme.field, in:.rect(cornerRadius:8))
            .overlay(
                RoundedRectangle(cornerRadius:8)
                    .stroke(prominent ? tone.opacity(0.4) : (tone == ChikaTheme.mint ? ChikaTheme.borderStrong : tone.opacity(0.48)), lineWidth:1)
            )
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
