# Security model and trust boundaries

Snapshot: `schoolday@75d625b` (2026-07-08).

The stance, stated up front because everything follows from it: this is a
friction-and-visibility tool, not a fortress. A kid with admin rights and an
afternoon can defeat any single layer. The design goal is that every bypass
path is either blocked cheaply or **detected and reported** — the deterrent
is that attempts are logged and the parent finds out, not that escape is
impossible.

## Tenancy and RLS

Every domain table carries `tenant_id`. Every RLS policy reads `auth.uid()`
against `tenant_memberships`, and kid-scoped data additionally checks
`guardianships`. The only tenant-global tables are reference data
(`state_standards`, `external_providers`). At the snapshot: 46 RLS policies
across 28 tables, pinned by a 36-assertion boundary suite
(`scripts/test-rls-boundary.mjs` in the code repo) covering reads and
cross-tenant writes across 17 tables.

Sensitive writes never hit tables directly. Issuing install tokens,
returning assignments, force-locking a device, changing the YouTube
allowlist, registering push tokens — all go through atomic RPCs so the
durable `audit_log` captures intent and policy logic stays in one place.

Screenshot storage mirrors RLS: per-tenant bucket paths, readable only by
the kid's guardians. Retention defaults to 90 days.

## Device auth: install tokens + per-device keypairs

The agent has no Supabase Auth user, which keeps the kid out of the
password-reset blast radius. Two phases:

1. **Enroll.** The parent issues a one-time `install_token` via RPC (24h
   TTL). The agent generates an Ed25519 keypair locally and calls
   `consume_install_token` with the public key, which binds it to the
   `devices` row and burns the token. A stolen install token is revocable
   without touching the kid's account.
2. **Every subsequent call.** The agent signs the raw request body with its
   private key; edge functions verify via `_shared/verify-device.ts` against
   `devices.public_key`. Timestamp skew bound is 90s; replay protection via
   `device_nonces` with a 3-minute sweep window; per-device rate limits
   calibrated to each endpoint's legitimate cadence (e.g. 30/min for
   `agent-tick`, 3/min for app inventory, a 500/day storage quota on
   screenshot uploads).

The signing key at rest is AES-256-GCM encrypted, with the wrapping key held
in the OS keyring — a kid copying the agent's data directory to another
machine gets ciphertext.

## Extension ↔ agent local trust

The agent's HTTP server on `127.0.0.1:9999` is same-origin-reachable by any
page the kid browses, so without auth a devtools `fetch()` could forge
focus/blur events. The handshake:

1. On install/startup the extension fetches `GET /extension-bootstrap`; the
   agent returns a per-process random secret only when the `Origin` header
   is a `chrome-extension://` / `moz-extension://` origin.
2. The extension holds the secret in `browser.storage.session` (in-memory,
   cleared on browser restart) and attaches it as `X-Extension-Auth` on
   every `/events` POST and `/youtube-allowlist` GET.
3. The agent validates constant-time; agent restart rotates the secret and
   the extension re-bootstraps on the first 401.

Server-side bounds on `/events`: 120 posts/min per agent process, and events
timestamped more than 10 minutes off real time are dropped.

The extension deliberately holds no backend credentials — it can only talk
to the local agent, so decompiling it yields nothing signable.

## Kid popup webview CSP

Parent-controlled data (assignment titles, kid names, push payloads) flows
into the popup's WebView, and the quit-PIN modal raised the stakes: a script
running in the webview could capture the PIN as the parent types it.
`tauri.conf.json` pins a CSP with no `'unsafe-inline'` for scripts,
`object-src 'none'`, and `base-uri 'self'` — an XSS would have to both
inject and find a local host to load its payload from. The one documented
concession is `'unsafe-inline'` on styles for React's inline-style pattern.

## Bypass detection (the "we tell on you" layer)

Each detection writes a `bypass_events` row and fans an alert to every
parent guardian. Kinds shipped: alt-browser launch (killed + logged), VPN
process detected (logged, not killed), blocked-app launch, `/etc/hosts`
modification (SHA-256 integrity watch), DNS-over-HTTPS enabled in the
browser, extension silence (>5 min with an approved browser running),
system-proxy unset, autostart disabled, app-inventory tampering, macOS
Screen Recording permission revocation, agent killed.

Named honest gaps, kept honest on purpose:

- **Extension silence is alert-only in v1.0.** The kid can watch YouTube
  during the silent window; the v1.5 local-proxy fallback closes it at the
  hostname level (403 on YouTube CONNECTs while silent), but that fallback
  is inactive on macOS until a manual admin step and on KDE/XFCE entirely.
- **Per-user proxy config is defeatable by an admin kid** — unset it, point
  it at a dead address, or run a proxy-ignoring browser. Each is a bypass
  event; revert is parenting territory.
- **Name-based app matching loses to renames** — mitigated by SHA-256
  executable fingerprints (partial above 512 MiB) and code-signature
  matching where available; a kid recompiling a binary wins, at which point
  it's a conversation.
- **The process-kill race window is visible** — a Steam splash can flash
  before the kill lands. The popup toast explains what happened instead of
  letting it look like a crash.
- **Self-hosted VPNs escape the known-VPN process list.**
- **Hard power-off, Cmd+Q on the agent (PIN-gated), or removing the agent
  entirely** — surfaced, not prevented.

## Privacy boundary

Screenshot capture and URL timing run only during schoolwork mode. Free-mode
browsing and off-hours activity are not captured — enforced by the agent
simply not running its capture loop outside scheduled school time. For
productization this needs an explicit kid-visible consent flow and a stated
retention policy; for personal use the boundary is the code path.
