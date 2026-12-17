# Status Watchr Mac companion

A menu-bar observer for selected Codex Desktop conversations. Requires macOS 14
or newer. The native app retains the established bundle ID,
preferences, Keychain service, queue directories, and loopback hook port 48731 so
an existing 0.1.x installation can upgrade without losing its connection settings.
A new installation starts with a local-server URL and no ingestion credential.

## Installation and updates

Signed native downloads use separate `macos-v<version>` tags in
[GitHub Releases](https://github.com/kylbutlr/status-watchr/releases).
Existing signed installations use Check for
Updates and the signed appcast at `https://statuswatchr.netlify.app/updates/appcast.xml`.
Server/source releases use `v<version>` tags; Mac releases use `macos-v<version>`.
Their version numbers advance independently. Choose the latest release in the
channel you are updating, rather than comparing the server version to the Mac
app's Check for Updates result.

Mac downloads use a local signing certificate for their established update
channel. They are not Developer ID signed or Apple-notarized. A fresh download
may be blocked by Gatekeeper; the signed update feed does not remove that
installation limitation. Do not disable macOS security protections. If macOS
blocks a download, use Apple's
[official installation guidance](https://support.apple.com/en-us/102445) to
decide whether to allow that specific app, or build from the source below.

## Configure your server

Run the standalone server first, then enter its origin and ingestion token from
`data/server-secrets.json` in the companion's settings. The default origin is
`http://127.0.0.1:4288`. Remote origins require HTTPS. Credentials never belong in
URLs, issue reports, or screenshots. The server token is separate from the
optional dashboard password. Start monitoring explicitly.

Return to the dashboard and check the Mac's last check-in before looking for
activity. A connected observer with no recent conversations is different from
an observer that cannot read Codex history. Check the companion's source status
if the dashboard reports that local activity is unavailable. Start a Codex
conversation, then use the dashboard's Watch control if you want alerts for it.
Watching alone does not enable browser notifications.

Recovery intervals, hooks, and experimental question alerts remain configurable.
The observer does not start, resume, answer, or approve agent conversations.
Source availability, completion confirmation, and queued delivery remain distinct.
Phone delivery needs your own HTTPS setup and a physical-device test.

Starting monitoring or resuming after Switchr Off reconciles conversations that
are already in progress, without requiring another hook or state transition.
Discovery combines the 100 most recently updated conversations with every
non-archived, non-review conversation whose latest projected turn is in progress.
Resumed history IDs stay attached to their original conversation. Old orphaned
in-progress turns do not override a newer completed turn.

The first readable scan also restores the latest run for up to ten recently
finished, failed or interrupted conversations. Main conversations take priority
over grouped subtasks. All running conversations remain eligible independently
of this limit. The snapshot keeps original run times and does not send alerts
or reply previews for past work. New completions still follow normal confirmation.

Once uploads are allowed, freshly classified startup rows go ahead of the
backlog. Internal review exclusions still precede replay of older activity.
The dashboard picks up the changes on its next refresh. It orders completed
runs within each status by their actual end time and checks heartbeat age
against observation time so an offline retry cannot make old work look active.

Resume bypasses the heartbeat throttle once, then returns to the configured scan
and heartbeat cadence. Notification confirmation, standby suppression, and retry
rules remain in effect. These reads use local Codex metadata; reconciliation
uploads use the existing authenticated outbox and hosted ingestion path.

## Recovering from an interrupted local scan

If Codex metadata becomes unreadable, Status Watchr keeps the last successful
inventory. The dashboard shows **Last known** and a warning beside the Mac
check-in when it receives the unavailable status. A fresh check-in confirms
the Mac is reporting, even when the agent list may be outdated.

After SQLite reports that it cannot open a file and the matching write-ahead
log is absent, the Mac checks for that file on the five-second local timer.
It retries the database after at most one minute even if the file stays absent.
A manual refresh bypasses the wait. Status Watchr never creates or repairs
the Codex databases.

The first successful scan refreshes active conversations and up to ten recent
conversations. Previously observed runs keep their usual completion checks.
Recovered historical rows do not trigger alerts. The dashboard reflects
recovery on its next refresh.

## Build and verify source

Use the source archive or repository checkout, with Swift 6.2 or newer. The
standalone server archive does not include the Mac source:


```sh
swift test --jobs 2 --package-path apps/macos
swift run --configuration release --package-path apps/macos
```

The foreground source run stops with Ctrl+C. It does not replace an installed
bundle. Source runs use the same app preferences and hook ownership as the signed
app; do not run both observers at once. Test-only fixtures use temporary storage.

See [self-hosting](../../docs/self-hosting.md) and [privacy](../../docs/privacy.md).
