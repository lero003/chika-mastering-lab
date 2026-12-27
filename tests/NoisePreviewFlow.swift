import Foundation
import AVFoundation

@main struct NoisePreviewCheck {
    @MainActor static func main() async throws {
        let arguments = CommandLine.arguments
        precondition(arguments.count >= 3, "usage: check-noise-preview <ChikaEngine> <fixtures-dir>")
        let engine = URL(filePath: arguments[1]).standardizedFileURL
        let fixtures = URL(fileURLWithPath: arguments[2], isDirectory: true)
        checkMixer()

        let long = fixtures.appending(path: "1.wav")
        let long2 = fixtures.appending(path: "2.wav")
        let short = fixtures.appending(path: "apollo5.wav")
        let silence = fixtures.appending(path: "silence.wav")
        let broken = fixtures.appending(path: "broken.mp3")
        let durationAAC = fixtures.appending(path: "duration-aac.aac")
        let durationVBR = fixtures.appending(path: "duration-vbr.mp3")
        let edge441 = fixtures.appending(path: "edge441.wav")
        let fm = FileManager.default
        let temp = fm.temporaryDirectory
        let leftoverCount = { ((try? fm.contentsOfDirectory(atPath: temp.path)) ?? []).filter { $0.hasPrefix(NoisePreviewJob.prefix) }.count }
        let beforeLeftovers = leftoverCount()
        let preview = NoisePreview(engine: engine)

        preview.openLocalFile(long)
        try await waitIdle(preview, "initial long track")
        try await waitForWave(preview, "local waveform")
        precondition((preview.source?.wave?.count ?? 0) > 1, "local file should get an overview waveform")
        precondition(preview.canMoveInterval)
        precondition(preview.source?.title == "1", "source title")
        guard let first = preview.result else { preconditionFailure("no initial result") }
        precondition(first.info.intervalFrames == 576_000 && first.startFrame == 456_000, "initial interval")
        precondition(first.info.autoChoice == .off && first.info.appliedChoice == .off, "fixture should auto-off")
        precondition(preview.selectedVersion == 0 && !preview.playing && preview.mode == .auto, "initial stopped A")

        let report = first.info.elapsed
        preview.selectVersion(1)
        precondition(preview.selectedVersion == 1 && !preview.busy && !preview.hasRunningJobs)
        try await Task.sleep(for: .milliseconds(60))
        precondition(preview.result?.info.elapsed == report, "A/B switch must not re-render")
        preview.selectVersion(0)
        precondition(preview.selectedVersion == 0)

        // A new interval is invalidated on drag, rendered only on commit, and a
        // scrub within the same clamped interval does not re-render.
        preview.scrub(toFrame: 0)
        precondition(preview.result == nil && preview.scrubbing && !preview.busy, "scrub should invalidate")
        preview.scrub(toFrame: 2 * 48_000)
        precondition(preview.result == nil && preview.scrubbing && !preview.busy, "drag must not render")
        preview.commitScrub()
        try await waitIdle(preview, "first interval")
        guard let atStart = preview.result else { preconditionFailure("no result after scrub") }
        precondition(atStart.startFrame == 0 && atStart.info.intervalFrames == 576_000)
        let beforeSame = atStart.info.elapsed
        preview.scrub(toFrame: 5 * 48_000)
        precondition(preview.result != nil && !preview.scrubbing, "same clamped interval keeps result")
        preview.commitScrub()
        precondition(preview.result?.info.elapsed == beforeSame && !preview.busy, "same interval must not re-render")
        print("PASS initial A, A/B switch without rerender, drag/commit and same-interval skip")

        preview.selectVersion(1)
        precondition(preview.selectedVersion == 1)
        preview.setMode(.weak)
        precondition(preview.busy, "manual weak should start rendering")
        try await waitIdle(preview, "manual weak")
        precondition(preview.result?.info.mode == .weak)
        precondition(preview.result?.info.autoChoice == .off && preview.result?.info.appliedChoice == .weak)
        precondition(preview.selectedVersion == 1 && !preview.playing, "selection is preserved and stays stopped")
        preview.setMode(.auto)
        try await waitIdle(preview, "back to auto")
        precondition(preview.result?.info.mode == .auto && preview.result?.info.appliedChoice == .off)
        precondition(preview.selectedVersion == 1 && !preview.playing, "selection is preserved on the same interval")
        preview.selectVersion(0)
        print("PASS mode auto -> manual weak -> auto, preserving selection without autoplay")

        preview.openLocalFile(short)
        try await waitIdle(preview, "short track")
        precondition(preview.source?.title == "apollo5" && preview.result?.startFrame == 0)
        precondition(preview.result?.info.intervalFrames == 240_000, "short track plays full length")
        precondition(preview.mode == .auto, "new track resets manual mode")
        precondition(!preview.canMoveInterval, "short track is the whole interval")

        preview.openLocalFile(long)
        try await waitForSource(preview, "1")
        precondition(preview.busy, "long render should be in flight")
        preview.openLocalFile(short)
        try await waitIdle(preview, "stale result replacement")
        precondition(preview.source?.title == "apollo5" && preview.result?.info.intervalFrames == 240_000,
                     "old async result must not replace the new track")
        precondition(!preview.hasRunningJobs)
        print("PASS short track, track change resets mode, stale async result discarded")

        for (file, label) in [(durationAAC, "AAC"), (durationVBR, "VBR MP3")] {
            preview.openLocalFile(file)
            try await waitIdle(preview, "\(label) duration")
            guard let source = preview.source, let result = preview.result else {
                preconditionFailure("\(label) should open at its decoded duration: \(preview.errorMessage ?? "")")
            }
            precondition(abs(source.duration - 33.024) < 0.05, "\(label) duration \(source.duration)")
            precondition(abs(source.frames - 1_585_152) <= 2, "\(label) frames \(source.frames)")
            precondition(result.interval.end <= source.frames)
            preview.scrub(toFrame: source.frames)
            preview.commitScrub()
            try await waitIdle(preview, "\(label) right edge")
            precondition(preview.errorMessage == nil && preview.result?.interval.end == source.frames,
                         "\(label) right edge: \(preview.errorMessage ?? "")")
            print("PASS actual decoded duration and right edge for \(label)")
        }

        preview.openLocalFile(edge441)
        try await waitIdle(preview, "44.1 kHz right edge")
        guard let edgeFrames = preview.source?.frames else { preconditionFailure("edge fixture did not open") }
        preview.scrub(toFrame: edgeFrames)
        preview.commitScrub()
        try await waitIdle(preview, "44.1 kHz exact right edge")
        precondition(preview.errorMessage == nil && preview.result?.interval.end == edgeFrames,
                     "exact right edge: \(preview.errorMessage ?? "")")
        preview.scrub(toFrame: edgeFrames - 7 * 48_000)
        preview.commitScrub()
        try await waitIdle(preview, "44.1 kHz near right edge")
        preview.nudge(by: 5)
        try await waitIdle(preview, "44.1 kHz 5-second nudge")
        precondition(preview.errorMessage == nil && preview.result?.interval.end == edgeFrames,
                     "5-second nudge at right edge: \(preview.errorMessage ?? "")")
        print("PASS 44.1 kHz waveform right edge and 5-second nudge")

        preview.openLocalFile(long)
        try await waitForSource(preview, "1")
        precondition(preview.busy)
        preview.cancel()
        try await waitIdle(preview, "cancel")
        precondition(preview.result == nil && preview.errorMessage == nil && preview.unanalyzable == nil)
        precondition(preview.phase == "中止しました", "cancel status \(preview.phase)")
        preview.retry()
        try await waitIdle(preview, "retry after cancel")
        precondition(preview.result != nil && preview.phase.isEmpty)

        preview.openLocalFile(short)
        preview.cancel()
        try await waitIdle(preview, "cancel during inspect")
        precondition(preview.source == nil && preview.result == nil && preview.phase == "中止しました")
        print("PASS cancel during render and inspect, cleanup, retry")

        try await checkPlaybackIntervals(preview, file: long, label: "31s", specs: [
            (6.0, 0.0, 576_000), (15.5, 9.5, 576_000), (25.0, 19.0, 576_000),
        ])
        let long205 = fixtures.appending(path: "long205.wav")
        if fm.fileExists(atPath: long205.path) {
            try await checkPlaybackIntervals(preview, file: long205, label: "205s", specs: [
                (198.0, 192.0, 576_000),
            ])
        } else {
            print("SKIP 3:12–3:24 playback (long205.wav is not generated)")
        }

        preview.useLibrarySong(Song(sha: "x", album: "a", title: "t", path: "missing", cover: "",
                                    sourceInfo: nil, added: nil, track: 1, frames: 48_000, duration: 1,
                                    lufs: 0, tp: 0, lra: 0, wave: [], cues: [], outputs: [], deHarsh: nil,
                                    comparison: nil, apollo: nil), root: fixtures)
        precondition(preview.errorMessage != nil && preview.source == nil)

        let catalog = try JSONDecoder().decode([Song].self, from: Data(contentsOf: fixtures.appending(path: "library.json")))
        guard let librarySong = catalog.first else { preconditionFailure("fixture library is empty") }
        let libraryFolder = fixtures.appending(path: "Library").appending(path: librarySong.id)
        let libraryAudioURL = fixtures.appending(path: librarySong.path)
        let libraryRecordURL = libraryFolder.appending(path: "song.json")
        let originalAudio = try Data(contentsOf: libraryAudioURL)
        let originalRecord = try Data(contentsOf: libraryRecordURL)
        preview.openLocalFile(long)
        try await waitIdle(preview, "before library selection")
        preview.useLibrarySong(librarySong, root: fixtures)
        try await waitIdle(preview, "library A as read-only source")
        precondition(preview.source?.libraryKey == librarySong.id && preview.source?.isLibrary == true)
        precondition(preview.result?.info.intervalFrames == 576_000)
        let afterAudio = try Data(contentsOf: libraryAudioURL)
        let afterRecord = try Data(contentsOf: libraryRecordURL)
        precondition(afterAudio == originalAudio && afterRecord == originalRecord)
        precondition(preview.result?.info.autoChoice != nil)
        print("PASS existing library A is used read-only without changing A.m4a or song.json")

        preview.openLocalFile(silence)
        try await waitIdle(preview, "silence")
        precondition(preview.unanalyzable != nil && preview.unanalyzableForcedOff, "silence is unanalyzable")
        precondition(preview.result == nil && preview.errorMessage == nil && preview.mode == .auto)
        precondition(!preview.canMoveInterval, "12 s silence is the whole track")
        preview.setMode(.weak)
        precondition(preview.mode == .auto, "manual weak must stay blocked for invalid audio")
        print("PASS missing library copy and unanalyzable state blocks manual weak")

        preview.openLocalFile(broken)
        try await waitIdle(preview, "broken file")
        precondition(preview.errorMessage != nil && preview.unanalyzable == nil && preview.result == nil && preview.source == nil)
        print("PASS broken file is a separate error")

        preview.openLocalFile(long)
        try await waitForSource(preview, "1")
        preview.shutdown()
        try await waitIdle(preview, "shutdown")
        precondition(preview.source == nil && preview.result == nil && !preview.hasRunningJobs)
        precondition(leftoverCount() == beforeLeftovers, "temporary preview folders were left behind")
        print("PASS shutdown cleanup, no temporary leftovers")
        _ = long2
        print("ALL SWIFT NOISE PREVIEW CHECKS PASSED")
    }

