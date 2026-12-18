import Foundation
import CryptoKit

/// Titles are display metadata, never inferred from conversation contents.
func activityTitle(_ candidates: String?...) -> String {
    let title = candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty } ?? "Untitled task"
    // The hosted contract counts UTF-16 units, not Swift grapheme clusters.
    var result = ""
    var length = 0
    for character in title {
        let part = String(character)
        guard length + part.utf16.count <= 500 else { break }
        result += part
        length += part.utf16.count
    }
    return result.isEmpty ? "Untitled task" : result
}

func preparedEventBody(_ original: Data) throws -> Data {
    guard var event = try JSONSerialization.jsonObject(with: original) as? [String: Any],
          let title = event["title"] as? String else { throw CocoaError(.fileReadCorruptFile) }
    event["title"] = activityTitle(title)
    return try JSONSerialization.data(withJSONObject: event)
}

func deliveryRejectionMessage(_ status: Int) -> String {
    switch status {
    case 401, 403: "Delivery authentication rejected (HTTP \(status)). Events are saved locally. Check the saved ingest token."
    case 400, 422: "Event rejected or storage unavailable (HTTP \(status)). Kept locally for retry; other events can continue."
    case 413: "Event too large (HTTP 413). Kept locally for review; other events can continue."
    case 429: "Server rate limit reached (HTTP 429). Events are saved locally and will retry."
    case 500...599: "Server unavailable (HTTP \(status)). Events are saved locally and will retry."
    default: "Delivery rejected (HTTP \(status)). Events are saved locally; check the server configuration."
    }
}

struct DeliveryBatchResult {
    var sent = 0
    var pending = 0
    var error: String?
}

/// In-memory identity only, never written to the activity journal.
@MainActor final class DeliveryAttempts {
    private var attempted: [URL: SHA256.Digest] = [:]
    func retain(_ files: [URL]) { let paths = Set(files); attempted = attempted.filter { paths.contains($0.key) } }
    func begin(_ file: URL, original: Data) -> Bool {
        let digest = SHA256.hash(data: original)
        let retry = attempted[file].map { Array($0) == Array(digest) } ?? false
        attempted[file] = digest
        return retry
    }
    func completed(_ file: URL) { attempted.removeValue(forKey: file) }
}

private struct EventIdentity: Decodable { let eventId: String }

private struct PendingUpload {
    let file: URL
    let original: Data
    let body: Data
    var id: String { file.deletingPathExtension().lastPathComponent }
    var exclusion: Bool { id.hasPrefix("codex-exclusion-") }

