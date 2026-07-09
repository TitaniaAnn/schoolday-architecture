<!-- Carved out of schoolday/.claude/design.md at schoolday@75d625b on 2026-07-08.
     The copy in the code repo is the source of truth; regenerate this file from
     there rather than editing it here. -->

# Schoolday — design doc

Repo: `schoolday`. Marketing site (when it lands): `schoolday-web`. Architecture-subset repo (if it gets carved out): `schoolday-architecture`.

This is a rewrite. The earlier version was a full homeschool platform with assignments, embeds, walled-garden student client, the works. The realistic pain point is narrower: kids skip their schoolwork to watch YouTube, and parents need both a way to enforce focus and a clean record of hours studied per subject for state reporting. This tool does that.

Audience: Cynthia. Personal use first; productize later. Data model and tenancy are designed so the productize step is config + an invite flow, not a rewrite.

---

## At a glance

A native service runs on each kid's computer. A companion browser extension handles per-URL filtering and YouTube allowlist enforcement. A small popup on the kid's computer shows today's assignments with their links. While any assignment is unfinished, the computer is in **schoolwork mode** and only allowlisted sites are reachable; YouTube is blocked except for parent-approved videos and channels. Starting, finishing, and walking away from an assignment all capture a screenshot for parent review. Time on each URL is recorded and rolled up to subjects via a parent-managed mapping. The parent phone app shows live status, screenshots, and a reports screen with exports of subject hours by year/month for state filing. State hour standards are configurable; if a kid is behind, the parent gets a notice.

The kid does their actual schoolwork wherever they normally do it — Khan Academy, IXL, Google Docs, a math worksheet PDF, a physical book. The tool watches, times, blocks distractions, and gates free time on completion. It is not a curriculum platform.

## Goals

End-to-end flow for one parent and one or more kids on one or more devices, where the parent can build a daily assignment list, set the URL allowlist and time blocks, get screenshots and time logs back, and export the kind of subject-hour totals a state asks for at the end of a school year. Make staying on task the path of least resistance for the kid; make bypassing the tool require enough effort that it becomes a parenting conversation, not a one-click escape.

## Non-goals

Not a curriculum platform. Not a grading engine. Not a content host. Not a courtroom-grade legal compliance tool — state hour standards are surfaced for awareness, with a disclaimer. Not a defense against an adversarial nation-state, or against a determined teenager with admin rights and an afternoon. The tool raises friction; it does not replace supervision.

---

## Components

Five pieces, kept deliberately separate so each one can be replaced without touching the others.

| Component | Lives on | Job |
|---|---|---|
| Native agent | Kid's computer | Runs as a system service. Owns network policy, blocks unapproved browsers, takes screenshots, hosts the kid popup, talks to the backend. |
| Browser extension | Kid's computer (in approved browser) | Per-URL filtering, YouTube allowlist enforcement, sends active-tab URL/title heartbeats to the local agent. |
| Backend | Cloud | Source of truth for assignments, policies, screenshots, time logs, reports, state standards. Pushes policy to agents; receives heartbeats. |
| Parent app | Parent's phone | Manage policies, see live status, review screenshots, run reports, get alerts. |
| Kid popup | Kid's computer (tray UI on the agent) | Today's assignments with links, "starting / done" buttons, mode indicator. |

Locked stack: Tauri 2 for the native agent + kid popup (one Rust binary, cross-platform tray, native screenshot APIs, system service install via the Tauri updater + auto-launch plugins). Browser extension as a Manifest V3 cross-browser package (Chrome, Edge, Firefox via WebExtensions). Backend on Supabase (Postgres + Auth + RLS + Storage + Realtime). Parent app as a React/Vite codebase wrapped with Capacitor for iOS + Android (same `src/` ships to web + iOS + Android) — see the "Open questions" entry below for the 2026-05-17 decision and the push-reliability driver.

Why Tauri over Electron for the agent: smaller binary, real Rust for the network/screenshot/process work, mature system tray and auto-launch plugins, and the WebView UI for the popup is fine for the few screens it needs. Electron would also work; pick Tauri because the agent does enough native-OS work that you'll want Rust anyway.

---

## Modes and the gating logic

The kid's computer is always in exactly one of three modes:

**Schoolwork mode.** At least one assignment is unfinished and inside its scheduled window. Network policy is the per-time-block allowlist intersected with assignment-specific allowed domains. YouTube is blocked except for the allowlist of approved video IDs and channels. The installed-app allowlist is in force — Steam, Minecraft, Roblox, Discord, and any other app the parent hasn't explicitly allowed for schoolwork get killed on launch. Non-approved browsers are blocked from launching. The kid popup is anchored visible.

