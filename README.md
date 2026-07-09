# schoolday-architecture

Architecture subset of [schoolday](../schoolday) — the parental-monitoring +
assignment-tracking tool for homeschool families. This repo carries the design
doc, the schema snapshot, and derived architecture documentation. No code.

The code repo is the source of truth. `design.md` and `schema.sql` here are
copies taken at `schoolday@75d625b` (2026-07-08); the derived docs under
`docs/` summarize what actually shipped as of that commit. When the code
moves, regenerate the copies and re-verify the summaries.

## What the system does

A native agent runs on each kid's computer. A companion browser extension
handles per-URL filtering and YouTube allowlist enforcement. A tray popup
shows the kid today's assignments. While any assignment is unfinished, the
computer is in schoolwork mode: only allowlisted sites and apps are reachable,
YouTube is blocked except parent-approved videos and channels, and assignment
lifecycle events capture screenshots. Time per URL rolls up to subjects for
state hour reporting. The parent monitors and configures everything from a
phone app.

The kid does the actual schoolwork wherever they normally do it — Khan
Academy, IXL, Google Docs, paper. The tool watches, times, blocks
distractions, and gates free time on completion. It is not a curriculum
platform.

## System diagram

```mermaid
flowchart LR
    subgraph kid ["Kid's computer"]
        EXT["Browser extension\n(MV3: Chrome/Edge/Firefox)"]
        AGENT["Native agent\n(Tauri 2, Rust)"]
        POPUP["Kid popup\n(WebView UI on the agent)"]
        EXT -- "focus/blur events\n127.0.0.1:9999\nX-Extension-Auth" --> AGENT
        AGENT -- "YouTube allowlist" --> EXT
        AGENT --- POPUP
    end

    subgraph cloud ["Supabase"]
        EDGE["12 edge functions\n(Deno)"]
        PG["Postgres\n28 tables, 46 RLS policies"]
        STORE["Storage\n(screenshots, tenant-scoped)"]
        RT["Realtime\n(alerts)"]
        EDGE --> PG
        EDGE --> STORE
        PG -- "alerts INSERT trigger\npg_net" --> EDGE
    end

    PARENT["Parent app\n(React/Vite + Capacitor\niOS / Android / web)"]

    AGENT -- "Ed25519-signed requests\n(agent-tick every 10s,\nscreenshots, bypass events,\nurl-activity batches)" --> EDGE
    PARENT -- "Supabase Auth JWT + RLS" --> PG
    RT --> PARENT
    EDGE -- "APNs / FCM push\n(stubbed pending credentials)" --> PARENT
```

Five components, kept deliberately separate so each can be replaced without
touching the others. `docs/components.md` covers each in detail.

## Files

| File | What it is |
|---|---|
| [design.md](design.md) | The full design doc. Load-bearing — read it before reasoning about architecture. Copy of `schoolday/.claude/design.md`. |
| [schema.sql](schema.sql) | Consolidated Postgres schema snapshot. Copy of `schoolday/backend/schema.sql` (regenerated there via `pnpm db:dump`). |
| [docs/components.md](docs/components.md) | The five components as shipped: agent, extension, backend, parent app, kid popup. |
| [docs/security-model.md](docs/security-model.md) | Trust boundaries: tenancy + RLS, device auth, extension-agent handshake, key storage, and the honest threat model. |
| [docs/data-flows.md](docs/data-flows.md) | Runtime flows: enrollment, agent tick, URL activity, mode computation, screenshots, YouTube enforcement layers, alerts and push. |

## Status at the snapshot commit

v1.0 (per design.md § "MVP cut") is structurally complete. The two open items
are the credential-bound APNs + FCM HTTP sends (stubbed pending Apple
Developer enrollment + Firebase service-account JSON) and real-machine
validation of the macOS + Linux agent ports (checklists live in the code
repo's `agent/README.md`).

Test surface at the snapshot: 174 cargo tests, tsc over agent + parent-app +
shared packages, deno tests on the signature-verification and push-dispatch
functions, a 36-assertion multi-tenant RLS boundary suite, and seven
end-to-end smoke scripts against a local Supabase stack.

## Honest framing

The tool raises friction and surfaces intent; it does not stop a determined
kid with admin rights. Software-only kiosk lockdown is defeatable, the
YouTube allowlist has a leaky web fallback, and the app allowlist has a
process-launch race window. These are documented trade-offs, not bugs — the
design's stance is "make bypassing require enough effort that it becomes a
parenting conversation, not a one-click escape." See design.md § "Risks worth
naming."
