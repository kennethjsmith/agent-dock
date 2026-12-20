import AppKit
import SwiftUI

/// Snapshot rendering can't draw live blur, so it relies on the skin's gradient alone.
enum RenderEnv { static var snapshot = false }

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

func systemFont(_ style: TextStyle, _ fs: CGFloat) -> Font {
    if case .system(let size, let weight, let design) = style { return .system(size: size * fs, weight: weight, design: design) }
    return .system(size: 12 * fs)
}

/// Text in whichever style the skin uses. `wave` makes the letters ripple.
struct SkinText: View {
    let text: String
    let style: TextStyle
    let color: Color
    let m: Metrics
    var maxWidth: CGFloat?
    var wave: Double?

    var body: some View {
        switch style {
        case .system(let size, _, _):
            if let t = wave {
                let maxChars = Int((maxWidth ?? 220) / (size * m.fs * 0.62))
                let shown = text.count > maxChars ? String(text.prefix(max(1, maxChars - 1))) + "…" : text
                HStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { i, ch in
                        Text(String(ch)).font(systemFont(style, m.fs)).foregroundStyle(color)
                            .offset(y: CGFloat(sin(t * 2.2 - Double(i) * 0.45)) * 2 * m.fs)
                    }
                }
                .fixedSize()
            } else {
                Text(text).font(systemFont(style, m.fs)).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
            }
        }
    }
}

struct FrameBackground: View {
    let skin: Skin
    let m: Metrics

    var body: some View {
        ZStack {
            if skin.material && !RenderEnv.snapshot { VisualEffect() }
            LinearGradient(colors: [skin.frameTop, skin.frameBottom], startPoint: .top, endPoint: .bottom)
            RoundedRectangle(cornerRadius: skin.cornerRadius, style: .continuous).strokeBorder(skin.border, lineWidth: 1)
        }
    }
}

/// SF Symbols, with a spinning arc while working.
struct StatusIcon: View {
    let status: Status
    let color: Color
    let t: Double
    let m: Metrics

    var body: some View {
        if status == .working {
            Circle().trim(from: 0, to: 0.7)
                .stroke(color, style: StrokeStyle(lineWidth: 2.2 * m.fs, lineCap: .round))
                .rotationEffect(.radians(t * 4.5))
                .frame(width: 15 * m.fs, height: 15 * m.fs)
                .frame(width: 22 * m.fs)
        } else {
            Image(systemName: symbol).font(.system(size: 16 * m.fs, weight: .semibold)).foregroundStyle(color)
                .frame(width: 22 * m.fs)
        }
    }

    private var symbol: String {
        switch status {
        case .approval: return "hand.raised.fill"
        case .question: return "questionmark.bubble.fill"
        case .plan: return "list.bullet.clipboard.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .done: return "checkmark.circle.fill"
        case .working: return "circle"
        case .idle: return "circle.dashed"
        }
    }
}

func subText(_ s: Session) -> String {
    s.detail.isEmpty ? s.status.label : s.detail
}

func pulse(_ t: Double, _ s: Session) -> Double {
    0.5 + 0.5 * sin(t * 2.0 + Double(s.number) * 0.9)
}

// MARK: Rows

/// The progress bar along the bottom of a working row. A guess from your history is drawn fainter
/// than Claude's own step count.
struct ProgressLine: View {
    let e: Estimate
    let color: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.18))
                Capsule().fill(color.opacity(e.steps == nil ? 0.55 : 0.9))
                    .frame(width: max(height, w * min(1, max(0, e.fraction))))
            }
        }
        .frame(height: height)
    }
}

/// The host's name on a chat from another Mac, in the skin's remote color.
struct HostBadge: View {
    let host: String
    let color: Color
    let m: Metrics

    var body: some View {
        Text(host.count > 14 ? String(host.prefix(13)) + "…" : host)
            .font(.system(size: 9 * m.fs, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5 * m.fs)
            .padding(.vertical, 1 * m.fs)
            .background(Capsule().fill(color.opacity(0.16)))
            .overlay(Capsule().strokeBorder(color.opacity(0.55), lineWidth: 0.8))
            .fixedSize()
    }
}

/// Reuse the installed apps' monochrome menu bar artwork, cached across animation frames.
private struct AgentMark: View {
    let codex: Bool
    let size: CGFloat

