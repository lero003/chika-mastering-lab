import AppKit

@MainActor
final class AppLifecycle: NSObject, NSApplicationDelegate {
    weak var queue: ImportQueue?
    weak var session: ExportSession?
    weak var preview: NoisePreview?

    func attach(queue: ImportQueue, session: ExportSession, preview: NoisePreview? = nil) {
        self.queue = queue
        self.session = session
        self.preview = preview
    }

    private var activeWork: Bool {
        queue?.busy == true || session?.busy == true || session?.addon.isDownloading == true ||
            session?.stemAddon.isDownloading == true ||
            preview?.hasRunningJobs == true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard activeWork else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "処理中です"
        alert.informativeText = "ダウンロード、音声処理、または試聴の解析を中止して終了しますか？ 実行中の一時ファイルは削除されます。"
        alert.addButton(withTitle: "終了する")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

        queue?.cancel()
        session?.stop()
        session?.addon.cancelDownload()
        session?.stemAddon.cancelDownload()
        preview?.shutdown()
        Task { @MainActor in
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while activeWork, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        preview?.shutdown()
    }
}
