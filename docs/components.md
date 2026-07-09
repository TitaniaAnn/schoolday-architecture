# Components as shipped

Snapshot: `schoolday@75d625b` (2026-07-08). Five components, deliberately
separate so each can be replaced without touching the others.

| Component | Lives on | Job |
|---|---|---|
| Native agent | Kid's computer | Per-user service. Owns network policy, kills unapproved browsers and apps, takes screenshots, hosts the kid popup, talks to the backend over a signed channel. |
| Browser extension | Kid's computer (approved browser) | Per-URL filtering, YouTube allowlist enforcement, active-tab focus/blur heartbeats to the local agent. |
| Backend | Supabase | Source of truth for assignments, policies, screenshots, time logs, reports, state standards. |
| Parent app | Parent's phone | Manage policies, live status, screenshot review, reports, alerts. |
| Kid popup | Kid's computer | Today's assignments with links, start/done buttons, mode indicator. Rides on the agent's WebView. |

## Native agent (`agent/`)

Tauri 2: Rust core + React/Vite WebView popup. One binary, no Electron. Runs
as a per-user service (LaunchAgent plist on macOS, autostart registration on
Windows, systemd user unit on Linux) — per-user because the install ceremony
is lighter and the agent only needs to control the kid's own session; a kid
creating a second OS account to escape is a named v2 problem.

What it does:

- **Enrollment**: generates an Ed25519 keypair, redeems a one-time install
  token, binds the public key to its `devices` row. Signs every subsequent
  request body. Signing key is encrypted at rest with AES-256-GCM, wrapped by
  the OS keyring.
- **Agent tick**: one consolidated signed poll every 10s (`agent-tick` edge
  function) returns assignments + app allowlist + YouTube allowlist + pending
  policy pushes, acks the previous tick's pushes, and stamps `last_seen_at`.
- **Mode computation**: schoolwork / free / off-hours, recomputed every
  minute and on every assignment status change. Policy cache is valid for
  24h offline; after that the agent drops to Lockdown (kill non-allowlisted
  apps, empty YouTube allowlist, `force_unlock` can't lift it) until the
  backend is reachable again.
- **App inventory**: periodic enumeration of installed apps (Windows
  registry uninstall keys + `%LOCALAPPDATA%\Programs` scan; macOS
  `/Applications` + `Info.plist` parsing; Linux XDG `.desktop` files),
  reported to `installed_apps` with SHA-256 executable fingerprints so
  rename tricks don't defeat matching. Hashes are partial above 512 MiB —
  a deliberate cost cap, documented in the agent README.
- **Allowlist enforcement**: per-creation-event kill on Windows (WMI
  `Win32_ProcessStartTrace`); 30s sysinfo sweep on macOS + Linux (the
  event-stream equivalents — EndpointSecurity, eBPF — need entitlements or
  root and are out of v1.0 scope). A hardcoded never-kill baseline protects
  OS processes, the agent itself, the approved browser, and accessibility
  tools.
- **Bypass detection**: alt-browser launch, VPN process names, `/etc/hosts`
  mutation, extension silence (>5 min with an approved browser running),
  browser DNS-over-HTTPS, autostart disable, macOS Screen Recording
  permission revocation. Each writes a `bypass_events` row and fans an alert
  to guardians. Watchdog, not fortress.
- **Screenshots**: on assignment lifecycle events and before bypass kills.
  Downsampled to ~1024px, JPEG q70, uploaded to tenant-scoped storage.
  Capture only runs in schoolwork mode — free-mode browsing is deliberately
  not watched.
- **Local HTTP server** on `127.0.0.1:9999`: receives extension focus/blur
  events, serves the cached YouTube allowlist, serves the PAC file for the
  v1.5 proxy fallback. Shared-secret auth (see security-model.md).
- **Local-proxy fallback (v1.5)**: HTTPS-CONNECT proxy on `127.0.0.1:8888`
  scoped by PAC to YouTube hosts only; 403s CONNECTs when the extension has
  been silent >5 min in schoolwork/lockdown mode. System-proxy write is
  automatic on Windows (HKCU AutoConfigURL) and GNOME (gsettings); macOS
  requires a one-time manual `sudo networksetup` step (SMJobBless needs a
  signed helper + Apple Developer account); KDE/XFCE are logged as skipped.

Cross-platform reality: all three OS branches compile via cfg gates from a
Windows host; Windows is fully validated, macOS and Linux have per-OS
real-machine checklists pending in the code repo's `agent/README.md`.

## Browser extension (`extension/`)

Manifest V3, one source tree for Chrome, Edge, and Firefox (a
`globalThis.browser ?? globalThis.chrome` shim per script). Two jobs:

1. **URL-activity reporting.** Active-tab focus/blur transitions POST to the
   agent at `127.0.0.1:9999/events`. The agent computes per-URL
   `foreground_seconds` from the deltas and forwards signed batches to the
   backend. The extension never talks to the backend directly — pulling the
   extension apart yields no signing key, because it doesn't have one.
2. **YouTube allowlist enforcement.** Content script at `document_start`
   covers the page with a full-viewport overlay before any allowlist check
   resolves, closing the SPA-navigation race. `/watch?v=ID` checks video ID
   first, then resolves the channel via YouTube's oEmbed endpoint (no API
   key) for channel-rule checks. Allowed videos get CSS that strips the
   related-videos sidebar and end-screen suggestions. Search, home, feeds,
   shorts, trending are blocked unconditionally. Embeds on third-party sites
   are intercepted via `webRequest`. Allowlist refreshes from the agent every
   minute; an empty list means deny-by-default, which is how agent Lockdown
   reaches all the way into YouTube.

