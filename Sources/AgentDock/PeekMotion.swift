import CoreGraphics
import Foundation

/// Gesture and animation state for the peek tabs: which tab the mouse is over, a drag or two-finger
/// swipe in progress, and tabs springing back or sliding off the edge. It's all plain time math, so
/// the view (drawing) and the controller (window size, hit-testing) always agree.
struct PeekMotion: Equatable {
    struct Release: Equatable {
        var from: CGFloat   // offset when it was let go
        var at: Double      // when it was let go
        var out: Bool       // true: slide off the edge, close the gap, dismiss; false: spring back
    }

    var hoverID: String?
    var hoverAt: Double = 0
    var overClose = false      // the mouse is on the hovered tab's ×
    var leftID: String?        // the tab the mouse just left, easing back into its sway
    var leftAt: Double = 0
    var dragID: String?
    var dragX: CGFloat = 0
    var releases: [String: Release] = [:]

    static let ease = 0.18, slide = 0.2, collapse = 0.16

    /// Draw at 60 fps while something is moving under the user's hand, 24 otherwise.
    var fast: Bool { hoverID != nil || dragID != nil || !releases.isEmpty }

    mutating func hover(_ id: String?, _ t: Double) {
        guard id != hoverID else { return }
        if let old = hoverID {
            leftID = old
            leftAt = t
        }
        hoverID = id
        hoverAt = t
        if id == nil { overClose = false }
    }

    /// 1 = normal sway, 0 = held fully out (hovered, grabbed or leaving), eased in between.
    func swayWeight(_ id: String, _ t: Double) -> CGFloat {
        if dragID == id || releases[id] != nil { return 0 }
        if hoverID == id { return 1 - smoothstep((t - hoverAt) / Self.ease) }
        if leftID == id { return smoothstep((t - leftAt) / Self.ease) }
        return 1
    }

    func closeAlpha(_ id: String, _ t: Double) -> Double {
        guard hoverID == id, dragID != id, releases[id] == nil else { return 0 }
        return Double(smoothstep((t - hoverAt) / Self.ease))
    }

    /// Sideways offset from the drag, or from the spring-back / slide-out after letting go.
    func offset(_ id: String, _ t: Double, width: CGFloat) -> CGFloat {
        if dragID == id { return dragX }
        guard let r = releases[id] else { return 0 }
        let p = smoothstep((t - r.at) / Self.slide)
        return r.out ? r.from + (-(width + 30) - r.from) * p : r.from * (1 - p)
    }

    /// 1 = full slot; a dismissed tab's slot shrinks to 0 after it has slid away, so the others close up.
    func heightFactor(_ id: String, _ t: Double) -> CGFloat {
        guard let r = releases[id], r.out else { return 1 }
        return 1 - smoothstep((t - r.at - Self.slide) / Self.collapse)
    }

    func opacity(_ id: String, _ t: Double) -> Double {
        guard let r = releases[id], r.out else { return 1 }
        return 1 - 0.7 * Double(smoothstep((t - r.at) / Self.slide))
    }

    /// Releases whose animation has run its course.
    func finished(_ t: Double) -> (out: [String], back: [String]) {
        var out: [String] = [], back: [String] = []
        for (id, r) in releases {
            if r.out, t - r.at >= Self.slide + Self.collapse { out.append(id) }
            if !r.out, t - r.at >= Self.slide { back.append(id) }
        }
        return (out, back)
    }
}

extension PeekMotion {
    /// Pulling right only gives a little (the tab is attached to the edge); pulling left follows the pointer.
    static func stretch(_ dx: CGFloat) -> CGFloat {
        dx > 0 ? 10 * (1 - exp(-dx / 40)) : dx
    }

    /// Let go far enough (30% of the tab), or fast enough (400 pt/s over the last 0.1 s), toward the edge.
    static func isFling(dx: CGFloat, samples: [(t: Double, dx: CGFloat)], now: Double, width: CGFloat) -> Bool {
        if dx < -width * 0.3 { return true }
        let recent = samples.filter { now - $0.t < 0.1 }
        guard let a = recent.first, let b = recent.last, b.t > a.t else { return false }
        return dx < -12 && (b.dx - a.dx) / CGFloat(b.t - a.t) < -400
    }
}

/// Where each peek tab sits in the peek window (measured down from its top), and what's under a point.
/// Shared by the window sizing and hit-testing so they match what's drawn.
struct PeekLayout {
    let m: Metrics

    struct Slot: Equatable {
        var id: String
        var top: CGFloat
        var f: CGFloat   // 1 = full slot; shrinks to 0 while a dismissed tab's gap closes
    }

    func slots(_ ids: [String], _ mo: PeekMotion, _ t: Double) -> [Slot] {
        var y = m.peekPad
        return ids.map { id in
            let f = mo.heightFactor(id, t)
            defer { y += (m.peekH + m.peekGap) * f }
            return Slot(id: id, top: y, f: f)
        }
    }

    func height(_ ids: [String], _ mo: PeekMotion, _ t: Double) -> CGFloat {
        let rows = slots(ids, mo, t).reduce(0) { $0 + (m.peekH + m.peekGap) * $1.f }
        return max(m.peekPad * 2, rows - m.peekGap + m.peekPad * 2)
    }

    /// The tab under a point, and whether the point is on its × (the right end). Tabs already let go don't count.
    func hit(_ p: CGPoint, _ ids: [String], _ mo: PeekMotion, _ t: Double) -> (id: String, onClose: Bool)? {
        guard p.x >= 0, p.x <= m.peekW else { return nil }
        for slot in slots(ids, mo, t) where mo.releases[slot.id] == nil {
            if p.y >= slot.top && p.y < slot.top + m.peekH {
                return (slot.id, p.x >= m.peekW - m.peekClose)
            }
        }
        return nil
    }
}

func smoothstep(_ x: Double) -> CGFloat {
    let p = min(1, max(0, x))
    return CGFloat(p * p * (3 - 2 * p))
}
