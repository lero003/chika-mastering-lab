import AppKit
import SwiftUI

enum ChikaTheme {
    static let canvas = Color(hex:0x0B121C)
    static let chrome = Color(hex:0x0F1620)
    static let pane = Color(hex:0x101822)
    static let paneDeep = Color(hex:0x0D141E)
    static let card = Color(hex:0x151F2B)
    static let cardHover = Color(hex:0x1B2837)
    static let field = Color(hex:0x18222F)
    static let border = Color(hex:0x273442)
    static let borderStrong = Color(hex:0x38495A)
    static let text = Color(hex:0xE9EFF5)
    static let secondary = Color(hex:0xA5B1BF)
    static let tertiary = Color(hex:0x738293)
    static let mint = Color(hex:0x66F1BD)
    static let mintDeep = Color(hex:0x3BDBAA)
    static let mintInk = Color(hex:0x08251B)
    static let warning = Color(hex:0xF3B45C)
    static let danger = Color(hex:0xFF8D7D)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// The compact C + five-bar waveform used beside the app name.
struct ChikaBrandMark: View {
    var color: Color = ChikaTheme.mint

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            var arc = Path()
            arc.addArc(
                center: CGPoint(x:w * 0.34, y:h * 0.5),
                radius: w * 0.235,
                startAngle: .degrees(62),
                endAngle: .degrees(298),
                clockwise: false
            )
            context.stroke(
                arc,
                with: .color(color),
                style: StrokeStyle(lineWidth:w * 0.13, lineCap:.round, lineJoin:.round)
            )

            let heights: [CGFloat] = [0.17, 0.29, 0.43, 0.29, 0.17]
            let startX = w * 0.565
            let step = w * 0.09
            for (index, height) in heights.enumerated() {
                let barWidth = w * 0.068
                let barHeight = h * height
                let rect = CGRect(
                    x:startX + CGFloat(index) * step,
                    y:(h - barHeight) / 2,
                    width:barWidth,
                    height:barHeight
                )
                context.fill(Path(roundedRect:rect, cornerRadius:barWidth / 2), with:.color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

struct ChikaInfoButton: View {
    let label: String
    let text: String
    var onClick: (() -> Void)?
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button {
            if let onClick { onClick() } else { showing.toggle() }
        } label: {
            Image(systemName:"info.circle")
                .font(.system(size:12.5, weight:.medium))
                .foregroundStyle(hovering || showing ? ChikaTheme.mint : ChikaTheme.tertiary)
                .frame(width:20, height:20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(text)
        .popover(isPresented:$showing, arrowEdge:.bottom) {
            VStack(alignment:.leading, spacing:7) {
                Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(ChikaTheme.text)
                Text(text).font(.callout).foregroundStyle(ChikaTheme.secondary)
                    .fixedSize(horizontal:false, vertical:true)
            }
            .padding(14)
            .frame(width:276, alignment:.leading)
            .background(ChikaTheme.card)
            .preferredColorScheme(.dark)
        }
        .accessibilityLabel("\(label)の説明")
        .accessibilityHint("押すと説明を表示します")
    }
}

struct ChikaSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration:Configuration) -> some View {
        ChikaSwitchBody(isOn:configuration.isOn) {
            configuration.isOn.toggle()
        }
    }
}

private struct ChikaSwitchBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action:action) {
            ZStack(alignment:isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? ChikaTheme.mint : Color(hex:0x3B4858))
                    .frame(width:38, height:22)
                    .overlay(Capsule().stroke(isOn ? ChikaTheme.mint.opacity(0.6) : Color.black.opacity(0.25), lineWidth:1))
                Circle()
                    .fill(isOn ? Color(hex:0x123C2E) : Color(hex:0xD6DDE6))
                    .frame(width:16, height:16)
                    .padding(3)
                    .shadow(color:Color.black.opacity(0.28), radius:1.5, y:1)
            }
            .frame(width:42, height:28)
            .opacity(isEnabled ? 1 : 0.66)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration:0.14), value:isOn)
    }
}

struct ChikaPaneHeader<Trailing: View>: View {
    let number: String
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment:.center, spacing:10) {
            HStack(alignment:.firstTextBaseline, spacing:8) {
                Text(number)
                    .font(.system(size:12, weight:.bold, design:.monospaced))
                    .foregroundStyle(ChikaTheme.mint)
                Text(title)
                    .font(.system(size:20, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
            }
            Spacer(minLength:6)
            trailing()
        }
        .frame(height:36)
    }
}

struct ChikaIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    var help: String = ""
    var size: CGFloat = 30
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action:action) {
            Image(systemName:systemName)
                .font(.system(size:14, weight:.semibold))
                .foregroundStyle(hovering ? ChikaTheme.mint : ChikaTheme.secondary)
                .frame(width:size, height:size)
                .background(hovering ? Color.white.opacity(0.07) : Color.clear, in:.rect(cornerRadius:8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help.isEmpty ? accessibilityLabel : help)
        .accessibilityLabel(accessibilityLabel)
    }
}