**Free mode.** All of today's scheduled assignments are marked done by the kid (with parent-verifiable screenshots). Network policy is the parent's free-mode allowlist (which can be "everything" or "everything except adult sites" or wherever the parent draws the line). YouTube is allowlist-only, allowlist-with-channel-rules, or unrestricted, configurable per kid. The installed-app allowlist relaxes to the free-mode list, which can be "everything" or a separate restricted set ("games yes, Discord no").

**Off-hours mode.** Outside any scheduled time block. Default is free mode rules with optional time-of-day overrides (no internet after 9pm, etc.).

Mode transitions are computed by the agent every minute and on every assignment status change. The transition logic is straightforward but has one nuance worth nailing down: if a kid marks an assignment done and the parent later un-marks it ("that screenshot is just the title page, do it again"), the computer drops back into schoolwork mode and the kid sees the assignment back in the popup with a parent note. This is the correction path, and it should feel like a teacher handing back an assignment, not a punishment.

Time blocks are first-class. The parent defines a weekly schedule (Mon-Fri 9am-3pm = "school hours") and assigns time blocks to kids. A given block has its own allowlist and its own assignment set. Outside any block, the computer is in off-hours mode regardless of assignment state. This is what stops the agent from blocking YouTube on a Saturday morning because the kid hasn't done Friday's math.

---

## Data model

```
tenants            (id, name, owner_user_id, created_at)
users              (id, email, display_name, kind)         -- kind in (parent, teacher, kid)
tenant_memberships (tenant_id, user_id, role)
kids               (id, tenant_id, name, dob, grade_level, state_code, settings_jsonb)
guardianships      (kid_id, user_id, kind)                  -- parent | teacher | observer
devices            (id, tenant_id, kid_id, name, platform, agent_version,
                    last_seen_at, install_token, public_key)

time_blocks        (id, tenant_id, kid_id, name, weekday_mask, start_local, end_local,
                    timezone, allowlist_id)
                    -- weekday_mask is a 7-bit field, Mon=bit0
allowlists         (id, tenant_id, name, mode_kind, rules_jsonb)
                    -- mode_kind in (schoolwork, free, off_hours)
allowlist_rules    (id, allowlist_id, kind, pattern, decision)
                    -- kind in (domain, domain_glob, url_regex,
                    --          app_bundle_id, app_path, app_signature, app_name)
                    -- decision in (allow, block)
                    -- multi-kind on apps lets one rule match across OSes:
                    --   bundle_id "com.valvesoftware.steam" (macOS)
                    --   app_path  "C:\Program Files (x86)\Steam\steam.exe" (Windows)
                    --   app_name  "steam" (linux fallback, loose match)

installed_apps     (id, tenant_id, device_id, bundle_id, executable_path,
                    display_name, publisher, version, icon_path,
                    first_seen_at, last_seen_at)
                    -- agent inventories installed apps and reports them
                    -- parent picks from this list when editing allowlists,
                    -- instead of typing paths and bundle IDs by hand

subjects           (id, tenant_id, name, color)
url_subject_rules  (id, tenant_id, kid_id, kind, pattern, subject_id, priority)
                    -- maps URLs/domains to subjects for time aggregation

assignments        (id, tenant_id, kid_id, subject_id, time_block_id,
                    title, body_md, due_date, status,
                    estimated_minutes, sort_index)
                    -- status in (pending, in_progress, done, returned)
assignment_links   (id, assignment_id, url, label)

assignment_events  (id, tenant_id, assignment_id, kid_id, kind, occurred_at,
                    screenshot_path, active_url, active_app, agent_device_id)
                    -- kind in (started, moved_away, returned_to, finished,
                    --          parent_returned, parent_approved)

url_activity       (id, tenant_id, kid_id, device_id, url, host, title,
                    started_at, ended_at, foreground_seconds, backgrounded,
                    inferred_subject_id)
                    -- one row per continuous foreground session on a URL

manual_hours       (id, tenant_id, kid_id, subject_id, occurred_on,
                    minutes, note, attachment_path,
                    entered_by_user_id, verified_by_user_id, verified_at)

youtube_allowlist  (id, tenant_id, kid_id, kind, value, label)
                    -- kind in (video_id, channel_id, channel_handle, playlist_id)

state_standards    (id, state_code, grade_band, subject_name, hours_per_year,
                    source_url, last_verified_at)
                    -- public reference table; admins write

policy_pushes      (id, tenant_id, device_id, policy_jsonb, pushed_at, acked_at)
                    -- audit trail of policy changes sent to the agent

bypass_events      (id, tenant_id, device_id, kid_id, kind, occurred_at, payload_jsonb)
                    -- kind in (vpn_detected, alt_browser_launched, blocked_app_launch,
                    --          dns_override, extension_disabled, agent_killed,
                    --          hosts_modified, app_inventory_tampered)

alerts             (id, tenant_id, recipient_user_id, kind, payload_jsonb,
                    seen_at, acted_at)
                    -- kind in (schoolwork_complete, behind_state_standard,
                    --          bypass_attempted, assignment_returned, ...)
```

