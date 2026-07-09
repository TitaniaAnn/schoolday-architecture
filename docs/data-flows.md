# Runtime data flows

Snapshot: `schoolday@75d625b` (2026-07-08). Sequence-level views of the
flows that carry the system. Auth details live in
[security-model.md](security-model.md).

## Enrollment

```mermaid
sequenceDiagram
    participant P as Parent app
    participant B as Supabase
    participant A as Agent

    P->>B: issue_install_token RPC (audit-logged, 24h TTL)
    P-->>A: token handed to the kid's machine out of band
    A->>A: generate Ed25519 keypair<br/>(private key AES-256-GCM at rest, keyring-wrapped)
    A->>B: consume_install_token(token, public_key)
    B->>B: bind public_key to devices row, burn token
    A->>B: all subsequent requests signed over raw body
```

## Agent tick (the heartbeat)

Every 10 seconds the agent makes one consolidated signed call to
`agent-tick`, which replaced four earlier endpoints:

- **returns**: today's assignments, the active mode's app allowlist, the
  YouTube allowlist, pending `policy_pushes`
- **acks**: the previous tick's policy pushes (acked rows are pruned)
- **side effect**: stamps `devices.last_seen_at` — the proof-of-life signal

The response refreshes the agent's local policy cache. Cache TTL is 24h:
within it, backend outages degrade to last-known policy with events queued
for later upload; past it, the agent enters Lockdown (kill non-allowlisted
apps, empty YouTube allowlist, parent `force_unlock` can't lift it) until
connectivity returns.

## Mode computation

Recomputed every minute and on every assignment status change:

| Mode | When | Policy |
|---|---|---|
| Schoolwork | An assignment is unfinished inside its scheduled time block | Block-specific allowlist ∩ assignment domains; YouTube allowlist-only; app allowlist enforced; popup anchored |
| Free | All of today's scheduled assignments done | Parent's free-mode allowlist; YouTube per-kid config; relaxed app list |
| Off-hours | Outside any time block | Free-mode rules + optional time-of-day overrides |
| Lockdown | Policy cache stale >24h | Everything blocked until the backend is reachable |

The correction path: parent returns an assignment ("that screenshot is the
title page — do it again") → status flips to `returned` → next recompute
drops the device back into schoolwork mode and the popup shows the
assignment with the parent's note.

## URL activity → subject hours

```mermaid
sequenceDiagram
    participant E as Extension
    participant A as Agent (127.0.0.1:9999)
    participant B as url-activity-batch (edge fn)
    participant PG as Postgres

    E->>A: POST /events {focus|blur, tab, url, title, ts}<br/>X-Extension-Auth
    A->>A: pair focus→blur deltas into per-URL<br/>foreground_seconds sessions
    A->>B: signed batch of completed sessions
    B->>B: match url_subject_rules by priority<br/>(shared matcher in packages/shared)
    B->>PG: insert url_activity rows with inferred_subject_id
    PG-->>PG: unmatched → "Uncategorized" bucket,<br/>surfaced in reports as a triage prompt
```

Parent overrides on a row become a new rule for the next similar URL;
backfill is configurable and defaults to "from now on" so history doesn't
shift retroactively. Reports aggregate `url_activity` + verified
`manual_hours` into per-subject totals against `state_standards`, with the
behind-schedule calculation (`expected = days_elapsed/total_days ×
required`, 10% tolerance) feeding `behind_state_standard` alerts.

## Screenshot timeline

Triggers: assignment lifecycle events (started / moved_away / returned_to /
finished), bypass events (captured **before** the kill so the parent sees
what was on screen), and parent-requested manual capture. Each capture is
downsampled to ~1024px, JPEG q70, uploaded via the signed
`agent-screenshot-upload` function (20/min, 500/day quota) to a
tenant-scoped storage path, and referenced from an `assignment_events` row —
so a parent reviewing an assignment sees the whole story: started 9:14
(worksheet), moved away 9:18 (block page), returned 9:19, finished 9:42.

## YouTube enforcement, layered

1. **Extension (primary, per-video).** Content script at `document_start`
   overlays the page before any check resolves — the ~5-50ms flicker on
   allowed videos is the accepted price of "kid never sees disallowed
   content." Video ID → allowlist; miss → oEmbed channel resolution →
   channel rules; miss → block page. Search/home/feeds/shorts blocked
   unconditionally. Embeds intercepted via `webRequest`.
2. **Agent browser-kill (covers "just use another browser").** Launch of a
   non-approved browser, or an approved one with no recent extension
   heartbeat, is killed and logged.
3. **Extension-silence alert (v1.0) + local-proxy fallback (v1.5).** Silence
   >5 min with an approved browser running fires `extension_disabled`. The
   v1.5 proxy (PAC-scoped to YouTube hosts, 403 on CONNECT while silent in
   schoolwork/lockdown) converts that window from "we tell on you" to a
   hostname-level block — where system-proxy write has landed (Windows,
   GNOME; macOS pending a manual admin step).

## Alerts and push

```mermaid
sequenceDiagram
    participant A as Agent
    participant EF as agent-bypass-event
    participant PG as Postgres
    participant DP as dispatch-push
    participant P as Parent app

    A->>EF: signed bypass event
    EF->>PG: insert bypass_events + alerts (one per guardian)
    PG->>DP: alerts INSERT trigger → pg_net.http_post<br/>(X-Webhook-Secret)
    DP->>P: APNs (iOS) / FCM (Android) to each parent_devices row<br/>(HTTP send stubbed pending credentials)
    PG-->>P: Realtime subscription → in-app alerts banner
```

The alerts row is the durable record; push is delivery, not truth.
Dead-token GC prunes `parent_devices` rows that providers reject, and a
per-tenant 30 alerts/min fanout cap bounds noisy devices. Alert kinds:
`bypass_attempted`, `schoolwork_complete`, `assignment_returned`,
`behind_state_standard` (a scheduled job runs the behind calculation).
