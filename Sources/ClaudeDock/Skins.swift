import SwiftUI

extension Color {
    init(hex: String, alpha: Double = 1) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let v = UInt32(h, radix: 16) ?? 0
        self.init(.sRGB,
                  red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255,
                  opacity: alpha)
    }
}

enum TextStyle {
    case system(CGFloat, Font.Weight, Font.Design)
}

struct StatusColors {
    var approval, question, plan, error, done, working, idle: Color

    func color(_ s: Status) -> Color {
        switch s {
        case .approval: return approval
        case .question: return question
        case .plan: return plan
        case .error: return error
        case .done: return done
        case .working: return working
        case .idle: return idle
        }
    }
}

/// Everything a skin controls: rounded glass or solid panels, their colors and fonts.
struct Skin: Identifiable {
    let id: String
    let name: String

    var frameTop: Color
    var frameBottom: Color
    var material = false             // macOS frosted glass behind the panel
    var cornerRadius: CGFloat = 0
    var border: Color = .clear
    var titleText: Color
    var titleStyle: TextStyle

    var text: Color
    var subText: Color
    var timeText: Color
    var nameStyle: TextStyle
    var subStyle: TextStyle
    var viewedBG: Color
    var hoverBG: Color
    var status: StatusColors
    var glow = false
    var wave = false                 // names of rows that need you ripple letter by letter
    /// Chats on another Mac (over SSH, in tmux there): their rows and peek tabs are tinted this color, with a
    /// stripe and the host's name. The `remoteTint` setting (a hex color) overrides it in every skin.
    var remote = Color(hex: "2BB3C0")
    var remoteFill = 0.16

    static let remoteOverride = UserDefaults.standard.string(forKey: "remoteTint").map { Color(hex: $0) }
    var remoteColor: Color { Self.remoteOverride ?? remote }

    static let all: [Skin] = [glass, midnight, daylight, neon]

    static func byID(_ id: String) -> Skin { all.first { $0.id == id } ?? glass }

    static let glass = Skin(
        id: "glass", name: "Glass",
        frameTop: Color(hex: "1C1C22", alpha: 0.55), frameBottom: Color(hex: "121216", alpha: 0.65),
        material: true, cornerRadius: 14, border: Color.white.opacity(0.14),
        titleText: Color.white.opacity(0.86), titleStyle: .system(12, .semibold, .default),
        text: Color.white.opacity(0.94), subText: Color.white.opacity(0.62), timeText: Color.white.opacity(0.5),
        nameStyle: .system(13, .medium, .default), subStyle: .system(11, .regular, .default),
        viewedBG: Color.white.opacity(0.11), hoverBG: Color.white.opacity(0.07),
        status: StatusColors(approval: Color(hex: "FF6961"), question: Color(hex: "FFD60A"),
                             plan: Color(hex: "BF5AF2"), error: Color(hex: "FF453A"),
                             done: Color(hex: "32D74B"), working: Color(hex: "64D2FF"), idle: Color(hex: "8E8E93")),
        glow: true)

    static let midnight = Skin(
        id: "midnight", name: "Midnight",
        frameTop: Color(hex: "151B28"), frameBottom: Color(hex: "0B0F17"),
        cornerRadius: 12, border: Color(hex: "2A3346"),
        titleText: Color(hex: "C9D3E6"), titleStyle: .system(12, .semibold, .rounded),
        text: Color(hex: "E8EDF7"), subText: Color(hex: "8792A8"), timeText: Color(hex: "6F7A90"),
        nameStyle: .system(13, .semibold, .rounded), subStyle: .system(11, .regular, .rounded),
        viewedBG: Color(hex: "1F2839"), hoverBG: Color(hex: "182030"),
        status: StatusColors(approval: Color(hex: "FF7A59"), question: Color(hex: "FFC857"),
                             plan: Color(hex: "A78BFA"), error: Color(hex: "F87171"),
                             done: Color(hex: "4ADE80"), working: Color(hex: "60A5FA"), idle: Color(hex: "5B6478")),
        remote: Color(hex: "2DB5A3"), remoteFill: 0.15)

