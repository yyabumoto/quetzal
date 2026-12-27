import XCTest
@testable import Quetzal

@MainActor
final class EndFollowingTests: XCTestCase {
    private var following = EndFollowing()
    private var last = ConversationGeometry(offset: 0, end: 0)

    override func setUp() async throws {
        following = EndFollowing()
        last = ConversationGeometry(offset: 0, end: 0)
    }

    /// Whether the conversation scrolls to its end after this change.
    private func move(_ offset: CGFloat, end: CGFloat) -> Bool {
        let new = ConversationGeometry(offset: offset, end: end)
        defer { last = new }
        return following.update(from: last, to: new)
    }

    /// Whether the conversation follows a row added now. Leaves its offset as it is.
    private func followsGrowth() -> Bool { move(last.offset, end: last.end + 60) }

    private func startAtEnd(_ end: CGFloat = 500) {
        XCTAssertFalse(move(end, end: end))
    }

    func testAConversationFollowsFromItsEndOnly() {
        XCTAssertFalse(move(100, end: 500))
        XCTAssertFalse(followsGrowth())
        XCTAssertFalse(move(545, end: 560), "Nothing to scroll while the end is in view.")
        XCTAssertTrue(followsGrowth())
        XCTAssertTrue(followsGrowth(), "Content can grow again before scrolling takes effect.")
        XCTAssertFalse(move(600, end: last.end), "Only growth scrolls.")
    }

    func testANewScrollViewDoesntFollow() {
        startAtEnd()
        let top = ConversationGeometry(offset: 0, end: 900)
        XCTAssertFalse(following.update(from: top, to: top))
        last = top
        XCTAssertFalse(followsGrowth())
    }

    func testBeforeTheFirstLayoutTheEndIsntInView() {
        XCTAssertFalse(ConversationGeometry(offset: 0, end: 0, isLaidOut: false).isAtEnd)
    }

    func testScrollingUpStopsFollowingUntilTheEnd() {
        startAtEnd()
        XCTAssertFalse(move(440, end: 500))
        XCTAssertFalse(followsGrowth())
        XCTAssertFalse(move(545, end: 560))
        XCTAssertTrue(followsGrowth())
    }

    func testRoundingDoesntStopFollowing() {
        startAtEnd(1319.43)
        XCTAssertTrue(move(1319.43, end: 1386))
        XCTAssertFalse(move(1319, end: 1386))
        XCTAssertTrue(followsGrowth())
    }

    func testScrollingUpSlowlyStopsFollowing() {
        startAtEnd()
        XCTAssertTrue(followsGrowth())
        XCTAssertFalse(move(499, end: 560))
        XCTAssertFalse(move(498, end: 560))
        XCTAssertFalse(followsGrowth())
    }

    func testALayoutThatMovesUpAndBackKeepsFollowing() {
        startAtEnd(141)
        XCTAssertTrue(move(141, end: 267))
        XCTAssertFalse(move(213, end: 261))
        XCTAssertFalse(move(141, end: 261))
        XCTAssertFalse(move(213, end: 261))
        XCTAssertFalse(move(213, end: 245))
        XCTAssertTrue(move(213, end: 298))
    }

    func testScrollingBackPartOfTheWayDoesntFollow() {
        for (offset, end) in [(495, 560), (500, 620)] as [(CGFloat, CGFloat)] {
            startAtEnd()
            XCTAssertTrue(followsGrowth())
            XCTAssertFalse(move(440, end: 560))
            if end != 560 { XCTAssertFalse(move(440, end: end)) }
            XCTAssertFalse(move(offset, end: end))
            XCTAssertFalse(followsGrowth(), "\(offset) of \(end)")
        }
    }

    func testShorterContentKeepsFollowing() {
        startAtEnd()
        XCTAssertTrue(move(500, end: 600))
        XCTAssertFalse(move(450, end: 540))
        XCTAssertTrue(followsGrowth())
    }

