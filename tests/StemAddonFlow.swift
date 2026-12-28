import Foundation

@main struct StemAddonFlow {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 6, "usage: check-stem-addon root url bytes sha mode")
        let root = URL(filePath: args[1], directoryHint: .isDirectory)
        guard let url = URL(string: args[2]), let bytes = Int64(args[3]) else {
            fatalError("invalid URL or byte count")
        }
        let spec = StemAddonSpec(downloadURL: url, byteCount: bytes, sha256: args[4])
        let mode = args[5]
        let addon = StemAddon(root: root, spec: spec)
        precondition(!addon.isInstalled)

        switch mode {
        case "verify-ok":
            precondition(addon.isVerifying, "verification should be pending before it starts")
            await addon.waitForVerification()
            precondition(addon.isInstalled, "\(addon.phase)")
            print("PASS startup SHA-256 verification completes off the main actor")

        case "verify-corrupt":
            precondition(addon.isVerifying, "verification should be pending before it starts")
            await addon.waitForVerification()
            guard case .failed(let message) = addon.phase else {
                preconditionFailure("corrupt file should fail asynchronously: \(addon.phase)")
            }
            precondition(message.contains("SHA-256"), message)
            precondition(!addon.isInstalled)
            print("PASS asynchronous startup verification rejects a corrupt model")

        case "verify-delete":
            precondition(addon.isVerifying, "verification should be pending before it starts")
            addon.delete()
            precondition(addon.phase == .missing && !addon.isInstalled)
            try await Task.sleep(for: .milliseconds(750))
            precondition(addon.phase == .missing && !addon.isInstalled,
                         "deleted verification result must not reappear: \(addon.phase)")
            print("PASS deleting the model discards pending verification")

        case "verify-reinstall":
            precondition(addon.isVerifying, "verification should be pending before it starts")
            addon.delete()
            precondition(addon.phase == .missing)
            let sawProgress = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled && sawProgress, "\(addon.phase)")
            // Give the cancelled verification time to finish if it ignored
            // cancellation; its stale result must not replace the install.
            try await Task.sleep(for: .milliseconds(800))
            precondition(addon.isInstalled, "stale verification replaced install: \(addon.phase)")
            print("PASS reinstall wins over an in-flight verification result")

        case "idle":
            try await Task.sleep(for: .milliseconds(250))
            precondition(!addon.isInstalled && !addon.isDownloading)
            print("PASS stem addon init performs no download")

        case "install":
            let sawProgress = try await wait(addon) {
                addon.beginInstall()
            }
            precondition(addon.isInstalled, "\(addon.phase)")
            precondition(sawProgress, "download progress was never reported")
            precondition(FileManager.default.fileExists(atPath: addon.modelURL.path))
            print("PASS stem download, size/SHA-256 verification and atomic install")

        case "mismatch":
            _ = try await wait(addon) { addon.beginInstall() }
            guard case .failed(let message) = addon.phase else {
                preconditionFailure("hash mismatch should fail: \(addon.phase)")
            }
            precondition(message.contains("SHA-256"), message)
            precondition(!addon.isInstalled)
            print("PASS stem hash mismatch rejected")

        case "fallback":
            let sawProgress = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled, "\(addon.phase)")
            precondition(sawProgress, "progress was stuck when Content-Length was absent")
            print("PASS stem progress falls back to the expected size without Content-Length")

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
            print("PASS stem cancellation")

        case "delete":
            _ = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled)
            addon.delete()
            precondition(!addon.isInstalled && !FileManager.default.fileExists(atPath: addon.folderURL.path))
            precondition(!FileManager.default.fileExists(atPath: addon.folderURL.deletingLastPathComponent().path))
            precondition(StemAddon(root: root, spec: spec).phase == .missing)
            print("PASS stem delete returns to missing state")

        case "corrupt":
            _ = try await wait(addon) { addon.beginInstall() }
            precondition(addon.isInstalled)
            var bytes = try Data(contentsOf: addon.modelURL)
            bytes[0] = bytes[0] &+ 0x80
            try bytes.write(to: addon.modelURL)
            try await Task.sleep(for: .milliseconds(20))
            let reopened = StemAddon(root: root, spec: spec)
            await reopened.waitForVerification()
            guard case .failed(let message) = reopened.phase else {
                preconditionFailure("corruption should be detected: \(reopened.phase)")
            }
            precondition(message.contains("SHA-256"), message)
            precondition(!reopened.isInstalled)
            print("PASS stem corruption detected by SHA-256 verification")

        default:
            preconditionFailure("unknown mode: \(mode)")
        }
    }

    @MainActor private static func wait(
        _ addon: StemAddon, start: () -> Void
    ) async throws -> Bool {
        start()
        var sawProgress = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !addon.isInstalled && addon.errorMessage == nil {
            precondition(ContinuousClock.now < deadline, "download timed out")
            if addon.isDownloading, addon.downloadProgress > 0 { sawProgress = true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return sawProgress
    }
}