    static let daylight = Skin(
        id: "daylight", name: "Daylight",
        frameTop: Color(hex: "FBFBF9"), frameBottom: Color(hex: "F0F0EC"),
        cornerRadius: 12, border: Color(hex: "D8D8D2"),
        titleText: Color(hex: "3A3A3C"), titleStyle: .system(12, .semibold, .default),
        text: Color(hex: "1D1D1F"), subText: Color(hex: "6E6E73"), timeText: Color(hex: "8E8E93"),
        nameStyle: .system(13, .medium, .default), subStyle: .system(11, .regular, .default),
        viewedBG: Color(hex: "E6E6E0"), hoverBG: Color(hex: "EEEEEA"),
        status: StatusColors(approval: Color(hex: "E5372B"), question: Color(hex: "D97A00"),
                             plan: Color(hex: "9B4DCA"), error: Color(hex: "E5372B"),
                             done: Color(hex: "1F9D45"), working: Color(hex: "0A6CFF"), idle: Color(hex: "AEAEB2")),
        remote: Color(hex: "0E8A94"), remoteFill: 0.11)

    static let neon = Skin(
        id: "neon", name: "Neon",
        frameTop: Color(hex: "0E0718"), frameBottom: Color(hex: "05020A"),
        cornerRadius: 10, border: Color(hex: "FF2E88", alpha: 0.55),
        titleText: Color(hex: "FF7AC6"), titleStyle: .system(12, .bold, .monospaced),
        text: Color(hex: "F7E9FF"), subText: Color(hex: "B08AD6"), timeText: Color(hex: "7DF9FF"),
        nameStyle: .system(12.5, .semibold, .monospaced), subStyle: .system(10.5, .regular, .monospaced),
        viewedBG: Color(hex: "2A1240"), hoverBG: Color(hex: "1B0B2B"),
        status: StatusColors(approval: Color(hex: "FF2E88"), question: Color(hex: "FFE45E"),
                             plan: Color(hex: "B967FF"), error: Color(hex: "FF2E88"),
                             done: Color(hex: "39FF88"), working: Color(hex: "00F0FF"), idle: Color(hex: "5E4A7A")),
        glow: true, wave: true, remote: Color(hex: "FF9F1C"), remoteFill: 0.15)
}

/// All sizes in points, derived from the skin and the Large setting. The controller uses the
/// same numbers to work out which row the mouse is over, so views must stick to them exactly.
struct Metrics {
    let fs: CGFloat   // font/size scale

    init(skin: Skin, large: Bool) {
        fs = large ? 1.3 : 1
    }

    var width: CGFloat { 320 * fs }
    var pad: CGFloat { 8 * fs }
    var titleH: CGFloat { 30 * fs }
    var rowH: CGFloat { 46 * fs }
    var rowGap: CGFloat { 2 * fs }
    var footerH: CGFloat { 26 * fs }
    var listTop: CGFloat { pad + titleH }

    func height(rows: Int) -> CGFloat {
        let n = CGFloat(max(rows, 1))
        return pad * 2 + titleH + n * rowH + (n - 1) * rowGap + footerH
    }

    func maxRows(fitting h: CGFloat) -> Int {
        let fixed = pad * 2 + titleH + footerH
        // The small nudge keeps an exact fit from rounding down a row (Large sizes aren't whole numbers).
        return max(1, Int((h - fixed + rowGap) / (rowH + rowGap) + 0.001))
    }

    func rowIndex(atY y: CGFloat) -> Int? {
        let r = y - listTop
        guard r >= 0 else { return nil }
        return Int(r / (rowH + rowGap))
    }

    // Peek tabs (shown at the edge while the panel is hidden)
    var peekW: CGFloat { 280 * fs }
    var peekH: CGFloat { 46 * fs }
    var peekGap: CGFloat { 6 * fs }
    var peekPad: CGFloat { 10 }       // room for glow above/below/right
    var peekSway: CGFloat { 12 * fs }
    var peekClose: CGFloat { 36 * fs }   // the × at the right end of a hovered tab
}