Notes worth flagging:

`assignment_events` is the screenshot timeline. Every started/moved_away/returned_to/finished gets a row with a screenshot path. The parent reviewing an assignment sees the whole sequence: started at 9:14 (screenshot of the math worksheet), moved away at 9:18 (screenshot of YouTube — but YouTube was blocked, so screenshot of the block page), returned at 9:19 (screenshot of math worksheet), finished at 9:42. The story of the work is recoverable.

`url_activity` is the URL-level time log. The browser extension reports `(url, title, foregrounded, backgrounded)` events; the agent batches them and writes them up. `inferred_subject_id` is set by matching against `url_subject_rules` at write time; the parent can override on a row with a manual edit, which becomes a new override rule the next time a similar URL shows up.

`youtube_allowlist` is intentionally not part of `allowlists.rules_jsonb` because YouTube enforcement happens inside the browser extension, not at the network layer, and it has its own data shape (per-video vs per-channel vs per-playlist).

`bypass_events` is the audit log that powers the parent alert "Lily tried to launch Firefox at 10:23." This is what makes the tool's friction visible — both as deterrence (the kid knows attempts are logged) and as a parenting input.

Migration naming follows the existing convention: idempotent, named after the bug being fixed when the migration was needed (e.g. `fix_url_activity_dedup_on_resume`, not `add_unique_constraint`).

---

## Auth and RLS

Supabase Auth with email/password for parents and teachers. Kid accounts are special — they don't typically log into the parent app or the backend directly. Each kid has a `users` row with `kind=kid`, a `kids` row, and one or more `devices` rows. The agent on a device authenticates with a long-lived `install_token` issued during install and a per-device public key (the agent generates a keypair, sends the public key during install, signs heartbeats with the private key). This keeps the kid out of the password-reset blast radius and means a stolen install token can be revoked without touching the kid's account.

RLS: every domain table carries `tenant_id`, every policy reads `auth.uid()` against `tenant_memberships` and (for kid-scoped data) `guardianships`. Sensitive operations — issuing a new install token, returning an assignment, force-locking a device, changing the YouTube allowlist — go through atomic RPCs so the audit log captures intent.

---

## The hard parts

### YouTube allowlist enforcement

The hard part of the spec. The honest position is that YouTube doesn't offer a "this kid can only watch these videos" API and any mechanism we build is going to be a layered defense rather than a single switch.

The mechanism is the browser extension. On every navigation to `youtube.com`, the extension inspects the URL:

`/watch?v=ID` is checked against `youtube_allowlist` for `video_id=ID` first. On miss, the extension hits YouTube's oEmbed endpoint (`/oembed?url=...`) to resolve the video's channel — same-origin, no API key — and re-checks against `channel_id` / `channel_handle` rules. If allowed, the extension also injects CSS that hides the related-videos sidebar, the end-screen suggestions overlay, and the channel/home links in the masthead, so the kid lands in a single-video view with no obvious next-click. If not allowed, the extension navigates back to the schoolwork-mode block page.

The content script runs at `document_start` and covers the page with a full-viewport overlay BEFORE awaiting the allowlist storage read OR the oEmbed round-trip. This closes the race a kid would otherwise see during YouTube's SPA navigation (click a video in the sidebar → YouTube renders the new video page → the extension's re-check eventually decides → block). The tradeoff: the fast path (video already on the allowlist) briefly shows the "checking…" overlay for ~5-50ms before fading — a small flicker on SPA navs, accepted to keep "kid never sees disallowed content" as the firm contract.

`/c/HANDLE`, `/@HANDLE`, `/channel/ID`, `/playlist?list=ID` are checked against the channel/playlist allowlist; allowed channels show only their video list, blocked channels show the block page.

