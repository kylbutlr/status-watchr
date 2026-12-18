import XCTest
@testable import StatusWatchr

final class MetadataSyncTests: XCTestCase {
    private let server = URL(string: "https://dashboard.test/api/events")!
    private func id(_ index: Int) -> String {
        String(format: "00000000-0000-4000-8000-%012d", index)
    }

    private func temporaryQueue() -> EventOutbox {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return EventOutbox(directory: directory)
    }

    @MainActor func testColdStartAndRestartAtInventoryScale() async throws {
        let queue = temporaryQueue()
        let reviews = Set((1...8517).map(id))
        let sync = MetadataSync(outbox: queue, destination: server)
        try sync.reconcile(reviews: reviews, relationships: [], titles: [])
        XCTAssertEqual(try queue.pending().count, 25)
        var delivered = Set<String>()
        let result = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { body in
            XCTAssertLessThanOrEqual(body.count, 16_384)
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let ids = try XCTUnwrap(event["excludedThreadIds"] as? [String])
            XCTAssertTrue((1...350).contains(ids.count))
            XCTAssertTrue(delivered.isDisjoint(with: ids))
            delivered.formUnion(ids)
            return 202
        }
        XCTAssertNil(result.error)
        XCTAssertEqual(result.sent, 25)
        XCTAssertEqual(delivered, reviews)
        let restart = MetadataSync(outbox: queue, destination: server)
        try restart.reconcile(reviews: reviews, relationships: [], titles: [])
        XCTAssertTrue(try queue.pending().isEmpty)
        try restart.reconcile(reviews: reviews.union([id(0)]), relationships: [], titles: [])
        let only = try XCTUnwrap(queue.pending().first)
        let event = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: only)) as? [String: Any])
        XCTAssertEqual(event["excludedThreadIds"] as? [String], [id(0)])
        XCTAssertEqual(try queue.pending().count, 1)
    }

    @MainActor func testPreservesLifecycleAndMergesLegacyMetadataBeforeReplay() async throws {
        let queue = temporaryQueue()
        let sync = MetadataSync(outbox: queue, destination: server)
        let activity = Data(#"{"title":"Recent","eventType":"local/task/completed","notificationEligible":false}"#.utf8)
        try queue.enqueue(id: "history", body: activity)
        for start in [1, 51, 151, 251] {
            let old = try XCTUnwrap(internalReviewExclusionEvents(ids: Set((start..<(start+100)).map(id))).first)
            try queue.enqueue(id: old.id, body: old.body)
        }
        let oldTitle = try XCTUnwrap(conversationTitleRepairEvents([["id": id(7), "title": "Old"]]).first)
        try queue.enqueue(id: oldTitle.id, body: oldTitle.body)
        let oldLink = try XCTUnwrap(conversationRelationshipEvents([["id": id(7), "parentThreadId": id(8)]]).first)
        try queue.enqueue(id: oldLink.id, body: oldLink.body)
        let titles = [["id": id(7), "title": "Fresh"]]
        let links = [["id": id(7), "parentThreadId": id(9)]]
        try sync.reconcile(reviews: [], relationships: links, titles: titles)
        XCTAssertEqual(try queue.pending().count, 4)
        let original = try queue.pending()
        try sync.reconcile(reviews: [], relationships: [], titles: [])
        XCTAssertEqual(try queue.pending(), original)
        let denied = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { _ in 503 }
        XCTAssertEqual(denied.pending, 4)
        XCTAssertEqual(denied.sent, 0)
        var kinds = [String]()
        let success = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { body in
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let kind = try XCTUnwrap(event["eventType"] as? String)
            kinds.append(kind)
            switch kind {
            case "local/threads/excluded": XCTAssertEqual((event["excludedThreadIds"] as? [String])?.count, 350)
            case "local/threads/relationships": XCTAssertEqual((event["threadRelationships"] as? [[String:String]])?.first?["parentThreadId"], self.id(9))
            case "local/threads/titles": XCTAssertEqual((event["threadTitles"] as? [[String:String]])?.first?["title"], "Fresh")
            case "local/task/completed": XCTAssertEqual(event["notificationEligible"] as? Bool, false)
            default: XCTFail("Unexpected metadata")
            }
            return 202
        }
        XCTAssertEqual(kinds.first, "local/threads/excluded")
        XCTAssertEqual(success.sent, 4)
        let restart = MetadataSync(outbox: queue, destination: server)
        try restart.reconcile(reviews: [], relationships: links, titles: titles)
        XCTAssertTrue(try queue.pending().isEmpty)
        try restart.reconcile(reviews: [], relationships: [["id": id(7), "parentThreadId": id(8)]],
                              titles: [["id": id(7), "title": "Changed"]])
        XCTAssertEqual(try queue.pending().count, 2)
    }

    @MainActor func testOnlySuccessfulRowsSurviveStandbyFailureAndRestart() async throws {
        for stop in [true, false] {
            let queue = temporaryQueue()
            let sync = MetadataSync(outbox: queue, destination: server)
            let reviews = Set((1...351).map(id))
            try sync.reconcile(reviews: reviews, relationships: [], titles: [])
            var first = Set<String>()
            let result = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { !stop || first.isEmpty }) { body in
                if !first.isEmpty { return 503 }
                let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                first = Set(try XCTUnwrap(event["excludedThreadIds"] as? [String]))
                return 202
            }
            XCTAssertEqual(result.sent, 1)
            XCTAssertEqual(result.pending, 1)
            let restart = MetadataSync(outbox: queue, destination: server)
            try restart.reconcile(reviews: reviews, relationships: [], titles: [])
            XCTAssertEqual(try queue.pending().count, 1)
            let retry = await deliverBatch(outbox: queue, metadata: restart, shouldContinue: { true }) { body in
                let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                XCTAssertEqual(Set(try XCTUnwrap(event["excludedThreadIds"] as? [String])), reviews.subtracting(first))
                return 202
            }
            XCTAssertEqual(retry.pending, 0)
        }
    }

    @MainActor func testRefreshDuringDeliveryRebatchesOnlyUnacknowledgedRows() async throws {
        let queue = temporaryQueue()
        let sync = MetadataSync(outbox: queue, destination: server)
        try sync.reconcile(reviews: [id(1)], relationships: [], titles: [])
        try queue.enqueue(id: "older", body: Data(#"{"title":"Backlog"}"#.utf8))
        let first = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { _ in
            try sync.reconcile(reviews: [self.id(1), self.id(2)], relationships: [], titles: [])
            return 202
        }
        XCTAssertEqual(first.sent, 1)
        XCTAssertEqual(first.pending, 2)
        var seen = [String]()
        let next = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { body in
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            seen += event["excludedThreadIds"] as? [String] ?? ["older"]
            return 202
        }
        XCTAssertEqual(next.pending, 0)
        XCTAssertEqual(seen, [id(2), "older"])
    }

    @MainActor func testRestartCanCompactWithoutInventoryAndKeepsUnreadableExclusions() async throws {
        let queue = temporaryQueue()
        for group in [[id(1), id(2)], [id(2), id(3)]] {
            let batch = try XCTUnwrap(internalReviewExclusionEvents(ids: Set(group)).first)
            try queue.enqueue(id: batch.id, body: batch.body)
        }
        let bad = Data("not JSON".utf8)
        try queue.enqueue(id: "codex-exclusion-broken", body: bad)
        try queue.enqueue(id: "backlog", body: Data(#"{"title":"Must wait"}"#.utf8))
        let sync = MetadataSync(outbox: queue, destination: server)
        try sync.prepareForDelivery()
        XCTAssertEqual(try queue.pending().count, 3)
        let result = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { body in
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(event["excludedThreadIds"] as? [String], [self.id(1), self.id(2), self.id(3)])
            return 202
        }
        XCTAssertNotNil(result.error)
        XCTAssertEqual(try Data(contentsOf: queue.directory.appendingPathComponent("codex-exclusion-broken.json")), bad)
        XCTAssertTrue(try queue.pending().contains { $0.lastPathComponent == "backlog.json" })
    }

    @MainActor func testFullQueueRetainsAndDrainsOriginalsWithoutBreakingExclusionOrder() async throws {
        let queue = EventOutbox(directory: temporaryQueue().directory, capacity: 3)
        try queue.enqueue(id: "backlog", body: Data(#"{"title":"Backlog"}"#.utf8))
        for index in 1...2 {
            let report = try XCTUnwrap(internalReviewExclusionEvents(ids: [id(index)]).first)
            try queue.enqueue(id: report.id, body: report.body)
        }
        let sync = MetadataSync(outbox: queue, destination: server)
        XCTAssertThrowsError(try sync.reconcile(reviews: [id(1), id(2)], relationships: [], titles: []))
        XCTAssertEqual(try queue.pending().count, 3)
        var sent = [String]()
        let result = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { body in
            let event = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            sent.append(event["eventType"] as? String ?? "backlog")
            return 202
        }
        XCTAssertEqual(sent, ["local/threads/excluded", "local/threads/excluded", "backlog"])
        XCTAssertEqual(result.pending, 0)
    }

    @MainActor func testQuitBetweenResponsesPersistsOnlyConfirmedMetadata() async throws {
        let queue = temporaryQueue()
        let sync = MetadataSync(outbox: queue, destination: server)
        let reviews = Set((1...351).map(id))
        try sync.reconcile(reviews: reviews, relationships: [], titles: [])
        var calls = 0
        let result = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { _ in
            calls += 1
            if calls == 1 { return 202 }
            try sync.flush()
            let restarted = MetadataSync(outbox: queue, destination: self.server)
            try restarted.reconcile(reviews: reviews, relationships: [], titles: [])
            XCTAssertEqual(try queue.pending().count, 1)
            throw URLError(.cancelled)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(result.sent, 1)
        XCTAssertEqual(result.pending, 1)
    }

    @MainActor func testExpiredCorruptAndDifferentDashboardReceiptsReplaySafely() async throws {
        for scenario in ["expired", "corrupt", "destination"] {
            let queue = temporaryQueue()
            let sync = MetadataSync(outbox: queue, destination: server)
            let rows = [["id": id(1), "title": "Private task"]]
            try sync.reconcile(reviews: [id(2)], relationships: [], titles: rows)
            let sent = await deliverBatch(outbox: queue, metadata: sync, shouldContinue: { true }) { _ in 202 }
            XCTAssertEqual(sent.sent, 2)
            let file = queue.directory.appendingPathComponent("metadata-receipts-v1.plist")
            let bytes = try Data(contentsOf: file)
            for secret in ["Private task", id(1), id(2), server.absoluteString] {
                XCTAssertNil(bytes.range(of: Data(secret.utf8)))
            }
            if scenario == "corrupt" { try Data("broken".utf8).write(to: file) }
            let next = MetadataSync(outbox: queue, destination: scenario == "destination" ? URL(string: "https://other.test/api/events")! : server)
            try next.reconcile(reviews: [id(2)], relationships: [], titles: rows,
                               now: Date().addingTimeInterval(scenario == "expired" ? 8 * 86_400 : 0))
            XCTAssertEqual(try queue.pending().count, 2, scenario)
        }
    }
}