    @MainActor static func checkPlaybackIntervals(
        _ preview: NoisePreview, file: URL, label: String,
        specs: [(center: Double, start: Double, frames: Int)]
    ) async throws {
        preview.ignoresEngineRunningForTesting = true
        defer { preview.ignoresEngineRunningForTesting = false }
        let chunk = 4_800
        for spec in specs {
            preview.openLocalFile(file)
            try await waitIdle(preview, "timing open \(label)")
            preview.scrub(toFrame: Int((spec.center * 48_000).rounded()))
            preview.commitScrub()
            try await waitIdle(preview, "timing render \(label) center \(spec.center)")
            guard let result = preview.result, let audio = preview.audioForTesting else {
                preconditionFailure("timing fixture did not render")
            }
            precondition(abs(result.startSeconds - spec.start) < 1e-9, "interval start \(result.startSeconds) != \(spec.start)")
            precondition(result.interval.start == Int((spec.start * 48_000).rounded()))
            precondition(result.info.intervalFrames == spec.frames, "interval frames")
            precondition(preview.selectedVersion == 0 && !preview.playing, "playback starts stopped on A")

            mixVolume(audio.mix, 1)
            preview.playing = true
            mixPlay(audio.mix, 1)
            let buffer = AVAudioPCMBuffer(pcmFormat: audio.buffers[0].format, frameCapacity: AVAudioFrameCount(chunk))!
            var previous = mixPosition(audio.mix)
            var wraps = 0
            var rendered = 0
            var switched = false
            let total = spec.frames * 2 + spec.frames / 2
            while rendered < total {
                let n = min(chunk, total - rendered)
                buffer.frameLength = AVAudioFrameCount(n)
                precondition(mixRender(audio.mix, UInt32(n), buffer.mutableAudioBufferList) == 0)
                preview.update()
                let position = mixPosition(audio.mix)
                if position < previous { wraps += 1 }
                previous = position
                precondition(preview.playing, "playback stopped before two loops: \(label) \(spec.start)")
                precondition(position >= 0 && position <= spec.frames, "mixer position outside interval: \(position)")
                let expected = spec.start + Double(position) / 48_000
                precondition(abs(preview.time - expected) < 1e-9, "displayed time \(preview.time) != \(expected)")
                precondition(preview.time >= spec.start - 1e-9 &&
                             preview.time <= spec.start + Double(spec.frames) / 48_000 + 1e-9,
                             "displayed time outside the selected interval: \(preview.time)")
                if !switched, rendered >= spec.frames / 2 {
                    preview.selectVersion(1)
                    switched = true
                    precondition(preview.selectedVersion == 1)
                }
                rendered += n
            }
            precondition(wraps >= 2, "expected at least two wraps, got \(wraps)")
            precondition(preview.selectedVersion == 1, "A/B switch while playing")

            // Stop mid-interval, let the fade finish, then resume from the
            // retained position without resetting the displayed time.
            preview.playing = false
            mixPlay(audio.mix, 0)
            for _ in 0..<2 {
                buffer.frameLength = AVAudioFrameCount(chunk)
                precondition(mixRender(audio.mix, UInt32(chunk), buffer.mutableAudioBufferList) == 0)
            }
            let pausedPosition = mixPosition(audio.mix)
            let pausedTime = preview.time
            precondition(pausedTime >= spec.start - 1e-9 &&
                         pausedTime <= spec.start + Double(spec.frames) / 48_000 + 1e-9)
            preview.playing = true
            mixPlay(audio.mix, 1)
            buffer.frameLength = AVAudioFrameCount(chunk)
            precondition(mixRender(audio.mix, UInt32(chunk), buffer.mutableAudioBufferList) == 0)
            preview.update()
            precondition(preview.playing && mixPosition(audio.mix) != pausedPosition, "resume did not advance")
            precondition(preview.time >= spec.start - 1e-9 &&
                         preview.time <= spec.start + Double(spec.frames) / 48_000 + 1e-9)

            // Rewind while playing goes to the interval start (not track 0).
            preview.rewind()
            precondition(abs(preview.time - spec.start) < 1e-9, "rewind time \(preview.time)")
            buffer.frameLength = AVAudioFrameCount(chunk)
            precondition(mixRender(audio.mix, UInt32(chunk), buffer.mutableAudioBufferList) == 0)
            preview.update()
            precondition(preview.playing && abs(preview.time - (spec.start + 0.1)) < 1e-9)
            precondition(mixPosition(audio.mix) == chunk, "rewind mixer position \(mixPosition(audio.mix))")

            preview.playing = false
            mixPlay(audio.mix, 0)
            print(String(format: "PASS actual-result playback %@ %.1f–%.1f s: %d wraps, A/B switch, pause/resume, rewind",
                         label, spec.start, spec.start + Double(spec.frames) / 48_000, wraps))
        }
    }