`/results` (search), `/`, `/feed/...`, `/shorts`, `/trending`, `/gaming`, etc. are blocked unconditionally. There is no read of search results, ever. The kid cannot search for a video; they can only watch ones the parent has approved.

Embedded YouTube on third-party sites (`youtube.com/embed/ID` in an iframe) is intercepted via the extension's `webRequest` API. Same allowlist check.

The browser extension is not enough by itself — a kid could just install Brave, paste a YouTube URL, and watch. The native agent's job is to block any browser that doesn't have the extension installed and registered. On launch of a process matching a browser bundle ID / executable, the agent checks: is this an approved browser, does the agent have a recent heartbeat from its extension on this device? If no, the process is killed and a `bypass_events` row is written. The approved-browser list is parent-configurable; default is one browser only (Chrome or Firefox or Edge), so the kid can't bounce between browsers to escape extension blocking.

Extension-disabled handling (v1.0): when the extension goes silent for more than 5 minutes AND an approved browser is running, the agent fires an `extension_disabled` bypass event so the parent gets an alert. The kid can watch YouTube during this window — there is no active block here in v1.0, just the alert. The honest framing is "we tell on you" rather than "we stop you" for this specific bypass.

Local-proxy fallback (v1.5): the agent runs a small HTTPS-CONNECT proxy on `127.0.0.1:8888` and serves a PAC file at `http://127.0.0.1:9999/pac.js` that routes only `*.youtube.com`, `*.googlevideo.com`, and `youtu.be` / `*.youtu.be` through the proxy — everything else stays DIRECT. The OS proxy resolver is pointed at the PAC at first agent run. When the proxy receives a CONNECT in schoolwork or lockdown mode AND the extension has been silent for more than 5 minutes, it returns `403 Forbidden` instead of opening the tunnel. Free + off-hours mode pass everything through — the schoolwork-only restriction is the whole point. HTTPS-CONNECT means hostname-level granularity (no CA install, no MITM, no per-URL filtering on encrypted bodies); per-video allowlisting stays the extension's job, and when the extension comes back the per-video logic takes over again.

Per-platform system-proxy configuration status:
- **Windows**: full — `HKCU\Software\...\Internet Settings\AutoConfigURL` per-user write, no admin needed. `InternetSetOption` cache-refresh so running browsers reload without restart.
- **Linux (GNOME)**: full — `gsettings set org.gnome.system.proxy mode 'auto'` + `autoconfig-url`. Non-GNOME desktops (KDE Plasma, XFCE) get a `system_proxy_skipped` log line; KDE kioslaverc + the `~/.profile` env-var question are tracked as TODO.md sub-followups.
- **macOS**: partial — read + backup-capture active (so the watcher detects bypass), but the privileged `sudo networksetup -setautoproxyurl <service>` write is logged as a `system_proxy_admin_command_pending` event the parent runs manually. Apple's modern privileged-task API (SMJobBless) needs a signed helper bundle + Apple Developer account; the osascript-with-admin-privileges shortcut is tracked as a TODO.md sub-followup.

Per-user only means a kid with admin rights can defeat this: unset the OS proxy via Control Panel / System Settings, point the AutoConfigURL at a dead address, or run a browser that bypasses system proxy entirely. Each of those is a `bypass_event` (`system_proxy_unset` for the first two, `alt_browser_launched` for the third). The parent finds out — revert is parenting territory, not engineering. This matches the rest of the design's "raise friction, surface intent" stance.

The trade-off worth naming: this gives the parent fine-grained control (per-video, per-channel) at the cost of a real install ceremony (browser extension + native agent + accept some permissions). Pure DNS filtering would be a simpler install but couldn't do per-video allowlists. The parent's configuration UX should make adding videos cheap — paste a YouTube URL, the system extracts the video ID and the channel ID, and asks "approve this video, or this whole channel?"

### Installed-app allowlist enforcement

The companion to network filtering: a kid who can't reach Twitch.tv can still launch Steam and play Stardew Valley offline. The agent watches for new processes and kills any that aren't on the active mode's app allowlist.

The matching layer accepts three identifiers per rule and matches if any one hits. Bundle ID for macOS (`com.valvesoftware.steam`), executable path for Windows (`%PROGRAMFILES(X86)%\Steam\steam.exe`, with environment variable expansion), loose name match as a fallback (`steam` matches any executable whose basename contains "steam", case-insensitive). Code signature / publisher is the strongest identifier where available — on macOS, Team ID; on Windows, Authenticode signer — and beats name-matching for evading "rename steam.exe to chrome.exe" tricks.

