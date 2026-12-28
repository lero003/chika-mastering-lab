import AppKit
import SwiftUI

private enum AppDataDeletion: String, Identifiable {
    case library, addon, stem, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .library: "試聴ライブラリを削除"
        case .addon: "Apollo アドオンを削除"
        case .stem: "2ステム補正アドオンを削除"
        case .all: "すべて削除"
        }
    }
    var message: String {
        switch self {
        case .library: "試聴用コピー、比較 WAV、解析情報を削除します。取り込んだ元の音源と、書き出した作品は残ります。"
        case .addon: "Apollo モデルを削除し、AI 帯域復元を OFF に戻します。"
        case .stem: "BS-RoFormer モデルを削除し、「歌と伴奏を分けて補正」を OFF に戻します。"
        case .all: "試聴ライブラリと追加アドオン（Apollo・BS-RoFormer）を削除します。元の音源と書き出した作品は残ります。"
        }
    }
}

@MainActor
struct AppDataManagerView: View {
    let player: Player
    @Bindable var session: ExportSession
    let queue: ImportQueue
    let preview: NoisePreview
    @Environment(\.dismiss) private var dismiss
    @State private var libraryBytes: Int64?
    @State private var addonBytes: Int64?
    @State private var stemAddonBytes: Int64?
    @State private var measuring = false
    @State private var pending: AppDataDeletion?
    @State private var status = ""

    private var busy: Bool {
        queue.busy || session.busy || session.addon.isDownloading
            || session.stemAddon.isDownloading || preview.busy || preview.hasRunningJobs
    }
    private var libraryURLs: [URL] {
        [player.root.appending(path:"Library"), player.root.appending(path:"analysis")]
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(alignment:.firstTextBaseline) {
                VStack(alignment:.leading,spacing:4) {
                    Text("アプリデータを管理").font(.title2.bold())
                    Text("アプリをゴミ箱へ入れる前に、この Mac に残るデータを確認・削除できます。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            dataRow(
                title:"試聴ライブラリ",
                detail:"試聴用コピー・比較 WAV・解析情報",
                bytes:libraryBytes,
                present:{ reveal(libraryURLs) },
                delete:{ pending = .library }
            )
            dataRow(
                title:"Apollo アドオン",
                detail:"AI 帯域復元モデル（\(format(session.addon.spec.byteCount))）",
                bytes:addonBytes,
                present:{ reveal([session.addon.folderURL]) },
                delete:{ pending = .addon }
            )
            dataRow(
                title:"2ステム補正アドオン",
                detail:"BS-RoFormer ep368 Q8_0 モデル（\(format(session.stemAddon.spec.byteCount))）",
                bytes:stemAddonBytes,
                present:{ reveal([session.stemAddon.folderURL]) },
                delete:{ pending = .stem }
            )
            Divider()
            HStack {
                if measuring { ProgressView().controlSize(.small); Text("容量を計算中…").foregroundStyle(.secondary) }
                else if !status.isEmpty { Text(status).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Button("すべて削除…", role:.destructive) { pending = .all }
                    .disabled(busy)
            }.font(.callout)
            Text("削除しても元の音源と書き出した作品は残ります。保存先にアプリのデータフォルダは指定できません。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true)
        }
        .padding(24)
        .frame(width:580)
        .frame(minHeight:390)
        .onAppear { refreshSizes() }
        .onChange(of:session.addon.isInstalled) { _, _ in refreshSizes() }
        .onChange(of:session.stemAddon.isInstalled) { _, _ in refreshSizes() }
        .confirmationDialog(
            "削除しますか？",
            isPresented:Binding(get:{pending != nil},set:{ if !$0 { pending=nil } }),
            titleVisibility:.visible,
            presenting:pending
        ) { kind in
            Button(kind.title,role:.destructive) {
                perform(kind)
                pending = nil
            }
            Button("キャンセル",role:.cancel) { pending = nil }
        } message: { kind in
            Text(kind.message)
        }
    }

    @ViewBuilder
    private func dataRow(
        title:String, detail:String, bytes:Int64?,
        present:@escaping () -> Void, delete:@escaping () -> Void
    ) -> some View {
        HStack(spacing:12) {
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment:.trailing,spacing:3) {
                Text(bytes.map(format) ?? "—").font(.callout.monospacedDigit())
                if bytes == 0 { Text("データなし").font(.caption2).foregroundStyle(.secondary) }
            }
            Button("Finder に表示",action:present).disabled(bytes == 0)
            Button("削除…",role:.destructive,action:delete).disabled(bytes == 0 || busy)
        }
        .padding(12)
        .background(.white.opacity(0.045),in:.rect(cornerRadius:10))
    }

    private func format(_ bytes:Int64) -> String {
        ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)
    }

    private func reveal(_ urls:[URL]) {
        let fm = FileManager.default
        if let url = urls.first(where:{fm.fileExists(atPath:$0.path)}) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            status = "表示するデータがありません。"
        }
    }