    static func envelope(_ items: [Self]) -> Data {
        var body = Data(#"{"events":["#.utf8)
        for (index, item) in items.enumerated() {
            if index > 0 { body.append(44) }
            body.append(item.body)
        }
        body.append(contentsOf: "]}".utf8)
        return body
    }

    private struct Reply: Decodable {
        struct Item: Decodable { let eventId: String; let status: Int }
        let results: [Item]
    }

    static func statuses(_ response: Data, for items: [Self]) throws -> [Int] {
        let results = try JSONDecoder().decode(Reply.self, from: response).results
        // Only a cutoff or failed exclusion may terminate an ordered reply early.
        guard let last = results.last, results.count <= items.count,
              results.count == items.count || last.status == 503 || (items[0].exclusion && last.status == 400),
              zip(results, items).allSatisfy({ $0.eventId == $1.id && [202, 400, 503].contains($0.status) }),
              results.dropLast().allSatisfy({ $0.status == 202 || (!items[0].exclusion && $0.status == 400) })
        else { throw URLError(.badServerResponse) }
        return results.map(\.status)
    }
}

/// Transport is injectable so recovery uses the same path in offline tests and the app.
@MainActor
func deliverBatch(outbox: EventOutbox, metadata: MetadataSync? = nil, startupIDs: Set<String> = [],
                  shouldContinue: () -> Bool, diagnostics: DiagnosticHistory? = nil, attempts: DeliveryAttempts? = nil,
                  sendGroup: (@MainActor (Data) async throws -> (Int, Data))? = nil,
                  send: (Data) async throws -> Int) async -> DeliveryBatchResult {
    var result = DeliveryBatchResult()
    do {
        try metadata?.prepareForDelivery()
        // Only freshly classified, non-review startup rows may jump the backlog.
        // Exclusion reports still gate all previously queued activity.
        var startup = [URL](), exclusions = [URL](), backlog = [URL]()
        for file in try outbox.pending() {
            if file.lastPathComponent.hasPrefix("codex-exclusion-") { exclusions.append(file) }
            else if startupIDs.contains(file.deletingPathExtension().lastPathComponent) { startup.append(file) }
            else { backlog.append(file) }
        }
        let generation = metadata?.generation
        let files = startup + exclusions + backlog
        attempts?.retain(files)
        let boundaries = [startup.count, startup.count + exclusions.count, files.count]
        var remaining = files.prefix(50)
        delivery: while !remaining.isEmpty {
            guard shouldContinue(), metadata?.generation == generation else { break }
            var items = [PendingUpload]()
            var bytes = 13 // {"events":[]} plus one byte reserved per separator below
            // Never cross a startup/exclusion/backlog barrier in one HTTP request.
            let boundary = boundaries.first { $0 > remaining.startIndex } ?? remaining.endIndex
            let limit = sendGroup == nil ? 1 : min(4, boundary - remaining.startIndex)
            for file in remaining.prefix(limit) {
                do {
                    let original = try Data(contentsOf: file)
                    let body = try preparedEventBody(original)
                    let item = PendingUpload(file: file, original: original, body: body)
                    let canGroup = limit > 1 && body.count <= 16_384 && bytes + body.count + 1 <= 65_536 &&
                        (try? JSONDecoder().decode(EventIdentity.self, from: body))?.eventId == item.id
                    if !canGroup && !items.isEmpty { break }
                    items.append(item)
                    bytes += body.count + 1
                    if !canGroup { break }
                } catch {
                    if !items.isEmpty { break }
                    diagnostics?.record(.delivery, category: .localStorage, queued: files.count - result.sent)
                    if file.lastPathComponent.hasPrefix("codex-exclusion-") {
                        result.error = "Internal review exclusions are unreadable. Activity replay is paused; diagnostics are available."
                        break delivery
                    }
                    result.error = "Unreadable queued event kept locally for review; other events can continue."
                    remaining = remaining.dropFirst()
                    continue delivery
                }
            }
            guard shouldContinue(), !items.isEmpty else { break }
            remaining = remaining.dropFirst(items.count)
            var retry = false
            for item in items {
                if attempts?.begin(item.file, original: item.original) == true { retry = true }
            }
            let statuses: [Int]
            do {
                statuses = try await ConnectionContext.$retry.withValue(retry) {
                    if items.count > 1, let sendGroup {
                        let (status, response) = try await sendGroup(PendingUpload.envelope(items))
                        if status != 202 {
                            guard !(200..<300).contains(status) else { throw URLError(.badServerResponse) }
                            return [status]
                        }
                        return try PendingUpload.statuses(response, for: items)
                    }
                    return [try await send(items[0].body)]
                }
            } catch {
                diagnostics?.record(.delivery, category: DiagnosticHistory.category(for: error), queued: files.count - result.sent)
                result.error = "Delivery unavailable. Events are saved locally and will retry."
                break
            }
            for (item, status) in zip(items, statuses) {
                guard (200..<300).contains(status) else {
                    result.error = deliveryRejectionMessage(status)
                    diagnostics?.record(.delivery, category: .http, httpStatus: status, queued: files.count - result.sent)
                    if item.exclusion {
                        result.error = "Internal review exclusions rejected (HTTP \(status)). Activity replay is paused; check the server update."
                        break delivery
                    }
                    if statuses.count == items.count && [400, 413, 422].contains(status) { continue }
                    break delivery
                }
                if let generation {
                    metadata?.acknowledge(id: item.id, body: item.original, sentGeneration: generation)
                }
                // Never erase a newer heartbeat that arrived while this upload was in flight.
                if (try? Data(contentsOf: item.file)) == item.original { try FileManager.default.removeItem(at: item.file) }
                attempts?.completed(item.file)
                result.sent += 1
            }
        }
        result.pending = try outbox.pending().count
        // An empty queue or stopped batch does not prove that transport recovered.
        if result.error == nil && result.sent > 0 { diagnostics?.success(.delivery, queued: result.pending) }
    } catch {
        result.error = "Delivery unavailable. Events are saved locally and will retry."
        result.pending = (try? outbox.pending().count) ?? 0
        diagnostics?.record(.delivery, category: .localStorage, queued: result.pending)
    }
    do { try metadata?.flush() }
    catch {
        diagnostics?.record(.delivery, category: .localStorage, queued: result.pending)
        result.error = result.error ?? "Could not save metadata receipts. Some metadata may be sent again."
    }
    return result
}
