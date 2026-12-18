# App Switchr integration

Source behavior. Hosted and installed versions must be verified separately during rollout.

## Behavior

The shared switch controls cloud work. A confirmed Off also suspends the Mac's automatic local observation; an unavailable permission preserves local observation so a transient control outage does not silently discard activity. No new credentials are stored in the browser or native client.

- On: fresh permission enables automatic dashboard/settings refresh, Mac uploads and health reports, and scheduled notification delivery/retention. An Off-to-On observation restarts the Mac's local scan and Codex app-server connection, scans immediately, attempts queued delivery, and refreshes the visible dashboard.
- Off: Mac uploads and health reports stop; automatic local database scans, hook processing, and the Codex app-server child process pause; dashboard and notification-settings polling pause. The scheduled notification/retention function returns before opening Neon. The menu-bar app stays open to check permission. Manual Mac refresh can still inspect local state.
- Pending: missing, invalid, expired, or unavailable configured permission pauses automatic cloud work but resumes local observation. Wall-clock and monotonic expiry prevent a sleeping client or clock rollback from extending its lease.
- Manual dashboard refresh, opening notification settings, changing watches, and explicitly requested notification tests remain available. The Mac refresh button refreshes local observations; it does not bypass the cloud gate.
- The browser checks every 30 seconds while visible. While active, the Mac verifies permission at least every 30 seconds through a standalone check or a fresh upload response. During authenticated standby, a fresh matching App Switchr hint can defer a periodic read up to a two-minute maximum between independent checks. Zero seconds of work permission on an Off response still means the switch is off. An active lease never exceeds 60 seconds. Same-Mac App Switchr notifications invalidate the native lease and request fresh authenticated permission. Maximum accepted lease is 60 seconds. Already-started requests can finish.

The minute retry job checks durable notification receipts first. It contacts Switchr only for bootstrap or due work, before opening the database. Standby or an unavailable switch leaves the receipts intact. This preserves delivery timing while eliminating idle switch requests.

The native client uses its existing ingest token to read authenticated `/api/work-state`. The web client uses its existing owner cookie. This endpoint never queries Neon. Automatic event/health uploads are also checked server-side before Neon access; paused uploads receive 503, not an acknowledgment, so the native outbox retains them.

## macOS 1.0.7 upload behavior

The backend reads App Switchr once for each incoming event request or collector health report. A successful response carries that permission in `X-Watchr-Permission` with `Cache-Control: no-store`. The Mac may renew an existing active lease only for the same configuration and revision. It counts elapsed time from the start of the request using wall and uptime clocks. The next check is due by the earlier of 30 seconds from that start or the permission deadline. An explicit control read, local switch change, or stop invalidates older upload replies. Missing headers leave normal polling in place. Off and unavailable states require a fresh control read to resume.

An authenticated `GET /api/work-state` advertises `X-Watchr-Batch: 1`. Only then may the Mac send that header on `POST /api/events` with an `events` array of two to four already queued items. Each event stays within 16 KiB and the entire request within 64 KiB. Single events go immediately. Older clients and servers continue to use individual events.

Each request stays within one delivery phase (verified startup, exclusions, or backlog). The server handles items in order, checking the permission deadline between items. A failed exclusion or cutoff stops the group. A grouped HTTP 202 carries ordered `results` with each event ID and status. The Mac verifies the response before saving receipts or removing unchanged files. Failed and unacknowledged items remain queued. An Off signal stops subsequent requests, while an already submitted group can finish.

## Boundaries

Control reads and scheduled-function invocations still use Netlify resources. Savings are not measured. Existing retention limits remain: at most 5,000 queued files and seven-day local expiry. Events recovered from a confirmed Off interval update the timeline with `notificationEligible: false`, so they do not create catch-up phone alerts. Events already queued before Off retain their existing notification eligibility. Due notification retries resume on the next minute tick, which checks Blobs before Neon. Physical retention resumes in the next six-hour maintenance window. Source capture still depends on the Mac being awake and Status Watchr monitoring being started.

Older native collectors retain/retry rejected uploads but do not suppress the request itself; update the Mac client for full idle-request reduction. A backend outage or deployment missing `/api/work-state` pauses the new native client's delivery until it recovers. Local events stay queued within existing limits. Deploy backend support for `notificationEligible` before distributing the new native observer, or recovered events carrying that field will be rejected.

## Rollout after authorization

1. Deploy the backend and dashboard first. With both optional variables absent, the service returns an active permission to preserve existing operation.
2. Set production-only `APP_SWITCHR_URL=https://kylbutlr-switchr.netlify.app/api/work-state` and secret `APP_SWITCHR_READER_TOKEN` to the existing service reader credential. Configure them together. Never use a VITE prefix or the owner credential. Redeploy to apply them. Partial configuration fails closed.
3. Build a monotonically newer signed Mac release following the repository release process. Verify signature, update feed, and rollback artifact before authorized installation. Do not replace a running app.
4. Verify real On → Off → On with the updated native app and phone dashboard. Confirm no automatic local scans or queue growth while Off, no automatic Neon queries, an immediate scan and queued delivery on On, and no phone alerts for runs completed during Off. Inspect Pending during a temporary service failure without losing queued events.

No migration or new database is required. Turning the integration off means removing both server variables and redeploying; keep the existing local outbox.

## Verification

Automated coverage checks authentication before database access, standby/unavailable/expired permissions, scheduled-maintenance gating, browser activation refresh without repeated transition refreshes, native lease expiry across sleep/clock changes, pausing local scans in confirmed Off, preserving then delivering the same queued event once, and suppressing notifications for recovered Off events. Native UI, real cross-app notification timing, and physical phone notification delivery remain rollout acceptance checks.