    private func refreshSizes() {
        let library = libraryURLs
        let addon = session.addon.folderURL
        let stemAddon = session.stemAddon.folderURL
        measuring = true
        Task {
            let measured = await Task.detached(priority:.utility) {
                (directoryTotal(of:library), directoryTotal(of:[addon]), directoryTotal(of:[stemAddon]))
            }.value
            libraryBytes = measured.0
            addonBytes = measured.1
            stemAddonBytes = measured.2
            measuring = false
        }
    }

    private func perform(_ kind:AppDataDeletion) {
        guard !busy else { return }
        if let protection = protectionMessage(for:kind) {
            status = protection
            return
        }
        do {
            switch kind {
            case .library:
                try deleteLibrary()
                status = "試聴ライブラリを削除しました。"
            case .addon:
                session.deleteApolloAddon()
                status = session.addon.isInstalled ? "アドオンを削除できませんでした。" : "Apollo アドオンを削除しました。"
            case .stem:
                session.deleteStemAddon()
                status = session.stemAddon.isInstalled ? "2ステム補正アドオンを削除できませんでした。" : "2ステム補正アドオンを削除しました。"
            case .all:
                try deleteLibrary()
                session.deleteApolloAddon()
                session.deleteStemAddon()
                let failed = session.addon.isInstalled || session.stemAddon.isInstalled
                status = failed
                    ? "試聴ライブラリは削除しましたが、追加アドオンの一部を削除できませんでした。"
                    : "試聴ライブラリと追加アドオンを削除しました。"
            }
        } catch {
            status = "削除できませんでした: \(error.localizedDescription)"
        }
        pruneEmptyDataFolders()
        refreshSizes()
    }

    private func protectionMessage(for kind:AppDataDeletion) -> String? {
        let libraryProtected = (kind == .library || kind == .all) &&
            libraryURLs.contains(where:AppDataSafety.containsExportedWorks)
        if libraryProtected {
            return "試聴ライブラリまたは analysis に書き出した作品が含まれるため、削除しません。作品を別の場所へ移してください。"
        }
        let addonProtected = (kind == .addon || kind == .all) &&
            AppDataSafety.containsExportedWorks(in:session.addon.folderURL)
        if addonProtected {
            return "Apollo フォルダに書き出した作品が含まれるため、削除しません。作品を別の場所へ移してください。"
        }
        let stemProtected = (kind == .stem || kind == .all) &&
            AppDataSafety.containsExportedWorks(in:session.stemAddon.folderURL)
        if stemProtected {
            return "2ステム補正フォルダに書き出した作品が含まれるため、削除しません。作品を別の場所へ移してください。"
        }
        return nil
    }

    private func pruneEmptyDataFolders() {
        let fm = FileManager.default
        let addons = session.addon.folderURL.deletingLastPathComponent()
        for url in [addons, player.root] {
            guard let items = try? fm.contentsOfDirectory(atPath: url.path), items.isEmpty else { continue }
            try? fm.removeItem(at: url)
        }
    }

    private func deleteLibrary() throws {
        let fm = FileManager.default
        if libraryURLs.contains(where:AppDataSafety.containsExportedWorks) {
            throw NSError(domain:"ChikaMasteringLab",code:1,userInfo:[
                NSLocalizedDescriptionKey:"書き出した作品が含まれるため、試聴ライブラリを削除できません。",
            ])
        }
        if player.playing { player.toggle() }
        preview.shutdown()
        player.clearLibrary()
        for url in libraryURLs where fm.fileExists(atPath:url.path) {
            try fm.removeItem(at:url)
        }
    }
}

private func directoryTotal(of urls:[URL]) -> Int64 {
    let fm = FileManager.default
    var total:Int64 = 0
    for root in urls where fm.fileExists(atPath:root.path) {
        guard let enumerator = fm.enumerator(at:root,includingPropertiesForKeys:[.fileSizeKey],options:[.skipsHiddenFiles]) else { continue }
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys:[.fileSizeKey])
            total += Int64(values?.fileSize ?? 0)
        }
    }
    return total
}