Process detection per platform:

macOS uses `NSWorkspace.didLaunchApplicationNotification` for GUI apps, which fires before the app's main runloop starts and gives time to terminate it cleanly via `NSRunningApplication.terminate()`. CLI processes need a different path — `kqueue` with `EVFILT_PROC` or `proc_listpids` polling at 1Hz. v1 covers GUI apps only; CLI process control is a v2 problem.

Windows uses WMI's `Win32_ProcessStartTrace` event class, subscribed via a `ManagementEventWatcher`. This fires synchronously on process creation and lets the agent kill via `TerminateProcess` before the new process has done anything visible. Requires the agent process to have `SeDebugPrivilege` to terminate processes owned by other sessions, but the per-user service is in the same session as the kid so plain `TerminateProcess` works.

Linux uses `inotify` on `/proc` for new PID directories, paired with reading `/proc/<pid>/comm` and `/proc/<pid>/exe` immediately after detection. Race-y on very-short-lived processes; for game launchers and IDEs that's fine. SIGTERM first, SIGKILL after 500ms.

A baseline allowlist is hardcoded into the agent so essential system processes are never killed: kernel and OS services, the agent itself, the approved browser, accessibility tools (VoiceOver, Narrator, Orca). Parents can extend the schoolwork-mode allowlist on top of this baseline through the parent app.

App discovery: the agent runs a periodic inventory of installed apps and reports them to the backend's `installed_apps` table. macOS reads `/Applications` and `~/Applications`, parses each `Info.plist` for bundle ID and display name. Windows reads the registry uninstall keys (`HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall` and the WOW6432Node + per-user equivalents) for display name, publisher, and install location, plus a scan of `%LOCALAPPDATA%\Programs` for unregistered installs. Linux reads `/usr/share/applications/*.desktop`. The parent's allowlist editor shows this inventory with icons; clicking an app adds the appropriate multi-kind rule. Much better UX than typing bundle IDs.

Tamper resistance: the agent watches its own app-inventory file for unexpected modification (a kid editing the cached inventory to make Steam look like Chrome). If the integrity hash doesn't match, the agent re-runs inventory from scratch and writes an `app_inventory_tampered` bypass event. Not bulletproof — kid with admin rights can edit the inventory between the watcher's checks — but enough to surface intent.

The trade-off worth naming: this is process-level control, not application-level. If a kid plays a browser-based game in Chrome, the network filter has to catch it (block coolmathgames.com, block Roblox web client). The two layers complement each other and you need both. Process control alone misses browser games; URL control alone misses installed games.

### Screenshot capture and storage

On macOS, screenshot capture requires the user to grant Screen Recording permission in System Settings → Privacy & Security. The first time the agent runs, it prompts for this and explains why. Without it, screenshots fail open with a placeholder image and a `bypass_events` row noting the missing permission.

On Windows, screenshot capture works via `PrintWindow` or DXGI Desktop Duplication. UAC isn't required for capturing the kid's own session. The agent runs as a per-user service so it has access to the user's display.

On Linux, X11 has `XGetImage`; Wayland is harder and requires either the `org.freedesktop.portal.Screenshot` portal (with user prompt) or compositor-specific APIs. v1 supports X11 and uses the portal for Wayland with the up-front consent flow.

Captured PNGs are downsampled to ~1024px wide, JPEG-compressed at quality 70, and uploaded to Supabase Storage in a per-tenant bucket. The bucket policy mirrors RLS — only guardians of the kid see the screenshots. Screenshots are retained for 90 days by default, configurable per tenant. Long-tail storage is a real cost for productization; for personal use it's small.

The triggers are: assignment lifecycle events (started, moved_away, returned_to, finished), bypass events (browser kill, VPN detected — capture before the kill so the parent sees what was on screen), and parent-requested manual capture from the phone app (a "show me what they're doing right now" button).

What's NOT captured: passwords on screen, the kid's free-mode browsing, anything outside the scheduled time blocks. The privacy story is "the tool watches school time, not personal time" and the agent enforces this by simply not running its capture loop outside of schoolwork mode.

### URL → subject mapping

The `url_subject_rules` table maps URL patterns to subjects. Defaults are seeded:
- `khanacademy.org/math/*` → Math
- `khanacademy.org/science/*` → Science
- `ixl.com/math/*` → Math
- `duolingo.com/*` → Language
- `docs.google.com/*` → (depends — the parent picks a default subject for unclassified Google Docs and overrides per assignment)