The extension alone is defeatable (install Brave, paste a URL). The agent's
browser-kill layer and the extension-silence alert are the complements; the
three layers together are the enforcement story.

## Backend (`backend/`)

Supabase: Postgres + Auth + RLS + Storage + Realtime. At the snapshot: 58
idempotent migrations, 28 tables, 46 RLS policies, a durable `audit_log`
written by sensitive RPCs, and 12 Deno edge functions.

Schema shape (full DDL in [../schema.sql](../schema.sql), narrative in
[../design.md](../design.md) § "Data model"): tenancy tables (`tenants`,
`tenant_memberships`, `guardianships`), kid/device identity (`kids`,
`devices`, `device_nonces`), policy (`time_blocks`, `allowlists`,
`allowlist_rules`, `youtube_allowlist`, `installed_apps`), schoolwork
(`assignments`, `assignment_links`, `assignment_events`, `manual_hours`),
telemetry (`url_activity`, `bypass_events`, `policy_pushes`), reporting
(`subjects`, `url_subject_rules`, `state_standards`), and notification
plumbing (`alerts`, `parent_devices`).

Edge functions by auth shape:

- **Signed agent** (Ed25519 `X-Signature` over the raw body, verified by
  `_shared/verify-device.ts` with timestamp skew + nonce replay + per-device
  rate limits): `agent-tick`, `agent-bypass-event`, `agent-screenshot-upload`,
  `agent-app-inventory`, `kid-assignment-event`, `url-activity-batch`, plus
  four legacy endpoints superseded by the consolidated `agent-tick` and kept
  deployed for older agent builds.
- **Authenticated JWT** (parent app; RLS does most of the work):
  `send-invitation-email`.
- **Webhook secret** (Postgres trigger via `pg_net`): `dispatch-push` — the
  alerts INSERT trigger fans APNs/FCM pushes to every registered parent
  device, with dead-token GC and a per-tenant 30 alerts/min fanout cap. HTTP
  sends are stubbed pending credentials; the alerts row is the durable
  record.

Conventions that are load-bearing: every domain table carries `tenant_id`;
migrations are idempotent and named after the bug they fix; sensitive writes
(install tokens, assignment returns, force-lock, YouTube allowlist changes,
push registration) go through atomic RPCs so the audit log captures intent.

## Parent app (`parent-app/`)

React 19 + Vite 7 + Supabase JS + React Router 7. One codebase, three
delivery targets: PWA for desktop/web fallback, Capacitor wrap for iOS and
Android. The wrap exists for one reason — reliable APNs/FCM push for bypass
alerts, which Web Push on iOS can't deliver without the add-to-home-screen
failure mode (decided 2026-05-17; React Native explicitly not the path).

Shipped surface: sign-in, household setup, kids, devices + install-token
issuance, assignments, manual hours, reports + CSV export, YouTube allowlist
editor, push-device management, bypass-events feed, realtime alerts banner,
tray-quit PIN setter. The Android Gradle project is committed; `ios/` lands
when Apple Developer enrollment does.

## Kid popup

Rides on the agent's WebView — not a separate install. Mode header in a
parent-chosen color, today's assignments grouped by subject with start/done
buttons (each captures a screenshot), a "what's blocked and why" line, and
toasts when the agent kills a blocked app so the app doesn't just silently
vanish. No logout, no settings, no exit; quitting the agent requires the
parent PIN. Optional manual-hours entry lands as rows requiring parent
verification before counting toward state totals.

## Shared code and tests

`packages/shared/` holds TypeScript types generated from the Postgres schema
(`supabase gen types`) plus cross-runtime modules (YouTube classifier,
URL-to-subject matcher) consumed by the parent app, the extension, and node
tests — the rule matcher is small and load-bearing, so it's the one place
with table-driven unit tests by design.

Test topology: `pnpm test` runs cargo (174 tests) + tsc + deno in CI on every
push. Live-stack suites stay out of CI: the 36-assertion RLS boundary script
needs a local Supabase, the extension-agent handshake script needs the agent
on `:9999`, and seven end-to-end smoke scripts cover the parent + agent
journey, signed ticks with tamper rejection, URL activity with subject
inference, and the YouTube allowlist round-trip.
