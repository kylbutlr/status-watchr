import XCTest
@testable import StatusWatchr

final class StandbyPollTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 5000)
    private func pulse(_ seconds: Double, _ revision: Int = 5) -> Notification {
        Notification(name: Notification.Name("com.kylbutlr.app-switchr.standby-v1"),
                     object: String(revision), userInfo: ["at": start.timeIntervalSince1970 + seconds])
    }

    func testOnlyVerifiedOffCanDeferAndEverySkipRequiresFreshMatchingEvidence() {
        var poll = StandbyPoll()
        poll.receive(pulse(0))
        XCTAssertFalse(poll.deferPeriodicRead(now: start, uptime: 10))
        poll.reset(standby: 5, now: start, uptime: 10)
        for note in [pulse(-1), pulse(1, 6), pulse(41), pulse(1)] {
            poll.receive(note)
            XCTAssertFalse(poll.deferPeriodicRead(now: start.addingTimeInterval(40), uptime: 50))
        }
        poll.receive(pulse(20))
        XCTAssertTrue(poll.deferPeriodicRead(now: start.addingTimeInterval(30), uptime: 40))
        XCTAssertFalse(poll.deferPeriodicRead(now: start.addingTimeInterval(31), uptime: 41))
        poll.receive(pulse(30))
        poll.reset()
        XCTAssertFalse(poll.deferPeriodicRead(now: start.addingTimeInterval(31), uptime: 41))
    }

    func testStandbyChecksAreBoundedOnBothClocks() {
        var poll = StandbyPoll()
        poll.reset(standby: 5, now: start, uptime: 0)
        poll.receive(pulse(10))
        XCTAssertFalse(poll.deferPeriodicRead(now: start.addingTimeInterval(15), uptime: 120))
        poll.receive(pulse(110))
        XCTAssertFalse(poll.deferPeriodicRead(now: start.addingTimeInterval(120), uptime: 15))
    }

    func testFourthTickChecksEvenWhenPreviousReadFinishedAfterTheTimerStarted() {
        var poll = StandbyPoll()
        poll.reset(standby: 5, now: start, uptime: 0)
        for tick in 1...4 {
            let seconds = Double(tick * 30 - 1)
            poll.receive(pulse(seconds - 1))
            XCTAssertEqual(poll.deferPeriodicRead(now: start.addingTimeInterval(seconds), uptime: seconds), tick < 4)
        }
    }

    func testSteadyStandbyOneHour() {
        var poll = StandbyPoll()
        var reads = 0
        for tick in 0..<120 {
            let t = Double(tick * 30)
            poll.receive(pulse(t - 3))
            let now = start.addingTimeInterval(t)
            if !poll.deferPeriodicRead(now: now, uptime: t) {
                reads += 1
                poll.reset(standby: 5, now: now, uptime: t)
            }
        }
        XCTAssertEqual(reads, 30)
    }
}
