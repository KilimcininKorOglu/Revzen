import Testing

@testable import RevzenCore

@Suite("DockPress")
struct DockPressTests {
    @Test("A short click runs its action on release, and the press never reaches the Dock")
    func shortClick() {
        var press = DockPress<String>()
        let token = press.began("minimize")
        #expect(press.released() == "minimize")
        #expect(press.handOver(token) == false)
        #expect(press.released() == nil)
    }

    @Test("A held or moved press goes to the Dock with its release, and runs no action")
    func heldPress() {
        var press = DockPress<String>()
        let token = press.began("minimize")
        #expect(press.handOver(token) == true)
        #expect(press.postedPressArrived() == true)
        #expect(press.released() == nil)
    }

    @Test("A release that overtakes the posted press counts as a click, and the Dock sees neither")
    func releaseOvertakesPress() {
        var press = DockPress<String>()
        let token = press.began("minimize")
        #expect(press.handOver(token) == true)
        #expect(press.released() == "minimize")
        #expect(press.postedPressArrived() == false)
    }

    @Test("A late posted press stays away from the Dock during the next click")
    func latePressDuringNextClick() {
        var press = DockPress<String>()
        let first = press.began("minimize")
        _ = press.handOver(first)
        _ = press.released()
        let second = press.began("restore")
        #expect(press.handOver(first) == false)
        #expect(press.postedPressArrived() == false)
        #expect(press.handOver(second) == true)
        #expect(press.postedPressArrived() == true)
    }

    @Test("A press that the Dock got at once is watched until its release, and is never posted")
    func passedPress() {
        var press = DockPress<String>()
        let token = press.passedToDock()
        #expect(press.isPassed(token))
        #expect(press.handOver(token) == false)
        #expect(press.isPassed(token))
        #expect(press.released() == nil)
        #expect(!press.isPassed(token))
        // The next press ends the watch of a press whose release was lost.
        let lost = press.passedToDock()
        _ = press.began("minimize")
        #expect(!press.isPassed(lost))
        #expect(press.released() == "minimize")
    }

    @Test("A press elsewhere ends a click whose release was lost")
    func pressElsewhere() {
        var press = DockPress<String>()
        let token = press.began("minimize")
        _ = press.began(nil)
        #expect(press.handOver(token) == false)
        #expect(press.released() == nil)
    }
}
