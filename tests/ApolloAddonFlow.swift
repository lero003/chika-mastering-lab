import Foundation

@main struct ApolloAddonFlow {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 6, "usage: check-apollo-addon root url bytes sha mode")
        let root = URL(filePath: args[1], directoryHint: .isDirectory)
        guard let url = URL(string: args[2]), let bytes = Int64(args[3]) else {
            fatalError("invalid URL or byte count")
        }
        let spec = ApolloAddonSpec(downloadURL: url, byteCount: bytes, sha256: args[4])
        let mode = args[5]
        let addon = ApolloAddon(root: root, spec: spec)
        precondition(!addon.isInstalled)

        switch mode {
        case "idle":
            try await Task.sleep(for: .milliseconds(250))
            precondition(!addon.isInstalled && !addon.isDownloading)
            print("PASS addon init performs no download")

        case "install":
            let sawProgress = try await wait(addon) {
                addon.beginInstall()
            }
            precondition(addon.isInstalled, "\(addon.phase)")
            precondition(sawProgress, "download progress was never reported")
            precondition(FileManager.default.fileExists(atPath: addon.modelURL.path))
            print("PASS download progress, SHA-256 verification and install")

        case "mismatch":
            _ = try await wait(addon) { addon.beginInstall() }
            guard case .failed(let message) = addon.phase else {
                preconditionFailure("hash mismatch should fail: \(addon.phase)")
            }
            precondition(message.contains("SHA-256"), message)
            precondition(!addon.isInstalled)
            print("PASS hash mismatch rejected")

        case "fallback":
            let sawProgress = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled, "\(addon.phase)")
            precondition(sawProgress, "progress was stuck when Content-Length was absent")
            print("PASS progress falls back to the expected size without Content-Length")

        case "cancel":
            addon.beginInstall()
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while !addon.isDownloading && addon.errorMessage == nil && !addon.isInstalled {
                precondition(ContinuousClock.now < deadline, "download did not start")
                try await Task.sleep(for: .milliseconds(3))
            }
            while addon.isDownloading && addon.downloadProgress < 0.02 {
                precondition(ContinuousClock.now < deadline, "download did not start")
                try await Task.sleep(for: .milliseconds(3))
            }
            precondition(addon.isDownloading, "download finished before cancellation")
            addon.cancelDownload()
            while addon.isDownloading {
                precondition(ContinuousClock.now < deadline, "cancel did not finish")
                try await Task.sleep(for: .milliseconds(3))
            }
            precondition(!addon.isInstalled && !addon.isDownloading, "\(addon.phase)")
            precondition(!FileManager.default.fileExists(atPath: addon.modelURL.path))
            print("PASS cancellation")

        case "delete":
            _ = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled)
            addon.delete()
            precondition(!addon.isInstalled && !FileManager.default.fileExists(atPath: addon.folderURL.path))
            precondition(!FileManager.default.fileExists(atPath: addon.folderURL.deletingLastPathComponent().path))
            precondition(ApolloAddon(root: root, spec: spec).phase == .missing)
            print("PASS delete returns to missing state")

        default:
            preconditionFailure("unknown mode: \(mode)")
        }
    }

    @MainActor private static func wait(
        _ addon: ApolloAddon, start: () -> Void
    ) async throws -> Bool {
        start()
        var sawProgress = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !addon.isInstalled && addon.errorMessage == nil {
            precondition(ContinuousClock.now < deadline, "download timed out")
            if addon.isDownloading {
                if addon.downloadProgress > 0 { sawProgress = true }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        return sawProgress
    }
}
