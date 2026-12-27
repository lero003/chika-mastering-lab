import AppKit
import AVFoundation
import Observation

struct TrackMetadata {
    let duration: Double?
    let artwork: NSImage?
    let format: String
}

@MainActor @Observable final class TrackMetadataStore {
    var items: [URL: TrackMetadata] = [:]
    @ObservationIgnored private var tasks: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var fingerprints: [URL: FileFingerprint] = [:]
    @ObservationIgnored private var refreshTokens: [URL: Int] = [:]
    @ObservationIgnored private var generations: [URL: Int] = [:]
    @ObservationIgnored private var preloaded = Set<URL>()

    private struct FileFingerprint: Equatable {
        let size: Int?
        let modified: Date?
    }

    /// Loads metadata from the URL. A file swap (new size or modification
    /// date) or a new selection revision invalidates both duration and artwork.
    /// Repeated calls for an unchanged file reuse the cached value.
    func load(_ url: URL, refreshToken: Int = 0) async {
        let fingerprint = Self.fingerprint(url)
        if items[url] != nil {
            if preloaded.contains(url), fingerprint == nil { return }
            if fingerprints[url] == fingerprint, refreshTokens[url] == refreshToken { return }
        }
        let generation = (generations[url] ?? 0) + 1
        generations[url] = generation
        tasks[url]?.cancel()
        let task = Task { [weak self] in
            let value = await Self.read(url)
            let finished = Self.fingerprint(url)
            guard !Task.isCancelled, let self, generations[url] == generation else { return }
            items[url] = value
            if let finished {
                fingerprints[url] = finished
            } else {
                fingerprints.removeValue(forKey:url)
            }
            refreshTokens[url] = refreshToken
            preloaded.remove(url)
            tasks[url] = nil
        }
        tasks[url] = task
        await task.value
    }

    func insert(_ metadata: TrackMetadata, for url: URL) {
        generations[url, default:0] += 1
        tasks[url]?.cancel()
        tasks[url] = nil
        items[url] = metadata
        if let fingerprint = Self.fingerprint(url) {
            fingerprints[url] = fingerprint
        } else {
            fingerprints.removeValue(forKey:url)
        }
        refreshTokens[url] = 0
        preloaded.insert(url)
    }

    /// Drops cached metadata and artwork for files that are no longer in the
    /// visible queue, and cancels any in-flight reads for those files.
    func retain(_ urls: Set<URL>) {
        let known = Set(items.keys)
            .union(fingerprints.keys)
            .union(refreshTokens.keys)
            .union(tasks.keys)
            .union(preloaded)
        for url in known where !urls.contains(url) {
            tasks[url]?.cancel()
            tasks[url] = nil
            generations[url, default:0] += 1
            items.removeValue(forKey:url)
            fingerprints.removeValue(forKey:url)
            refreshTokens.removeValue(forKey:url)
            preloaded.remove(url)
        }
    }

    private static func fingerprint(_ url: URL) -> FileFingerprint? {
        guard let values = try? url.resourceValues(forKeys:[.fileSizeKey, .contentModificationDateKey]),
              values.fileSize != nil || values.contentModificationDate != nil else { return nil }
        return FileFingerprint(size:values.fileSize, modified:values.contentModificationDate)
    }

    private static func read(_ url: URL) async -> TrackMetadata {
        let asset = AVURLAsset(url:url)
        var duration: Double?
        if let time = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(time)
            if seconds.isFinite, seconds > 0 { duration = seconds }
        }
        var artwork: NSImage?
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard item.commonKey == .commonKeyArtwork,
                      let data = try? await item.load(.dataValue),
                      let image = NSImage(data:data) else { continue }
                artwork = image
                break
            }
        }
        return TrackMetadata(duration:duration, artwork:artwork, format:formatLabel(url))
    }

    static func formatLabel(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m4a": "M4A"
        case "aif", "aiff", "aifc": "AIFF"
        case "wave": "WAV"
        default: url.pathExtension.uppercased()
        }
    }
}