    @MainActor static func waitForWave(_ preview: NoisePreview, _ label: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while preview.waveLoading {
            precondition(ContinuousClock.now < deadline, "waveform timeout: \(label)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor static func waitIdle(_ preview: NoisePreview, _ label: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while preview.busy || preview.hasRunningJobs {
            precondition(ContinuousClock.now < deadline, "timeout: \(label) phase=\(preview.phase) error=\(preview.errorMessage ?? "")")
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor static func waitForSource(_ preview: NoisePreview, _ title: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while preview.source?.title != title {
            precondition(ContinuousClock.now < deadline, "source timeout: \(preview.phase) \(preview.errorMessage ?? "")")
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    static func checkMixer() {
        let n = 48_000
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        func pointers() -> [UnsafeMutablePointer<Float>] {
            let values: [Float] = [0.5, 0.25, -0.5, -0.25]
            return values.map { value in
                let p = UnsafeMutablePointer<Float>.allocate(capacity: n)
                p.initialize(repeating: value, count: n)
                return p
            }
        }
        func make() -> (OpaquePointer, [UnsafeMutablePointer<Float>]) {
            let p = pointers()
            guard let m = mixCreate(Int32(n)) else { fatalError("mixCreate") }
            mixSetTrack(m, 0, p[0], p[1], 1)
            mixSetTrack(m, 1, p[2], p[3], 1)
            mixVolume(m, 1)
            return (m, p)
        }
        func render(_ m: OpaquePointer, _ frames: Int, _ buffer: AVAudioPCMBuffer) {
            buffer.frameLength = AVAudioFrameCount(frames)
            precondition(mixRender(m, UInt32(frames), buffer.mutableAudioBufferList) == 0)
        }
        func free(_ m: OpaquePointer, _ p: [UnsafeMutablePointer<Float>]) {
            mixFree(m)
            p.forEach { $0.deallocate() }
        }

        // B selected while stopped, then played immediately: no positive A leak.
        do {
            let (m, p) = make()
            defer { free(m, p) }
            mixLoop(m, 0, Int32(n))
            mixSeek(m, 0)
            mixSelect(m, 1)
            mixPlay(m, 1)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
            render(m, 512, buffer)
            let l = buffer.floatChannelData![0], r = buffer.floatChannelData![1]
            for i in 0..<512 {
                precondition(l[i] <= 1e-6 && r[i] <= 1e-6, "A leaked while starting on B at frame \(i): \(l[i]), \(r[i])")
            }
            precondition(abs(l[511] + 0.5) < 1e-4 && abs(r[511] + 0.25) < 1e-4)
            print("PASS mixer: stopped B -> play has no A leak and reaches B level")
        }

        // Smooth A -> B crossfade while playing, with an offline waveform trace.
        do {
            let (m, p) = make()
            defer { free(m, p) }
            mixLoop(m, 0, Int32(n))
            mixSeek(m, 0)
            mixPlay(m, 1)
            let pre = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            render(m, 4096, pre)
            precondition(abs(pre.floatChannelData![0][4095] - 0.5) < 1e-4)
            mixSelect(m, 1)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            render(m, 4096, buffer)
            let l = buffer.floatChannelData![0], r = buffer.floatChannelData![1]
            precondition(l[0] > 0.48 && l[4095] < -0.499)
            var maxAbs = 0.0, maxDelta = 0.0
            for i in 0..<4096 {
                maxAbs = max(maxAbs, abs(Double(l[i])), abs(Double(r[i])))
                if i > 0 {
                    maxDelta = max(maxDelta, abs(Double(l[i]) - Double(l[i - 1])), abs(Double(r[i]) - Double(r[i - 1])))
                }
            }
            precondition(maxAbs <= 0.500001 && maxDelta <= 0.0081, "crossfade bounded \(maxAbs) \(maxDelta)")
            var csv = "segment,index,left,right\n"
            for i in 4076..<4096 {
                csv += String(format: "before,%d,%.9f,%.9f\n", i, pre.floatChannelData![0][i], pre.floatChannelData![1][i])
            }
            for i in 0..<512 {
                csv += String(format: "switch,%d,%.9f,%.9f\n", i, l[i], r[i])
            }
            let out = URL(filePath: ".build/noise-preview/mixer-switch.csv")
            try? FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try! csv.write(to: out, atomically: true, encoding: .utf8)
            print("PASS mixer: A/B switch waveform maxDelta=\(maxDelta) maxAbs=\(maxAbs)")
        }

        // Loop wrap, seek, and twenty rapid A/B switches while playing.
        do {
            let (m, p) = make()
            defer { free(m, p) }
            mixLoop(m, 1000, 3000)
            mixSeek(m, 2990)
            mixPlay(m, 1)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
            render(m, 32, buffer)
            precondition(mixPosition(m) == 1022, "loop wrap position \(mixPosition(m))")
            precondition(buffer.floatChannelData![0][10] > 0.01, "loop wrap gap")
            mixSeek(m, 1500)
            render(m, 1, buffer)
            precondition(mixPosition(m) == 1501)
            for k in 0..<20 {
                mixSelect(m, Int32(k % 2))
                render(m, 128, buffer)
                precondition(mixPlaying(m) == 1)
                let l = buffer.floatChannelData![0]
                for i in 0..<128 {
                    precondition(l[i].isFinite && abs(l[i]) <= 0.500001, "rapid switch sample \(i)=\(l[i])")
                }
                let pos = mixPosition(m)
                precondition(pos >= 1000 && pos < 3000, "loop position after rapid switch \(pos)")
            }
            print("PASS mixer: loop wrap, seek, 20 rapid A/B switches")
        }
    }
}