    private static func load(_ id: String, _ file: String) -> NSImage? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return NSImage(contentsOf: app.appendingPathComponent("Contents/Resources/" + file))
    }
    private static let claude = load("com.anthropic.claudefordesktop", "TrayIconTemplate@3x.png")
    private static let chatGPT = load("com.openai.codex", "chatgptTemplate@2x.png")
        ?? load("com.openai.chat", "chatgptTemplate@2x.png")

    var body: some View {
        Group {
            if let logo = codex ? Self.chatGPT : Self.claude {
                Image(nsImage: logo).renderingMode(.template).resizable().scaledToFit()
            } else {
                Text(codex ? "CX" : "CL").font(.system(size: size * 0.62, weight: .bold))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(codex ? "Codex" : "Claude")
    }
}

struct Row: View {
    let s: Session
    let skin: Skin
    let m: Metrics
    let t: Double
    let now: Date
    let hovered: Bool
    var estimate: Estimate?

    var body: some View {
        let fs = m.fs
        let c = skin.status.color(s.status)
        let p = pulse(t, s)
        let shape = RoundedRectangle(cornerRadius: 9 * fs, style: .continuous)
        let sway: CGFloat = s.needsYou ? CGFloat(sin(t * 1.6 + Double(s.number))) * 2.5 * fs : 0
        let tint: Color? = s.remote == nil ? nil : skin.remoteColor

        HStack(spacing: 10 * fs) {
            StatusIcon(status: s.status, color: c, t: t, m: m)
            VStack(alignment: .leading, spacing: 3 * fs) {
                HStack(spacing: 6 * fs) {
                    AgentMark(codex: s.isCodex, size: 16 * fs).foregroundStyle(skin.text)
                    SkinText(text: s.name, style: skin.nameStyle, color: skin.text, m: m,
                             maxWidth: m.width - (tint == nil ? 152 : 212) * fs, wave: s.needsYou && skin.wave ? t : nil)
                    if let tint, let host = s.remote { HostBadge(host: host, color: tint, m: m) }
                    Spacer(minLength: 4)
                    Text(s.sinceKnown ? Fmt.short(now.timeIntervalSince(s.since)) : "")
                        .font(.system(size: 11 * fs, weight: .medium).monospacedDigit())
                        .foregroundStyle(skin.timeText)
                }
                HStack(spacing: 5 * fs) {
                    if s.status != .idle && s.status != .working {
                        Text(s.status.label.uppercased())
                            .font(.system(size: 9 * fs, weight: .bold)).foregroundStyle(c).fixedSize()
                    }
                    Text(subText(s)).font(systemFont(skin.subStyle, fs)).foregroundStyle(skin.subText)
                        .lineLimit(1).truncationMode(.tail)
                    if let estimate {
                        Spacer(minLength: 4)
                        Text(estimate.label())
                            .font(.system(size: 10 * fs, weight: .medium).monospacedDigit())
                            .foregroundStyle(skin.timeText).lineLimit(1).fixedSize()
                    }
                }
            }
            // Under the text, in the gap above the row's bottom edge.
            .overlay(alignment: .bottom) {
                if let estimate { ProgressLine(e: estimate, color: c, height: 2 * fs).offset(y: 5 * fs) }
            }
        }
        .padding(.horizontal, 10 * fs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(s.needsYou ? c.opacity(0.08 + 0.10 * p) : s.isViewed ? skin.viewedBG : hovered ? skin.hoverBG : .clear))
        .background(shape.fill(tint?.opacity(skin.remoteFill) ?? .clear))
        .overlay(alignment: .leading) {
            if let tint { Capsule().fill(tint).frame(width: 3 * fs).padding(.vertical, 9 * fs).padding(.leading, 3 * fs) }
        }
        .overlay(shape.strokeBorder(c.opacity(s.needsYou ? 0.35 + 0.4 * p : 0), lineWidth: 1.2))
        .shadow(color: skin.glow && s.needsYou ? c.opacity(0.2 + 0.35 * p) : .clear, radius: 8)
        .offset(x: sway)
    }
}

// MARK: Panel

struct PanelBody: View {
    let sessions: [Session]
    let skin: Skin
    let m: Metrics
    let t: Double
    let now: Date
    var hoveredID: String?
    /// Past turn lengths, sorted, when the progress display is on; nil when it's off.
    var history: [Double]?
    var blocked = false
    var onMenu: () -> Void = {}
    var onAllow: () -> Void = {}

    private var working: Int { sessions.filter { $0.status == .working }.count }

    private func estimate(_ s: Session) -> Estimate? {
        guard let history, s.status == .working else { return nil }
        return Estimate.make(turnStart: s.turnStart, steps: s.steps, history: history, now: now)
    }
    private var needs: Int { sessions.filter { $0.needsYou }.count }

    var body: some View {
        VStack(spacing: 0) {
            titleBar.frame(height: m.titleH)
            list
            footer.frame(height: m.footerH)
        }
        .padding(m.pad)
        .frame(width: m.width, height: m.height(rows: sessions.count), alignment: .top)
        .background(FrameBackground(skin: skin, m: m))
        .clipShape(RoundedRectangle(cornerRadius: skin.cornerRadius, style: .continuous))
    }

    private var titleBar: some View {
        HStack(spacing: 8 * m.fs) {
            Text("Agent Dock").font(systemFont(skin.titleStyle, m.fs)).foregroundStyle(skin.titleText)
            if needs > 0 {
                Text("\(needs)")
                    .font(.system(size: 10 * m.fs, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6 * m.fs).padding(.vertical, 1)
                    .background(Capsule().fill(skin.status.approval))
            }
            Spacer()
            Button(action: onMenu) {
                Image(systemName: "ellipsis.circle").font(.system(size: 14 * m.fs)).foregroundStyle(skin.titleText)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 6 * m.fs)
    }

    private var list: some View {
        VStack(spacing: m.rowGap) {
            if sessions.isEmpty {
                SkinText(text: "No sessions running", style: skin.subStyle, color: skin.subText, m: m)
                    .frame(maxWidth: .infinity, minHeight: m.rowH, maxHeight: m.rowH)
            }
            ForEach(sessions) { s in
                Row(s: s, skin: skin, m: m, t: t, now: now, hovered: hoveredID == s.id, estimate: estimate(s))
                    .frame(height: m.rowH)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if blocked {
                Button(action: onAllow) {
                    Label("Allow Terminal access", systemImage: "lock.open")
                        .font(.system(size: 11 * m.fs, weight: .semibold))
                        .foregroundStyle(skin.status.approval)
                }
                .buttonStyle(.plain)
            } else {
                Text(summary).font(.system(size: 11 * m.fs, weight: .medium)).foregroundStyle(skin.subText)
            }
            Spacer()
        }
        .padding(.horizontal, 8 * m.fs)
    }

    private var summary: String {
        if needs > 0 { return "\(needs) need\(needs == 1 ? "s" : "") you · \(working) working" }
        if working > 0 { return "\(working) working" }
        return sessions.isEmpty ? "" : "All quiet"
    }
}

// MARK: Peek tabs

struct PeekTab: View {
    let s: Session
    let skin: Skin
    let m: Metrics
    let t: Double
    var closeAlpha: Double = 0
    var overClose = false

    var body: some View {
        tab.overlay(alignment: .trailing) {
            if closeAlpha > 0 {
                CloseButton(skin: skin, m: m, hot: overClose)
                    .frame(width: m.peekClose)
                    .opacity(closeAlpha)
            }
        }
    }

    @ViewBuilder private var tab: some View {
        let c = skin.status.color(s.status)
        let p = pulse(t, s)
        let fs = m.fs
        let shape = UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                           bottomTrailingRadius: 12 * fs, topTrailingRadius: 12 * fs, style: .continuous)
        let tint: Color? = s.remote == nil ? nil : skin.remoteColor
        HStack(spacing: 10 * fs) {
            StatusIcon(status: s.status, color: c, t: t, m: m)
            VStack(alignment: .leading, spacing: 3 * fs) {
                HStack(spacing: 6 * fs) {
                    AgentMark(codex: s.isCodex, size: 16 * fs).foregroundStyle(skin.text)
                    SkinText(text: s.name, style: skin.nameStyle, color: skin.text, m: m,
                             maxWidth: m.peekW - m.peekSway - (tint == nil ? 82 : 142) * fs, wave: skin.wave ? t : nil)
                    if let tint, let host = s.remote { HostBadge(host: host, color: tint, m: m) }
                }
                HStack(spacing: 5 * fs) {
                    Text(s.status.label.uppercased()).font(.system(size: 9 * fs, weight: .bold)).foregroundStyle(c).fixedSize()
                    Text(subText(s)).font(systemFont(skin.subStyle, fs)).foregroundStyle(skin.subText)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, m.peekSway + 10 * fs)
        .padding(.trailing, 10 * fs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                if skin.material && !RenderEnv.snapshot { VisualEffect() }
                LinearGradient(colors: [skin.frameTop, skin.frameBottom], startPoint: .top, endPoint: .bottom)
                if let tint { tint.opacity(skin.remoteFill + 0.05) }
                c.opacity(0.10 + 0.10 * p)
            }
            .clipShape(shape)
        }
        .overlay(shape.stroke(c.opacity(0.45 + 0.45 * p), lineWidth: 1.5))
        .shadow(color: skin.glow ? c.opacity(0.3 + 0.4 * p) : .black.opacity(0.3), radius: skin.glow ? 10 : 4)
    }
}

/// The × on a hovered peek tab.
struct CloseButton: View {
    let skin: Skin
    let m: Metrics
    let hot: Bool

    var body: some View {
            let fs = m.fs
            ZStack {
                Circle().fill(skin.frameBottom)
                Circle().fill(skin.text.opacity(hot ? 0.28 : 0.12))
                Circle().strokeBorder(skin.text.opacity(hot ? 0.6 : 0.3), lineWidth: 1)
                Image(systemName: "xmark").font(.system(size: 9 * fs, weight: .bold)).foregroundStyle(skin.text)
            }
            .frame(width: 22 * fs, height: 22 * fs)
    }
}

struct PeekStack: View {
    let items: [Session]
    let skin: Skin
    let m: Metrics
    let t: Double
    var motion = PeekMotion()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { s in
                PeekTab(s: s, skin: skin, m: m, t: t, closeAlpha: motion.closeAlpha(s.id, t),
                        overClose: motion.hoverID == s.id && motion.overClose)
                    .frame(width: m.peekW, height: m.peekH)
                    .offset(x: x(s))
                    .opacity(motion.opacity(s.id, t))
                    // Each slot includes the gap below it; a dismissed tab's slot shrinks away.
                    .frame(height: (m.peekH + m.peekGap) * motion.heightFactor(s.id, t), alignment: .top)
            }
        }
        .padding(.top, m.peekPad)
        .padding(.bottom, m.peekPad - m.peekGap)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Each tab slowly breathes in and out of the screen edge, a little out of step with the others,
    /// except while it's under the mouse or being swiped.
    private func x(_ s: Session) -> CGFloat {
        let v = 0.5 + 0.5 * sin(t * 1.3 + Double(s.number) * 1.1)
        return -m.peekSway * CGFloat(v) * motion.swayWeight(s.id, t) + motion.offset(s.id, t, width: m.peekW)
    }
}

// MARK: Live hosts

struct PanelHost: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var prefs: Prefs
    @ObservedObject var ui: DockUIState
    let onMenu: () -> Void
    let onAllow: () -> Void

    var body: some View {
        let skin = prefs.skin
        let m = Metrics(skin: skin, large: prefs.large)
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !ui.panelVisible)) { tl in
            PanelBody(sessions: Array(store.sessions.prefix(ui.maxRows)), skin: skin, m: m,
                      t: tl.date.timeIntervalSinceReferenceDate, now: tl.date, hoveredID: ui.hoveredID,
                      history: prefs.progress ? store.turnLengths : nil,
                      blocked: store.automationBlocked, onMenu: onMenu, onAllow: onAllow)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct PeekHost: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var prefs: Prefs
    @ObservedObject var ui: DockUIState

    var body: some View {
        let skin = prefs.skin
        let m = Metrics(skin: skin, large: prefs.large)
        TimelineView(.animation(minimumInterval: ui.motion.fast ? 1.0 / 60 : 1.0 / 24, paused: !ui.peekVisible)) { tl in
            PeekStack(items: store.peekSessions, skin: skin, m: m, t: tl.date.timeIntervalSinceReferenceDate,
                      motion: ui.motion)
        }
    }
}
