import CoreGraphics
import RevzenCore
import Testing

@Suite("PreviewRegion")
struct PreviewRegionTests {
    static let icon = CGRect(x: 480, y: 900, width: 40, height: 40)
    static let wide = CGRect(x: 100, y: 700, width: 800, height: 180)
    static let narrow = CGRect(x: 200, y: 700, width: 600, height: 180)
    /// Over the last tile of the wide panel, outside the narrow one.
    static let edge = CGPoint(x: 880, y: 720)

    @Test("The icon, the panel and the gap between them keep the preview; a point outside ends it")
    func keepsOverIconAndPanel() {
        var region = PreviewRegion()
        let inside = [CGPoint(x: 500, y: 920), CGPoint(x: 500, y: 890), CGPoint(x: 210, y: 720)]
        let held = inside.map { region.holds($0, icon: Self.icon, panel: Self.narrow) }
        #expect(held == [true, true, true])
        let outside = region.holds(Self.edge, icon: Self.icon, panel: Self.narrow)
        #expect(!outside)
    }

    @Test("After a window closes at the edge, the pointer that the smaller panel left behind keeps the preview")
    func keepsAfterClose() {
        var region = PreviewRegion()
        region.panelShrank(from: Self.wide)
        let left = region.holds(Self.edge, icon: Self.icon, panel: Self.narrow)
        #expect(left)
        let away = region.holds(CGPoint(x: 950, y: 720), icon: Self.icon, panel: Self.narrow)
        #expect(!away)
    }

    @Test("Once the pointer is back over the panel, the old frame no longer counts")
    func oldFrameEnds() {
        var region = PreviewRegion()
        region.panelShrank(from: Self.wide)
        let back = region.holds(CGPoint(x: 500, y: 750), icon: Self.icon, panel: Self.narrow)
        #expect(back)
        let edge = region.holds(Self.edge, icon: Self.icon, panel: Self.narrow)
        #expect(!edge)
    }
}