When the browser extension reports a URL, the agent (or the backend on heartbeat ingest) matches it against the rules in priority order and writes `inferred_subject_id`. Unmatched URLs fall through to a "Uncategorized" bucket that shows up in reports as a prompt: "5 hours of activity wasn't categorized — assign these URLs to subjects." The parent clicks through and adds rules; the rules backfill historical activity (or not — make this configurable; default to "from now on" so the past doesn't shift retroactively).

This is the right place for a handful of unit tests with table-driven cases. The rule matcher is small and load-bearing.

### Cross-platform agent reality

This is where most of the engineering cost lives. The agent has to do five things:

Run as a service that survives reboots. Tauri 2's `autostart` plugin handles the install side; the actual service registration is `launchctl` on macOS, Windows Service Manager via `sc.exe` or NSSM, and a systemd user unit on Linux. v1 ships per-user services, not system services, because the install ceremony is lighter and the agent only needs to control the user's own session.

Configure system network policy. The local-proxy backstop runs in-process: an HTTPS-CONNECT proxy on `127.0.0.1:8888` paired with a PAC file served by the agent's local HTTP server at `http://127.0.0.1:9999/pac.js`. The PAC scopes routing to YouTube hosts only; the proxy gates each CONNECT on extension health + kid mode. Browsers honor system proxy settings on all three OSes. The browser extension is the primary URL filter; the proxy is the backstop for "what if the extension fails." See § "YouTube allowlist enforcement" below for the shipped per-platform state.

Capture screenshots (covered above).

Detect active app and active URL. Active app: `NSWorkspace.shared.frontmostApplication` on macOS, `GetForegroundWindow` on Windows, `xdotool getactivewindow` or KWin DBus on Linux. Active URL: comes from the browser extension's tab focus/blur events, not from the agent directly; the extension POSTs `(tab_id, url, title, focused, timestamp)` to the agent's local server at `http://127.0.0.1:9999/events` with a shared-secret `X-Extension-Auth` header.

Detect bypass attempts. This is a watchdog, not a fortress. Watch for: launch of unapproved browser executables (kill + log), VPN process names in the running process list (alert + log), `/etc/hosts` modification (file watcher + integrity check), DNS server change in system config (poll + log), extension uninstall/disable (heartbeat absence + log). Each detection writes a `bypass_events` row and triggers a parent alert. None of these are perfect; a kid with admin rights can defeat any of them. The point is to surface intent, not prevent escape.

The agent's tray UI is the kid popup — covered next.

---

## The kid popup

A small always-visible window on the kid's computer (system tray icon + on-click popover, or a docked panel). Contents:

A header showing current mode (schoolwork / free / off-hours) in a color the parent chose, so it's obvious at a glance.

A list of today's assignments grouped by subject, with status (pending, in_progress, done, returned). Each assignment row has a "Start" button that opens the first link in the kid's approved browser, captures the start screenshot, and rotates the agent into "this assignment is in progress" state. The "Done" button captures the finish screenshot and asks if there are more steps. Returned assignments show with a parent note.

A "what's blocked and why" line ("schoolwork mode — math is in progress, only Khan Academy is allowed") so the kid isn't surprised when YouTube refuses to load. When the agent kills a blocked app, a small toast appears in the popup explaining what happened ("Steam isn't allowed during schoolwork — finish your math first") instead of letting the app silently disappear.

Optional: a manual hours entry button for offline work the kid did ("I read for 30 minutes"). These land as `manual_hours` rows with `source=manual_kid` and require parent verification before counting toward state totals.

The popup intentionally has no logout, no settings, no exit. Closing it minimizes to tray; the agent re-pops it on assignment status changes the kid hasn't acknowledged. Quitting the agent process requires the parent unlock token, which the parent enters once during setup and doesn't share.

---

## The parent app

Phone-first. Ships as a Capacitor wrap of the React/Vite app to iOS and Android; the same `src/` also runs in a browser as a PWA fallback. See the "Open questions" entry for the 2026-05-17 decision. Tabs:

**Today.** Per-kid status: which mode each device is in, which assignment is in progress right now, time elapsed, latest screenshot. A "force lock" button rotates the device to schoolwork mode immediately. A "force unlock" button rotates to free mode and notes the override in the audit log.

**Schedule.** Time blocks per kid. Drag and drop to reshape weekly schedule, allowlist editor per block, calendar view of upcoming weeks.

**Assignments.** Today/this week/this month. Add an assignment: pick subject, time block, due date, paste links. Bulk add by pasting a list of links — the system tries to extract titles from URLs and pre-fills the subject from `url_subject_rules`. Returned assignments list with screenshots.

**Subjects and rules.** Subject list with colors. URL → subject rules editor. Catch-all "uncategorized" bucket with a flow for assigning unclassified URLs to subjects. YouTube allowlist with paste-a-URL approve flow. App allowlist editor — pulls from the per-device `installed_apps` inventory and shows icons; one tap toggles an app between schoolwork-allowed, free-allowed, or blocked-everywhere. Newly-discovered apps surface in an "unclassified apps" tray for the parent to triage.

**Reports.** Per-kid hours by subject. Filter by date range (today, this week, this month, this school year, custom). Charts: stacked bar by week, line by subject over time, pie of total subject distribution. Export as CSV or PDF for the date range, broken down by month and subject. State-standards comparison: a row per subject with hours-logged, hours-required-by-state, percent complete, on-track / behind indicator.

**Activity.** Reverse-chronological feed of assignment events (with screenshots), bypass attempts, manual hours entries, and parent actions (assignments returned, policy changes). This is the audit trail.

**Alerts.** Persistent alert list. Behind-on-state-standard alerts, bypass alerts, schoolwork-complete notifications, returned-assignment-acknowledgments.

---

## State hour standards

`state_standards` is a curated reference table populated by hand. For personal use, fill in the rows for Cynthia's state and grade band only. For productization, this becomes a content-ops job with verified-contributors and `last_verified_at` enforcement.

The "behind" calculation is straightforward: at any point in the school year, `expected_hours = (days_into_year / total_school_days) * required_hours_per_year`. If `logged_hours_for_subject < expected_hours - tolerance`, the subject is "behind" and an alert is generated. Tolerance defaults to 10% to avoid noisy daily alerts.

Frame the export and the comparison carefully: "you're at 60% of your state's reported standard for math" not "you have legally completed math for the year." Same disclaimer pattern as the prior doc — the tool is informational, the parent verifies with their state DOE or HSLDA before relying on it for legal filings.

The export is a per-month, per-subject hours table, with a totals row, a state-standard row, and a difference row. PDF export uses a defensible-looking layout (date range, kid name, generated timestamp, the parent's name and signature line). CSV export is the same data without the chrome.

---

## MVP cut

In rough build order, smallest viable thing first:

**v0** — Backend schema + RLS, parent web app (no phone wrapper yet), agent skeleton on one platform (start with macOS or Windows, whichever you're on), browser extension for Chrome only, no YouTube enforcement yet, no screenshots. Parent can create assignments, kid sees the popup with links, agent applies the allowlist via local proxy, URL activity is captured and rolled up by subject. Manual hours entry works. This is enough to know if the data model is right.

**v0.5** — Screenshot capture on assignment lifecycle events. Installed-app inventory and allowlist enforcement (start with macOS or Windows, whichever the agent runs on first; the second OS lands in v1.0). Bypass detection (alt browser launch, blocked app launch, extension disabled). Reports screen with the basic graphs and CSV export. State standards table with one state filled in.

**v0.7** — YouTube allowlist enforcement in the extension. Channel rules. Embed-on-third-party-site interception.

**v1.0** — Cross-platform agent (the second OS, then the third). Firefox and Edge extensions. Capacitor wrap of the parent app, shipped to App Store and Play Store, with APNs + FCM push for bypass alerts. PDF export with the defensible-looking layout.

**v1.5** — Re-import / repeat-assignment templates. Multiple kids per device. Multiple devices per kid. Productization-ready: invite flow, billing, plan tiers.

The unlock-on-completion gate ships in v0 but its enforcement gets stronger over time as the agent learns more bypass patterns. Treat the gate as a soft contract on day one ("kid says they're done, parent verifies later") and tighten it in v0.5+ ("kid can't get free mode until parent acks all completed assignments").

---

## Productize-later seams

Tenant_id on every domain table, RLS scoped to tenant, atomic RPCs for sensitive writes — same shape as before. Device-level auth with install tokens and per-device keypairs is the multi-tenancy boundary that matters most for this product, because a stolen agent install on someone else's machine should not be able to see another kid's screenshots.

Skip until needed: invite flow, billing, plan tiers, multi-tenant content (the state-standards table is the only shared content for now). Skip permanently for the personal version: a public marketplace for "shared schedules" or "shared allowlists." That's a community feature that earns its place after the tool has real users.

---

## Open questions

Should the agent run as a system service (root) or a per-user service? Per-user is the v1 answer because install is simpler and the agent only controls the user's own session. System service becomes necessary if a kid creates a second user account to escape — handle that as a v2 problem.

Browser extension distribution: Chrome Web Store and Firefox AMO have review processes. Self-hosted extension installation is possible but messier on Chrome (requires enterprise policy or developer mode). For personal use, developer mode is fine. For productization, plan on store distribution and the review cadence that comes with it.

Parent app: Capacitor-wrapped iOS + Android, not PWA. Decided 2026-05-17. The codebase stays React/Vite (same `src/` ships to web + iOS + Android via Capacitor) — this is a wrap, not a rewrite. Push goes through APNs on iOS and FCM on Android instead of Web Push, which removes the iOS "add to home screen" failure mode for bypass alerts. Cost accepted: Apple Developer Program, Play Console, App Store review cycles per release. React Native is explicitly not the path.

Offline behavior on the kid's computer when the backend is unreachable. The agent caches the current policy and assignment list locally and operates in degraded mode (last-known policy, queue events for later upload). Cache stays valid for 24 hours, after which the agent defaults to full lockdown until it can reach the backend again. Decided 2026-05-17.

Multi-device per kid (school laptop + iPad). v1 supports it through the device-level data model but the kid popup only shows on the laptop. Sync of "started math on laptop, finished on iPad" is a v2 problem.

---

## Risks worth naming

The browser extension is the primary YouTube enforcer and it's installable/uninstallable by the kid in dev mode. Mitigations: agent watches for extension uninstall/disable and falls back to full YouTube domain block plus alert; install via enterprise policy on managed devices when productizing.

DNS-over-HTTPS in browsers (Chrome, Firefox) bypasses local DNS filtering. The local proxy approach is robust against this because the proxy sees the actual HTTP requests, but only if the browser is configured to use the system proxy and not its own DoH. Chrome and Firefox can both be configured via policy to disable DoH; the agent needs to either set this policy on install or detect when DoH is enabled and alert.

App allowlist has a race window. The window between process creation and the agent's kill is short but nonzero — a kid could see a Steam splash screen flash before it gets terminated. The kill happens fast enough that the app can't reach saved-game state or login, but the visible flicker is unavoidable without a kernel-mode approach. Document this as expected behavior; the kid sees the popup toast explaining what happened, not a vague crash.

App allowlist by name is bypassable by renaming. A kid who renames `steam.exe` to `chrome.exe` (or to `homework_helper.exe`) can defeat name-only matching. The hierarchy of identifiers handles most of this — bundle ID on macOS and code signature on Windows are stable across rename — but executables without a signed publisher (a lot of indie games) fall back to name matching. Mitigation: agent computes a SHA256 of the executable on first sight and stores it in `installed_apps`; subsequent matches by hash beat name renames. Kid recompiles the binary to defeat this — at that point, again, parenting conversation.

VPN apps defeat both DNS and proxy filtering. The agent's process-watch heuristic (alert on known VPN process names) catches the obvious cases — Tailscale, NordVPN, ProtonVPN, OpenVPN, WireGuard — but a kid with a self-hosted VPN can still escape. Document this honestly and rely on the bypass-detection alerts to surface the attempt.

Screenshots are a privacy surface. Parents have access to ongoing visual evidence of what their kid is looking at. The privacy story is "during scheduled school time only" and the agent enforces this by not running screenshot capture outside of schoolwork mode. For productization, this needs an explicit consent flow (kid sees the disclosure on first run) and a clear retention policy.

State-standard data going stale. Same as before — `last_verified_at` is the mitigation, fine for personal use, real content workflow needed before launch for productization.

The "all assignments done = free mode" gate has an obvious failure mode: kid marks an assignment done with a bullshit screenshot, gets free mode, parent finds out hours later. Mitigations: the parent gets a real-time notification when the kid marks anything done, with the screenshot, and can return it with one tap; returned assignments rotate the kid's computer back to schoolwork mode immediately. This is the right place to invest in the parent UX so the parent finds out fast and the correction is one tap.

Software-only enforcement is defeatable on a general-purpose computer. Cmd+Q, Alt+F4, hard reboot, removing the agent entirely. Document this for parents — the tool raises friction, makes attempts visible, and gives you records. It doesn't replace knowing what your kid is doing.
