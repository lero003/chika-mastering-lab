import AppKit
import Foundation

@main struct MetadataFlow {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        precondition(args.count == 3, "usage: check-metadata live-file replacement-file")
        let live = URL(filePath:args[1])
        let replacement = URL(filePath:args[2])
        let fm = FileManager.default
        let store = TrackMetadataStore()

        await store.load(live, refreshToken:1)
        guard let first = store.items[live], let firstArtwork = first.artwork,
              let firstDuration = first.duration, let firstImage = firstArtwork.tiffRepresentation else {
            preconditionFailure("first metadata load did not return duration and artwork")
        }
        precondition(abs(firstDuration - 5) < 0.2, "expected 5 s first track, got \(firstDuration)")

        await store.load(live, refreshToken:1)
        precondition(store.items[live]?.artwork === firstArtwork, "unchanged file should use the cached artwork")

        let staged = live.deletingLastPathComponent().appending(path:"replacement-\(UUID().uuidString).tmp")
        try fm.copyItem(at:replacement, to:staged)
        _ = try fm.replaceItemAt(live, withItemAt:staged)

        // Same refresh token: a changed size or modification date must still
        // invalidate the cached duration and artwork.
        await store.load(live, refreshToken:1)
        guard let second = store.items[live], let secondArtwork = second.artwork,
              let secondDuration = second.duration, let secondImage = secondArtwork.tiffRepresentation else {
            preconditionFailure("replacement metadata load did not return duration and artwork")
        }
        precondition(abs(secondDuration - 31) < 0.5, "expected 31 s replacement track, got \(secondDuration)")
        precondition(secondImage != firstImage, "replacement artwork was served from the stale cache")

        // A reload bumps the refresh token, forcing a fresh read even when the
        // on-disk fingerprint happens to be unchanged.
        await store.load(live, refreshToken:2)
        guard let third = store.items[live], let thirdDuration = third.duration else {
            preconditionFailure("explicit reload lost the cached metadata")
        }
        precondition(abs(thirdDuration - 31) < 0.5 && third.artwork != nil)

        let retired = live.deletingLastPathComponent().appending(path:"retired-album.m4a")
        store.insert(
            TrackMetadata(duration:123, artwork:NSImage(size:NSSize(width:4, height:4)), format:"M4A"),
            for:retired
        )
        precondition(store.items[retired] != nil)
        store.retain(Set([live]))
        precondition(store.items[live] != nil && store.items[retired] == nil,
            "artwork for a file outside the queue must be released")
        store.retain([])
        precondition(store.items.isEmpty)
        print("PASS metadata cache refreshes on replacement/reload and releases artwork outside the queue")
    }
}
