import AppKit
import SwiftUI

@main struct StudioSnapshots {
    static let defaultsSuiteName = "StudioSnapshots-\(UUID().uuidString)"

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named:.darkAqua)
        let output = URL(filePath:CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".build/v6-snapshots")
        try FileManager.default.createDirectory(at:output, withIntermediateDirectories:true)
        let root = URL(filePath:FileManager.default.currentDirectoryPath).appending(path:".build/v6-snapshot-runtime")
        try? FileManager.default.removeItem(at:root)
        try FileManager.default.createDirectory(at:root, withIntermediateDirectories:true)
        defer {
            try? FileManager.default.removeItem(at:root)
            UserDefaults.standard.removePersistentDomain(forName:defaultsSuiteName)
        }

        try await captureFourPane(output:output, root:root)
        try await captureThreePane(output:output, root:root)
        try await captureMinimum(output:output, root:root)
        try await captureThresholdPair(output:output, root:root)
        try await captureWide(output:output, root:root)
        try await captureProcessing(output:output, root:root)
        try await captureCompleted(output:output, root:root)
        try await captureErrors(output:output, root:root)
        try await captureCancelled(output:output, root:root)
        try await captureAllFailed(output:output, root:root)
        try await captureSettings(output:output, root:root)
        try await captureIntraTrack(output:output, root:root)
        let required = [
            "v6-four-pane-1440x900.png",
            "v6-three-pane-1120x820.png",
            "v6-minimum-empty-1020x740.png",
            "v6-threshold-1279x820.png",
            "v6-threshold-1280x820.png",
            "v6-wide-1680x960.png",
            "v6-processing-1120x820.png",
            "v6-completed-1440x900.png",
            "v6-errors-1120x820.png",
            "v6-cancelled-1120x820.png",
            "v6-all-failed-1120x820.png",
            "v6-settings-650x650.png",
            "v6-intra-track-1020x740.png",
            "v6-intra-track-1440x900.png",
        ]
        for name in required {
            let url = output.appending(path:name)
            let values = try url.resourceValues(forKeys:[.fileSizeKey])
            precondition((values.fileSize ?? 0) > 20_000,"snapshot \(name) was unexpectedly small or blank")
        }
        print("PASS v6 offscreen snapshots written to \(output.path)")
    }

    @MainActor static func captureFourPane(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"four-pane", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1440, height:900, title:"4ペイン・通常幅"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-four-pane-1440x900.png"))
    }

    @MainActor static func captureThreePane(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"three-pane", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1120, height:820, title:"3ペイン・コンパクト幅"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-three-pane-1120x820.png"))
    }

    @MainActor static func captureMinimum(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"minimum", mode:.standard)
        data.session.selected = []
        try render(rootView(session:data.session, metadata:data.metadata, width:1020, height:740, title:"3ペイン・最小幅・未選曲"),
                   size:CGSize(width:1020, height:740), to:output.appending(path:"v6-minimum-empty-1020x740.png"))
    }

    @MainActor static func captureWide(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"wide", mode:.standard)
        try render(rootView(session:data.session, metadata:data.metadata, width:1680, height:960, title:"4ペイン・広い幅"),
                   size:CGSize(width:1680, height:960), to:output.appending(path:"v6-wide-1680x960.png"))
    }

    @MainActor static func captureThresholdPair(output:URL, root:URL) async throws {
        let narrow = makeFixture(root:root, name:"threshold-1279", mode:.standard)
        try render(rootView(session:narrow.session, metadata:narrow.metadata, width:1279, height:820, title:"1279pt"),
                   size:CGSize(width:1279, height:820), to:output.appending(path:"v6-threshold-1279x820.png"))
        let wide = makeFixture(root:root, name:"threshold-1280", mode:.standard)
        try render(rootView(session:wide.session, metadata:wide.metadata, width:1280, height:820, title:"1280pt"),
                   size:CGSize(width:1280, height:820), to:output.appending(path:"v6-threshold-1280x820.png"))
    }

    @MainActor static func captureProcessing(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"processing", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        s.busy = true
        s.phase = "完了 1 / 3 曲　処理中 2 曲"
        s.progress = 0.56
        s.current = tracks[1]
        s.active = [tracks[1], tracks[2]]
        s.written[tracks[0]] = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 173000 自然補正 -14 LUFS ALAC/01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP · GR 0.8 dB"
        s.snapshotApply(outcomes:[tracks[0]:standardOutcome()])
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"処理中"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-processing-1120x820.png"))
    }

    @MainActor static func captureCompleted(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"completed", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 173000 自然補正 -14 LUFS ALAC")
        s.result = folder
        s.message = "スタンダード　3 / 3 曲を書き出しました　共通 −14.0 LUFS"
        s.progress = 1
        var outcomes:[URL:TrackOutcome] = [:]
        for (index, level) in [(-14.0, "-1.2", 0.8), (-14.1, "-1.1", 0.5), (-14.0, "-1.3", 1.0)].enumerated() {
            let url = tracks[index]
            s.written[url] = folder.appending(path:url.deletingPathExtension().lastPathComponent + ".m4a")
            s.results[url] = String(format:"%.1f LUFS · %@ dBTP · GR %.1f dB", level.0, level.1, level.2)
            outcomes[url] = standardOutcome()
        }
        s.snapshotApply(matchedLevel:-14.0, outcomes:outcomes, mode:.standard)
        try render(rootView(session:s, metadata:data.metadata, width:1440, height:900, title:"完了"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-completed-1440x900.png"))
    }

    @MainActor static func captureErrors(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"errors", mode:.restore)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 174500 自然補正 -14 LUFS ALAC・リストア β")
        s.result = folder
        s.message = "リストア β　2 / 3 曲を書き出しました　標準に戻して保存 1 ・ 失敗 1"
        s.written[tracks[0]] = folder.appending(path:"01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP"
        var outcomes:[URL:TrackOutcome] = [:]
        outcomes[tracks[0]] = standardOutcome()
        outcomes[tracks[1]] = TrackOutcome(
            event:JobEvent(
                kind:"saved",
                masteringMode:"restore",
                restoreStatus:"fallback",
                fallbackReason:"軽減処理のメモリを確保できませんでした"
            ),
            fallbackMode:.restore
        )
        s.written[tracks[1]] = folder.appending(path:"02 潮風.m4a")
        s.results[tracks[1]] = "-14.0 LUFS · -1.2 dBTP"
        s.failures[tracks[2]] = "書き出し先に空き容量がありません"
        outcomes[tracks[2]] = TrackOutcome(
            event:JobEvent(kind:"failed", message:"書き出し先に空き容量がありません", masteringMode:"restore", restoreStatus:"failed"),
            fallbackMode:.restore,
            failed:true
        )
        s.snapshotApply(outcomes:outcomes, mode:.restore)
        s.issues = [
            "潮風　標準処理へ復帰: 軽減処理のメモリを確保できませんでした",
            "月の舟　書き出し先に空き容量がありません",
        ]
        precondition(s.written.count == 2 && s.failures.count == 1 && s.message.contains("2 / 3"))
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"エラー・標準処理への復帰"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-errors-1120x820.png"))
    }

    @MainActor static func captureCancelled(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"cancelled", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let folder = URL(fileURLWithPath:"/Users/Shared/Music/Masters/2026-12-27 175000 自然補正 -14 LUFS ALAC・トゲ抜き弱・音量統一")
        s.result = folder
        s.message = "スタンダード　中止しました　1 / 3 曲を書き出しました　未処理 2 曲"
        s.progress = 0.34
        s.written[tracks[0]] = folder.appending(path:"01 薄明.m4a")
        s.results[tracks[0]] = "-14.0 LUFS · -1.2 dBTP · GR 0.8 dB"
        s.snapshotApply(outcomes:[tracks[0]:standardOutcome()], cancelled:true, mode:.standard)
        precondition(s.completionState == .cancelled)
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"途中中止"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-cancelled-1120x820.png"))
    }

    @MainActor static func captureAllFailed(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"all-failed", mode:.standard)
        let s = data.session
        let tracks = Array(s.files)
        let reasons = [
            "書き出し先に空き容量がありません",
            "入力ファイルを読み取れません",
            "書き出し先に書き込めません",
        ]
        s.message = "スタンダード　0 / 3 曲を書き出しました　失敗 3 曲"
        var outcomes:[URL:TrackOutcome] = [:]
        var issues:[String] = []
        for (index, url) in tracks.prefix(3).enumerated() {
            s.failures[url] = reasons[index]
            issues.append(url.deletingPathExtension().lastPathComponent + "　" + reasons[index])
            outcomes[url] = TrackOutcome(
                event:JobEvent(kind:"failed", message:reasons[index], masteringMode:"standard", restoreStatus:"standard"),
                fallbackMode:.standard,
                failed:true
            )
        }
        s.issues = issues
        s.snapshotApply(outcomes:outcomes, mode:.standard)
        precondition(s.completionState == .failed)
        try render(rootView(session:s, metadata:data.metadata, width:1120, height:820, title:"全曲失敗"),
                   size:CGSize(width:1120, height:820), to:output.appending(path:"v6-all-failed-1120x820.png"))
    }

    @MainActor static func captureSettings(output:URL, root:URL) async throws {
        let data = makeFixture(root:root, name:"settings", mode:.standard)
        let view = SettingsView(
            player:Player(),
            queue:ImportQueue(),
            preview:NoisePreview(),
            session:data.session
        )
        .frame(width:650, height:650)
        try render(view, size:CGSize(width:650, height:650), to:output.appending(path:"v6-settings-650x650.png"))
    }

    @MainActor static func captureIntraTrack(output:URL, root:URL) async throws {
        let compact = makeFixture(root:root, name:"intra-compact", mode:.standard)
        compact.session.intraTrackLevel = true
        try render(rootView(session:compact.session, metadata:compact.metadata, width:1020, height:740, title:"曲内音量補正・最小幅"),
                   size:CGSize(width:1020, height:740), to:output.appending(path:"v6-intra-track-1020x740.png"))
        let wide = makeFixture(root:root, name:"intra-wide", mode:.standard)
        wide.session.intraTrackLevel = true
        try render(rootView(session:wide.session, metadata:wide.metadata, width:1440, height:900, title:"曲内音量補正・4ペイン"),
                   size:CGSize(width:1440, height:900), to:output.appending(path:"v6-intra-track-1440x900.png"))
    }

    @MainActor static func rootView(session:ExportSession, metadata:TrackMetadataStore, width:CGFloat, height:CGFloat, title:String) -> some View {
        VStack(spacing:0) {
            ChikaTopBar(
                compare:.constant(false),
                busy:session.busy,
                version:"6.1.0-beta.1",
                openSettings:{}
            )
            Rectangle().fill(ChikaTheme.border.opacity(0.9)).frame(height:1)
            Studio(session:session, metadata:metadata)
        }
        .frame(width:width, height:height)
        .background(ChikaTheme.canvas)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    @MainActor static func render<V: View>(_ view: V, size:CGSize, to url:URL) throws {
        let hosting = NSHostingView(rootView:view.frame(width:size.width, height:size.height))
        hosting.frame = NSRect(origin:.zero, size:size)
        let window = NSWindow(
            contentRect:NSRect(origin:.zero, size:size),
            styleMask:[.borderless],
            backing:.buffered,
            defer:false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named:.darkAqua)
        window.backgroundColor = NSColor(ChikaTheme.canvas)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x:-9000, y:-9000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until:Date().addingTimeInterval(0.18))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in:hosting.bounds) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:1, userInfo:[NSLocalizedDescriptionKey:"Caching display failed"])
        }
        hosting.cacheDisplay(in:hosting.bounds, to:rep)
        guard let png = rep.representation(using:.png, properties:[:]) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:2, userInfo:[NSLocalizedDescriptionKey:"PNG encoding failed"])
        }
        guard let decoded = NSBitmapImageRep(data:png),
              decoded.pixelsWide == Int(size.width), decoded.pixelsHigh == Int(size.height) else {
            window.orderOut(nil)
            throw NSError(domain:"StudioSnapshots", code:3, userInfo:[NSLocalizedDescriptionKey:"Snapshot dimensions did not match the requested viewport"])
        }
        try png.write(to:url)
        window.orderOut(nil)
        window.contentView = nil
        print("WROTE \(url.lastPathComponent)")
    }

    struct Fixture {
        let session: ExportSession
        let metadata: TrackMetadataStore
    }

    @MainActor static func makeFixture(root:URL, name:String, mode:MasteringMode) -> Fixture {
        let defaults = UserDefaults(suiteName:defaultsSuiteName)!
        defaults.removePersistentDomain(forName:defaultsSuiteName)
        let addonRoot = root.appending(path:"isolated-\(name)", directoryHint:.isDirectory)
        let session = ExportSession(root:root, defaults:defaults, addon:ApolloAddon(root:addonRoot))
        let base = URL(fileURLWithPath:"/Users/hotaru/Music/夜明けのアルバム")
        let names = [
            ("01 薄明.m4a", "ALAC", 268.0, "ALAC"),
            ("02 潮風.wav", "WAV", 236.0, "WAV"),
            ("03 月の舟.flac", "FLAC", 307.0, "FLAC"),
            ("04 雨のあと.m4a", "ALAC", 242.0, "ALAC"),
            ("05 帰り道.mp3", "MP3", 229.0, "MP3"),
        ]
        let metadata = TrackMetadataStore()
        let covers = makeCovers()
        var urls:[URL] = []
        for (index, item) in names.enumerated() {
            let url = base.appending(path:item.0)
            urls.append(url)
            metadata.insert(
                TrackMetadata(duration:item.2, artwork:covers[index], format:item.3),
                for:url
            )
        }
        session.source = [base]
        session.files = urls
        session.selected = Set(urls.prefix(3))
        session.destination = URL(fileURLWithPath:"/Users/Shared/Music/Masters")
        session.masteringMode = mode
        return Fixture(session:session, metadata:metadata)
    }

    static func standardOutcome() -> TrackOutcome {
        TrackOutcome(
            event:JobEvent(kind:"saved", masteringMode:"standard", restoreStatus:"standard", apolloApplied:false),
            fallbackMode:.standard
        )
    }

    static func makeCovers() -> [NSImage] {
        let specs:[([UInt32], UInt32, Int)] = [
            ([0x92AFCB, 0x3B628A, 0x1B2C49], 0xF8D7B5, 0),
            ([0xF3C9A8, 0xB8C9D9, 0x31465F], 0xFFF1D6, 1),
            ([0x8D76B5, 0x4C6392, 0x1C2947], 0xFFF4D9, 2),
            ([0x6C9D89, 0x355C5D, 0x182D35], 0xD7E8BC, 3),
            ([0xC3CBD2, 0x7D8994, 0x343C46], 0xF4F1E8, 4),
        ]
        return specs.map { colors, sun, kind in
            let size = NSSize(width:256, height:256)
            let image = NSImage(size:size)
            image.lockFocus()
            let rect = NSRect(origin:.zero, size:size)
            NSGradient(colors:colors.map { NSColor(hex:$0) })!.draw(in:rect, angle:-72)
            if kind == 0 {
                NSColor(hex:sun, 0.90).setFill()
                NSBezierPath(ovalIn:NSRect(x:158, y:148, width:52, height:52)).fill()
                NSColor(hex:0x17253B, 0.35).setFill()
                NSBezierPath(rect:NSRect(x:0, y:0, width:256, height:88)).fill()
                for i in 0..<7 {
                    let y = 16 + CGFloat(i * 11)
                    let path = NSBezierPath()
                    path.move(to:CGPoint(x:0, y:y))
                    path.curve(to:CGPoint(x:256, y:y+3), controlPoint1:CGPoint(x:80, y:y+18), controlPoint2:CGPoint(x:175, y:y-14))
                    NSColor.white.withAlphaComponent(0.10).setStroke()
                    path.lineWidth = 2
                    path.stroke()
                }
            } else if kind == 1 {
                NSColor(hex:sun, 0.88).setFill()
                NSBezierPath(ovalIn:NSRect(x:70, y:135, width:66, height:66)).fill()
                NSColor(hex:0x263A52, 0.55).setFill()
                let wave = NSBezierPath()
                wave.move(to:CGPoint(x:0, y:72))
                wave.curve(to:CGPoint(x:256, y:62), controlPoint1:CGPoint(x:72, y:125), controlPoint2:CGPoint(x:170, y:12))
                wave.line(to:CGPoint(x:256, y:0))
                wave.line(to:CGPoint(x:0, y:0))
                wave.close()
                wave.fill()
                NSColor.white.withAlphaComponent(0.24).setFill()
                NSBezierPath(ovalIn:NSRect(x:156, y:150, width:8, height:8)).fill()
            } else if kind == 2 {
                NSColor(hex:sun, 0.92).setFill()
                NSBezierPath(ovalIn:NSRect(x:162, y:162, width:34, height:34)).fill()
                NSColor(hex:0x172746, 0.58).setFill()
                let hill = NSBezierPath()
                hill.move(to:CGPoint(x:0, y:0))
                hill.line(to:CGPoint(x:0, y:72))
                hill.curve(to:CGPoint(x:150, y:54), controlPoint1:CGPoint(x:46, y:120), controlPoint2:CGPoint(x:96, y:26))
                hill.curve(to:CGPoint(x:256, y:95), controlPoint1:CGPoint(x:190, y:72), controlPoint2:CGPoint(x:220, y:112))
                hill.line(to:CGPoint(x:256, y:0))
                hill.close()
                hill.fill()
            } else if kind == 3 {
                for i in 0..<4 {
                    let path = NSBezierPath()
                    let x = CGFloat(52 + i * 44)
                    path.move(to:CGPoint(x:x, y:40))
                    path.line(to:CGPoint(x:x+38, y:168 + CGFloat(i % 2) * 25))
                    path.line(to:CGPoint(x:x+62, y:40))
                    NSColor(hex:sun, 0.34 + CGFloat(i) * 0.10).setFill()
                    path.fill()
                }
                NSColor(hex:0xF3D7AB, 0.80).setFill()
                NSBezierPath(ovalIn:NSRect(x:172, y:176, width:32, height:32)).fill()
            } else {
                NSColor(hex:0x222B36, 0.80).setFill()
                NSBezierPath(rect:NSRect(x:0, y:0, width:256, height:58)).fill()
                NSColor(hex:0x1E2731, 0.78).setStroke()
                let pole = NSBezierPath()
                pole.move(to:CGPoint(x:128, y:56))
                pole.line(to:CGPoint(x:128, y:205))
                pole.lineWidth = 5
                pole.stroke()
                let cross = NSBezierPath()
                cross.move(to:CGPoint(x:86, y:174))
                cross.line(to:CGPoint(x:170, y:174))
                cross.lineWidth = 3
                cross.stroke()
                NSColor(hex:sun, 0.7).setFill()
                NSBezierPath(ovalIn:NSRect(x:190, y:190, width:26, height:26)).fill()
            }
            NSColor.black.withAlphaComponent(0.10).setStroke()
            NSBezierPath(rect:rect.insetBy(dx:1, dy:1)).stroke()
            image.unlockFocus()
            return image
        }
    }
}

private extension NSColor {
    convenience init(hex:UInt32, _ alpha:CGFloat = 1) {
        self.init(
            srgbRed:CGFloat((hex >> 16) & 0xFF) / 255,
            green:CGFloat((hex >> 8) & 0xFF) / 255,
            blue:CGFloat(hex & 0xFF) / 255,
            alpha:alpha
        )
    }
}
