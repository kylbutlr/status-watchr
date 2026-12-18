# Internal Codex review filtering

Status Watchr observes conversations and normal subagents, not Codex's internal Guardian review threads. A conversation named `Guardian review` remains visible if its metadata identifies it as an ordinary conversation.

## Collection and filtering

The Mac observer classifies reviews from `threads.thread_source = 'guardian_review'` or the structured `source.subagent.other = 'guardian'` value. It never infers the classification from a title or message. Reviews are excluded before the 100-thread discovery limit. Older schemas without either classification field retain their previous behavior, because there is no verified type signal.

Hook events must resolve to an observable local thread before generating activity. Unknown or temporarily unavailable identities wait for history recovery. Review hooks are ignored. Normal subagents remain eligible.

The observer also reads identifiers of classified reviews, including archived ones, to hide activity already uploaded by older builds. It queues authenticated `local/threads/excluded` reports in batches of at most 350 UUIDs through the existing offline outbox. Reports contain only the IDs, a deterministic event ID, and fixed protocol metadata. They contain no review titles, messages, prompts, tool inputs, outputs, or final-reply previews.

Exclusion reports are sent before older queued activity. If classification delivery is rejected, the batch stops so old review activity is not replayed ahead of its exclusion. A failed/offline report remains queued under the existing seven-day outbox rule.

## Metadata delivery in macOS 1.0.6

Before delivery, the Mac combines overlapping exclusion reports, parent links and title repairs with the latest local inventory. The newest known value for each thread wins. Missing rows from a partial inventory stay queued. The Mac writes replacement files before removing superseded reports. If the queue is full it can still deliver the originals. Active runs, completions and attention events stay separate. Verified startup activity retains priority over historical replay.

The Mac keeps hashes of acknowledged entries and their timestamps for the current dashboard in a private receipt file. A successful HTTP response confirms the submitted rows. Failed attempts remain in the queue. Receipt writes happen after each delivery pass and on normal quit. Missing or unreadable receipts cause a safe replay. The cache holds at most 50,000 entries, and entries expire after seven days. Changing the dashboard, parent link or title makes that metadata eligible again. No token, raw title or conversation ID is stored in the receipt file.

The first sync after upgrading can resend previously delivered metadata because earlier versions recorded no durable receipts. A synthetic inventory of 8,517 review IDs needs 25 exclusion reports at the new limit, compared with 86 at the old limit. The same inventory needs no exclusion reports on restart while the receipts are valid. These counts exclude lifecycle events, title repairs and parent links.

## Hosted behavior and retention

Migration 007 adds an ID-only `internal_review_threads` registry. Reports are idempotent. Registered threads are excluded from feed pages, counts, timelines, watch settings, subsequent activity ingestion, and notification dispatch, including already queued notifications. The snapshot revision changes when the registry changes, so a conditional refresh cannot keep the old feed indefinitely.

Already stored session/event history and watch preferences are not deleted by classification. Existing 30-day activity retention still applies. Unsent review notification jobs are canceled atomically with classification, and the dispatcher independently checks exclusions before sending. Exclusion IDs can expire after 37 days only when no corresponding session remains. The Mac's metadata database and review threads are never modified.

The API renews an unchanged exclusion or parent link only when its stored report is older than 28 days. This prevents a seven-day receipt from masking expiration at 37 days. Changed parent links still update immediately. Title and relationship reports retain their 100-row limits and each report remains limited to 16 KiB. The [grouped upload protocol](app-switchr.md#macos-107-upload-behavior) carries up to four reports in a 64 KiB request.

## Rollout

For an existing 1.0.5 installation with migrations 007 and 008, update the API before distributing macOS 1.0.6. The previous API rejects more than 100 exclusions and pauses backlog replay. No new migration is required. Keep the compatible API in place during a client rollback so it can accept larger queued reports.

For a new installation, follow the existing migration sequence.

1. Back up the private database and apply [migration 007](../database/migrations/007_internal_review_exclusions.sql).
2. Deploy the updated API and notification sender.
3. Publish the signed Mac update through the existing release workflow.
4. Let the updated observer report classified IDs. Confirm the live feed and counts no longer include internal reviews, and test one ordinary watched completion on the phone.

Production migration, deployment, and native publication require release approval. Local fixture verification does not establish installed-app or phone behavior. Older Mac builds cannot prevent new review activity on their own; the native update is required for complete filtering.
