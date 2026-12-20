import CoreGraphics
import Testing
@testable import AgentDock

/// The peek tabs' animation timing, gesture thresholds and layout, and the panel's layout.
struct PeekTests {
    @Test func hoverHoldsTheTabStillAndShowsTheX() {
        var mo = PeekMotion()
        mo.hover("a", 10)
        #expect(mo.swayWeight("a", 10) == 1)
        #expect(mo.swayWeight("a", 10 + PeekMotion.ease) == 0)
        #expect(mo.closeAlpha("a", 10 + PeekMotion.ease) == 1)
        #expect(mo.closeAlpha("b", 11) == 0)
        #expect(mo.fast)
        mo.hover(nil, 20)
        #expect(mo.swayWeight("a", 20) == 0)                     // eases back into its sway
        #expect(mo.swayWeight("a", 20 + PeekMotion.ease) == 1)
        #expect(!mo.fast)
    }

    @Test func letGoShortSpringsBack() {
        var mo = PeekMotion()
        mo.releases["a"] = .init(from: -50, at: 0, out: false)
        #expect(mo.offset("a", 0, width: 280) == -50)
        #expect(mo.offset("a", PeekMotion.slide, width: 280) == 0)
        #expect(mo.heightFactor("a", 0.1) == 1)
        #expect(mo.finished(PeekMotion.slide / 2) == ([], []))
        #expect(mo.finished(PeekMotion.slide).back == ["a"])
    }

    @Test func dismissedSlidesOffThenItsGapCloses() {
        var mo = PeekMotion()
        mo.releases["a"] = .init(from: -100, at: 0, out: true)
        let slid = PeekMotion.slide
        #expect(mo.offset("a", slid, width: 280) == -310)        // fully past the edge
        #expect(abs(mo.opacity("a", slid) - 0.3) < 0.0001)
        #expect(mo.heightFactor("a", slid) == 1)                 // the gap closes only after
        #expect(mo.heightFactor("a", slid + PeekMotion.collapse) == 0)
        #expect(mo.finished(slid).out.isEmpty)
        #expect(mo.finished(slid + PeekMotion.collapse).out == ["a"])
    }

    @Test func pullingRightOnlyGivesALittle() {
        #expect(PeekMotion.stretch(-80) == -80)
        #expect(PeekMotion.stretch(1000) < 10)
        #expect(PeekMotion.stretch(0) == 0)
    }

    @Test func whatCountsAsAFling() {
        let w: CGFloat = 280
        #expect(PeekMotion.isFling(dx: -90, samples: [], now: 0, width: w))                       // far enough
        #expect(!PeekMotion.isFling(dx: -40, samples: [(0.95, -38), (1.0, -40)], now: 1, width: w))  // slow
        #expect(PeekMotion.isFling(dx: -40, samples: [(0.95, -10), (1.0, -40)], now: 1, width: w))   // 600 pt/s
        #expect(!PeekMotion.isFling(dx: -8, samples: [(0.95, 0), (1.0, -8)], now: 1, width: w))      // barely moved
        #expect(!PeekMotion.isFling(dx: -40, samples: [(0.5, -10), (0.6, -40)], now: 1, width: w))   // fast, but a while ago
    }

    @Test(arguments: [false, true]) func peekTabsStackAndHitTest(large: Bool) {
        let m = Metrics(skin: .glass, large: large)
        let layout = PeekLayout(m: m)
        let ids = ["a", "b", "c"]
        let mo = PeekMotion()
        let slots = layout.slots(ids, mo, 0)
        #expect(slots.map(\.top) == [m.peekPad, m.peekPad + m.peekH + m.peekGap, m.peekPad + 2 * (m.peekH + m.peekGap)])
        #expect(layout.height(ids, mo, 0) == 3 * m.peekH + 2 * m.peekGap + 2 * m.peekPad)
        let mid = slots[1].top + m.peekH / 2
        #expect(layout.hit(CGPoint(x: 20, y: mid), ids, mo, 0)?.id == "b")
        #expect(layout.hit(CGPoint(x: 20, y: mid), ids, mo, 0)?.onClose == false)
        #expect(layout.hit(CGPoint(x: m.peekW - 4, y: mid), ids, mo, 0)?.onClose == true)
        #expect(layout.hit(CGPoint(x: 20, y: slots[1].top - m.peekGap / 2), ids, mo, 0) == nil)   // the gap
        #expect(layout.hit(CGPoint(x: m.peekW + 2, y: mid), ids, mo, 0) == nil)
    }

    @Test func aDismissedTabsSlotShrinksAndCantBeClicked() {
        let m = Metrics(skin: .glass, large: false)
        let layout = PeekLayout(m: m)
        var mo = PeekMotion()
        mo.releases["a"] = .init(from: 0, at: 0, out: true)
        let mid = m.peekPad + m.peekH / 2
        #expect(layout.hit(CGPoint(x: 20, y: mid), ["a", "b"], mo, 0.01) == nil)
        let closed = PeekMotion.slide + PeekMotion.collapse
        #expect(layout.slots(["a", "b"], mo, closed)[1].top == m.peekPad)
        #expect(layout.hit(CGPoint(x: 20, y: mid), ["a", "b"], mo, closed)?.id == "b")
    }

    @Test func panelHeightAndRowCountAgree() {
        for skin in [Skin.glass, .neon] {
            for large in [false, true] {
                let m = Metrics(skin: skin, large: large)
                for n in 1...12 {
                    #expect(m.maxRows(fitting: m.height(rows: n)) == n)
                }
                #expect(m.rowIndex(atY: m.listTop - 1) == nil)
                #expect(m.rowIndex(atY: m.listTop + m.rowH / 2) == 0)
                #expect(m.rowIndex(atY: m.listTop + 2 * (m.rowH + m.rowGap) + m.rowH / 2) == 2)
            }
        }
    }

    @Test func largeSizeScales() {
        #expect(Metrics(skin: .glass, large: true).width > Metrics(skin: .glass, large: false).width)
        #expect(Metrics(skin: .glass, large: true).rowH > Metrics(skin: .glass, large: false).rowH)
    }

    @Test func skins() {
        #expect(Set(Skin.all.map(\.id)).count == Skin.all.count)
        #expect(Skin.byID("neon").id == Skin.neon.id)
        // Unknown ids, including the retired retro skins someone may still have saved, fall back to Glass.
        for id in ["no-such-skin", "amp-classic", "y2k-chrome", "bondi"] { #expect(Skin.byID(id).id == Skin.glass.id) }
    }
}