struct ChikaCard<Content: View>: View {
    var padding: CGFloat = 14
    var highlighted: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth:.infinity, alignment:.leading)
            .background(ChikaTheme.card, in:.rect(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).stroke(highlighted ? ChikaTheme.mint.opacity(0.42) : ChikaTheme.border, lineWidth:1))
    }
}

struct ChikaNotice: View {
    let text: String
    var tone: Color = ChikaTheme.warning
    var icon: String = "exclamationmark.triangle.fill"

    var body: some View {
        HStack(alignment:.top, spacing:8) {
            Image(systemName:icon).font(.caption.weight(.semibold)).foregroundStyle(tone).padding(.top,1)
            Text(text).font(.caption).foregroundStyle(ChikaTheme.secondary)
                .fixedSize(horizontal:false, vertical:true)
            Spacer(minLength:0)
        }
        .padding(.horizontal,10).padding(.vertical,8)
        .background(tone.opacity(0.09), in:.rect(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(tone.opacity(0.28), lineWidth:1))
    }
}

struct ChikaSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var id: Value { value }
}

struct ChikaSegmentedPicker<Value: Hashable>: View {
    let options: [ChikaSegmentedOption<Value>]
    @Binding var selection: Value
    var compact = false

    var body: some View {
        HStack(spacing:3) {
            ForEach(options) { option in
                let active = selection == option.value
                Button { selection = option.value } label: {
                    Text(option.title)
                        .font(.system(size:compact ? 11.5 : 12.5, weight:active ? .semibold : .medium))
                        .foregroundStyle(active ? ChikaTheme.text : ChikaTheme.secondary)
                        .frame(maxWidth:.infinity)
                        .frame(height:compact ? 28 : 31)
                        .background(active ? Color(hex:0x354457) : Color.clear, in:.rect(cornerRadius:7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color(hex:0x111923), in:.rect(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).stroke(ChikaTheme.border, lineWidth:1))
    }
}

struct DeHarshPicker: View {
    @Binding var selection: DeHarsh
    var compact = false

    var body: some View {
        HStack(spacing:compact ? 3 : 4) {
            ForEach(DeHarsh.allCases) { level in
                let selected = selection == level
                Button {
                    selection = level
                } label: {
                    Text(level.name)
                        .font(.system(
                            size:compact ? 10.5 : 11.5,
                            weight:selected ? .bold : .medium
                        ))
                        .frame(maxWidth:.infinity)
                        .frame(height:compact ? 25 : 29)
                        .foregroundStyle(selected ? (level == .off ? ChikaTheme.text : level.tint) : ChikaTheme.secondary)
                        .background(
                            selected ? level.tint.opacity(level == .off ? 0.22 : 0.16) : Color.clear,
                            in:.rect(cornerRadius:7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius:7)
                                .stroke(selected ? level.tint.opacity(level == .off ? 0.65 : 0.85) : Color.clear, lineWidth:1.2)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(level.hint)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.28), in:.rect(cornerRadius:9))
        .overlay(RoundedRectangle(cornerRadius:9).stroke(Color.white.opacity(0.08)))
    }
}

struct ChikaTopBar: View {
    @Binding var compare: Bool
    let busy: Bool
    let version: String?
    let openSettings: () -> Void

    var body: some View {
        ZStack {
            HStack(spacing:12) {
                ChikaBrandMark()
                    .frame(width:30, height:30)
                Text("Chika Mastering Lab")
                    .font(.system(size:19, weight:.semibold))
                    .foregroundStyle(ChikaTheme.text)
                if let version, version.contains("-beta.") {
                    Text("Beta " + (version.components(separatedBy:"-beta.").last ?? ""))
                        .font(.system(size:10, weight:.bold))
                        .foregroundStyle(ChikaTheme.mint)
                        .padding(.horizontal,7).padding(.vertical,3)
                        .background(ChikaTheme.mint.opacity(0.11), in:.capsule)
                        .help(version)
                }
                Spacer()
                ChikaIconButton(
                    systemName:"gearshape",
                    accessibilityLabel:"設定",
                    help:"設定と Apollo アドオンの管理",
                    size:36,
                    action:openSettings
                )
            }

            HStack(spacing:3) {
                topTab(title:"マスタリング", selected:!compare) { compare = false }
                topTab(title:"聴き比べ", selected:compare) { compare = true }
            }
            .padding(3)
            .background(Color(hex:0x121B27), in:.rect(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).stroke(ChikaTheme.border.opacity(0.85), lineWidth:1))
            .disabled(busy)
            .opacity(busy ? 0.55 : 1)
        }
        .padding(.horizontal,20)
        .frame(height:58)
        .background(ChikaTheme.chrome)
    }

    private func topTab(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action:action) {
            Text(title)
                .font(.system(size:13.5, weight:selected ? .bold : .medium))
                .foregroundStyle(selected ? ChikaTheme.mintInk : ChikaTheme.secondary)
                .padding(.horizontal,22)
                .frame(height:29)
                .background(selected ? ChikaTheme.mint : Color.clear, in:.rect(cornerRadius:7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