    func testAnOpenedRowStaysWhereItIs() {
        startAtEnd()
        following.userSetExpanded(true)
        // The end is still in view in the first layouts.
        for end in [505, 518, 700] as [CGFloat] { XCTAssertFalse(move(500, end: end)) }
        XCTAssertFalse(followsGrowth())
        XCTAssertFalse(move(750, end: 760))
        XCTAssertTrue(followsGrowth())
    }

    func testClosingTheRowFollowsAgainOnlyWhereItWasOpened() {
        for (offset, follows) in [(500, true), (501, true), (502, false), (400, false)] as [(CGFloat, Bool)] {
            startAtEnd()
            following.userSetExpanded(true)
            XCTAssertFalse(move(500, end: 700))
            if offset != 500 { XCTAssertFalse(move(offset, end: 700)) }
            following.userSetExpanded(false)
            XCTAssertEqual(followsGrowth(), follows, "\(offset)")
        }
    }

    func testARowOpenedAwayFromTheEndDoesntFollowOnceClosed() {
        startAtEnd()
        XCTAssertFalse(move(300, end: 500))
        following.userSetExpanded(true)
        following.userSetExpanded(true)
        XCTAssertFalse(move(300, end: 700))
        following.userSetExpanded(false)
        XCTAssertFalse(followsGrowth())
        following.userSetExpanded(false)
        XCTAssertFalse(followsGrowth())
    }

    func testAReplyFollowsWhileARowIsOpen() {
        startAtEnd()
        following.userSetExpanded(true)
        XCTAssertFalse(move(500, end: 700))
        following.scrolledToEnd()
        XCTAssertTrue(followsGrowth())
    }

    func testOpeningAndClosingWhereTheEndStaysHidden() {
        // The estimated height of rows can leave 100 points hidden at the end.
        startAtEnd()
        XCTAssertTrue(move(500, end: 600))
        following.userSetExpanded(true)
        XCTAssertFalse(move(500, end: 800))
        following.userSetExpanded(false)
        XCTAssertFalse(move(500, end: 600))
        XCTAssertTrue(followsGrowth())
    }

    func testScrollingUpRightAfterAReplyStopsFollowing() {
        startAtEnd()
        // The reply didn't add a line, so no change of the geometry follows.
        following.scrolledToEnd()
        XCTAssertFalse(move(440, end: 500))
        XCTAssertFalse(followsGrowth())
    }

    func testAReplyBringsTheConversationBack() {
        startAtEnd()
        XCTAssertFalse(move(100, end: 500))
        following.scrolledToEnd()
        XCTAssertTrue(move(100, end: 560))
        XCTAssertFalse(move(545, end: 560))
        XCTAssertTrue(followsGrowth())
        XCTAssertFalse(move(480, end: last.end))
        XCTAssertFalse(followsGrowth())
    }

    func testComingBackFromPastTheEndKeepsFollowing() {
        startAtEnd(329)
        XCTAssertFalse(move(329, end: 223))
        following.scrolledToEnd()
        XCTAssertFalse(move(223, end: 223))
        XCTAssertTrue(followsGrowth())

        startAtEnd(329)
        XCTAssertFalse(move(329, end: 223))
        following.scrolledToEnd()
        XCTAssertFalse(move(223, end: 260))
        XCTAssertTrue(followsGrowth())
    }

    func testAConversationThatFits() {
        XCTAssertFalse(move(0, end: -133))
        following.userSetExpanded(true)
        for end in [-85, 72] as [CGFloat] { XCTAssertFalse(move(0, end: end)) }
        XCTAssertFalse(followsGrowth())

        for closes in [true, false] {
            XCTAssertFalse(move(0, end: -133))
            following.userSetExpanded(true)
            if closes {
                XCTAssertFalse(move(0, end: -85))
                following.userSetExpanded(false)
            } else {
                following.scrolledToEnd()
            }
            XCTAssertTrue(move(0, end: 72))
        }
    }
}
