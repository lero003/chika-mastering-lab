import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var queue: ImportQueue?
    weak var session: ExportSession?

    func attach(queue: ImportQueue, session: ExportSession) {
        self.queue = queue
        self.session = session
    }

    private var activeWork: Bool {
        queue?.busy == true || session?.busy == true || session?.addon.isDownloading == true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard activeWork else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "処理中です"
        alert.informativeText = "ダウンロードまたは音声処理を中止して終了しますか？ 実行中の一時ファイルは削除されます。"
        alert.addButton(withTitle: "終了する")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

        queue?.cancel()
        session?.stop()
        session?.addon.cancelDownload()
        Task { @MainActor in
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while activeWork, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
