# Deckhand — Implementation Plan

> Status: **M0–M5 built** · Drafted 2026-11-28 from a design interview ("grill-me" session); reviewed against the code 2026-11-29 (section 11).
> "As built" notes under each milestone record where the implementation differs from the plan.

## 1. Problem & goal

Managing [Dockge](https://github.com/louislam/dockge) stacks from a phone means opening the Dockge web UI in Safari, waiting, and keeping the phone on that tab while an update runs. **Deckhand** is a native Apple app (iPhone, iPad, Mac; Watch later) that does everything you need to manage Dockge stacks, with a simpler interface, and lets you **start an update and walk away**.

It must look and feel like an Apple-made app. It is built for one user today, but nothing in it should depend on that user's setup, so it can be released publicly later.

### Roadmap at a glance

| Phase | Theme | Headline |
|---|---|---|
| **v1** | App talks directly to Dockge | Full stack management, LAN/remote auto-switching, Cloudflare Access, iCloud sync, "hit update and leave" with completion notifications |
| **v1.x** | Polish | YAML syntax highlighting, interactive container shell, composerize, Watch app (glance + quick actions), local Live Activity experiment |
| **v2** | Optional companion service | Push-driven Live Activities, image-update detection, "Update All", push via hosted relay |

## 2. Decision log

| # | Decision | Choice |
|---|---|---|
| D1 | Backend | Dockge (Socket.IO API; no REST). Target **the latest Dockge release** (1.5.0) (protocol checked against `louislam/dockge@0329dab`, Oct 2026). |
| D2 | Architecture | **v1 talks to Dockge directly.** The v2 companion is **optional, never required**; features that need it are hidden (not shown as broken) when it's missing. |
| D3 | Reachability | Direct LAN IP **and** a remote URL behind **Cloudflare Access** are both first-class. |
| D4 | Proxy auth | Custom headers per endpoint, with a **Cloudflare Access service token** preset (`CF-Access-Client-Id` / `CF-Access-Client-Secret`). No web-view SSO in v1. |
| D5 | Endpoints | **One server, ordered list of endpoints**, chosen automatically. |
| D6 | Endpoint selection | **Hybrid**: Wi-Fi-name rules (when location permission is granted), else a quick reachability probe, plus a manual Local / Remote / Auto override. |
| D7 | Multi-host | **Multiple servers** and **Dockge agents** supported in v1; the UI stays hidden until there's a second one. |
| D8 | v1 scope | Section 6. Deferred: interactive shell, composerize, Dockge settings/agent admin, first-time setup. |
| D9 | Editor | v1: plain monospace editor with line numbers, keyboard accessory row, validation before save. Syntax highlighting in v1.x. |
| D10 | Persistence | SwiftData (configs) + Keychain (secrets) + in-memory live state + a small last-known snapshot. **Dockge password is never stored**; only the JWT is. |
| D11 | Sync | iCloud sync **on by default** (CloudKit SwiftData + synchronizable Keychain items, including CF tokens), with a toggle to turn it off. |
| D12 | Watch | Deferred to v1.x. v1 ships a placeholder screen so the target keeps building. |
| D13 | Background | v1 runs long actions as **`BGContinuedProcessingTask`** and sends a local notification when done. |
| D14 | Platforms | Minimum **iOS / iPadOS / macOS / watchOS 26.0** (lowered from 27.2). Native SwiftUI on macOS (not Catalyst). Liquid Glass / stock components. |
| D15 | Socket.IO | **Our own minimal Engine.IO v4 / Socket.IO v5 client** on `URLSessionWebSocketTask`; remove `socket.io-client-swift` + Starscream. |
| D16 | Modules | `DockgeClient` (Foundation-only, builds on Linux) + `DeckhandKit` (Apple-only) + app targets (SwiftUI only). |
| D17 | Testing | TDD for `DockgeClient` and endpoint selection. Real-Dockge integration tests on a Linux CI job, plus an opt-in local run against your own instance that only touches `deckhand-it-*` stacks. |
| D18 | v2 push | Hosted **push relay** (e.g. Cloudflare Worker) signs and sends to APNs; **fallback: app polls the companion** for users who don't want to use the relay. |
| D19 | v2 updates | Companion compares local image digests with registry manifest digests on a schedule, and runs Update All as `updateStack` one stack at a time. |

## 3. Dockge protocol notes (verified against source)

These are the facts the client design depends on:

- **Transport:** Socket.IO server `~4.8` (Engine.IO v4, Socket.IO protocol v5). We use **WebSocket transport only** (`/socket.io/?EIO=4&transport=websocket`); Cloudflare Tunnel supports WebSockets.
- **Auth**
  - `login({username, password, token?}, cb)`. Replies `{ok, token}`, or `{tokenRequired: true}` when 2FA is enabled; then call again with `token` = the TOTP code.
  - `loginByToken(jwt, cb)`. A JWT stops working after a password change, so the app asks for login again.
- **Agents:** every stack/terminal call can be wrapped as `emit("agent", endpoint, eventName, ...args)`. `""` means the server you're connected to. The server sends events back wrapped the same way (`"agent"` → `(eventName, ...)`). Stacks are addressed as **(server, agentEndpoint, stackName)** everywhere.
- **Stack calls** (all ack with `{ok, msg}` or an error): `requestStackList`, `getStack(name)`, `saveStack(name, yaml, env, isAdd)`, `deployStack(name, yaml, env, isAdd)`, `startStack`, `stopStack`, `restartStack`, `updateStack`, `downStack`, `deleteStack`, `serviceStatusList(name)`, `start/stop/restartService(name, service)`, `dockerStats`.
- **Long actions ack when they finish.** `updateStack` waits for `compose pull` (then `up -d --remove-orphans` **only if the stack is running**), then acks. The work runs on the server whether or not the client stays connected.
- **Pushed events:** `stackList` (server sends it after changes), `terminalWrite(terminalName, data)`, `terminalExit(terminalName, code)`, `info`, `agentList`, `agentStatus`, `refresh`.
- **Terminals**
  - Compose progress: `compose-<endpoint>-<stack>`
  - Stack logs: `combined-<endpoint>-<stack>` (`compose logs -f --tail 100`; join via `terminalJoin`, leave via `leaveCombinedTerminal`)
  - Output is raw PTY bytes with ANSI escapes and cursor movement (compose progress bars), so we need an ANSI-aware renderer.
- **Stack status codes:** `UNKNOWN 0`, `CREATED_FILE 1`, `CREATED_STACK 2`, `RUNNING 3`, `EXITED 4`.
- **`getStack` subscribes to logs.** Dockge joins the caller to the stack's combined log terminal as a side effect of `getStack`; `DockgeConnection.joinLogs`/`leaveLogs` wrap this.
- **`terminalJoin` only returns the buffer**; it doesn't subscribe. After a reconnect mid-action you get the output so far, then the result via `stackList` / the ack (only the original socket gets the ack).
- **Dockge 1.5.0 vs. main (checked against the `1.5.0` tag).** Per-service start/stop/restart and `dockerStats` exist only on Dockge's main branch (unreleased). 1.5.0's `serviceStatusList` is `{service: status}`; main's is `{service: [{status, name}]}`. `DockgeConnection.capabilities` (from the post-login `info` version) gates these, and the v1 UI hides per-service controls and CPU/memory until the server supports them. Agent calls from a socket that isn't logged in get **no ack** on 1.5.0, so the client fails them locally with `.notAuthenticated`.
- **Logs are per stack, not per container.** Dockge only exposes a combined stack log stream. Per-container filtering is done client-side by the compose service prefix.

## 4. Architecture

```
┌──────────────────────────── App targets (SwiftUI only) ────────────────────────────┐
│ Deckhand (iOS/iPadOS/macOS)                      Deckhand Watch App (placeholder)  │
└───────────────────────────────────────┬────────────────────────────────────────────┘
                                        │ @Observable stores
┌──────────────────────────── DeckhandKit (Apple-only) ──────────────────────────────┐
│ ServerStore (SwiftData+CloudKit)   SecretStore (Keychain, synchronizable)          │
│ EndpointResolver (Wi-Fi rules · reachability probe · override · NWPathMonitor)     │
│ ServerSession (connect/auth/reconnect, live stack state, snapshot cache)           │
│ ActionCoordinator (BGContinuedProcessingTask, progress, local notifications)       │
└───────────────────────────────────────┬────────────────────────────────────────────┘
                                        │
┌──────────────────────────── DockgeClient (Foundation-only, Linux OK) ──────────────┐
│ DockgeTransport protocol ─▶ WebSocketTransport (URLSessionWebSocketTask)           │
│ EngineIOConnection (open, ping/pong, close)                                        │
│ SocketIOClient actor (connect "40", events "42", acks "43", emit→async ack)        │
│ DockgeAPI (typed calls, agent wrapping)  Models (Codable)  TerminalStream + ANSI   │
└────────────────────────────────────────────────────────────────────────────────────┘
```

### 4.1 `DockgeClient`

- **`DockgeTransport`** protocol: `connect(URLRequest)`, `send(String)`, `incoming: AsyncThrowingStream<String>`, `close()`. The real implementation uses `URLSessionWebSocketTask`; the test implementation is a scripted fake. Headers (CF Access) sit on the `URLRequest`, so they're sent on the upgrade by construction.
- **`EngineIOConnection`** handles the `0{sid,pingInterval,pingTimeout}` open packet, answers `2` (ping) with `3` (pong), and detects a dead connection from `pingInterval + pingTimeout`.
- **`SocketIOClient`** (actor; *one instance = one connection, no internal reconnect*; `ServerSession` in M2 owns reconnect + re-login using `Backoff`):
  - namespace connect `40`
  - `emit(event, args…) async throws -> JSON` using ack ids (`42<id>[…]` / `43<id>[…]`), with per-call timeouts. Long actions get a generous or no timeout, and their progress is observed through terminal events.
  - `events: AsyncStream<(String, [JSON])>`
  - heartbeat watchdog (`pingInterval + pingTimeout`); `Backoff` helper for the owner's reconnect loop
  - no binary packets, rooms or other namespaces
- **`DockgeConnection`** (implemented as the `DockgeAPI` layer): typed wrappers (`func updateStack(_ ref: StackRef) async throws`), `StackRef { agent: String; name: String }`, error mapping (`.authRequired`, `.twoFactorRequired`, `.server(msg)`, `.timeout`, `.disconnected`).
- **`TerminalStream`**: `AsyncStream<TerminalChunk>` per terminal name, plus `ANSIScreen`, a small VT subset (CR, LF, CUU/CUD, EL, SGR colours) that turns progress output into clean lines.
- Swift 6.2 strict concurrency, everything `Sendable`. No Apple-only imports, so the v2 companion can reuse it.

### 4.2 `DeckhandKit`

- **Models (SwiftData, CloudKit-compatible:** every property optional or defaulted, no unique constraints)
  - `Server { id, name, endpoints: [Endpoint], selectionMode (auto/local/remote), companion: CompanionConfig?, sortOrder }`
  - `Endpoint { id, kind (local/remote), url, wifiRules: [String], headerPreset (none/cloudflareAccess/custom), order }`
  - `CompanionConfig` is reserved for v2 (URL + pairing-key reference) and unused in v1.
- **`SecretStore`:** Keychain, `kSecAttrSynchronizable` set from the sync toggle. It holds the Dockge JWT per server and the header values per endpoint (CF client ID/secret, custom header values). Header **names** are stored in SwiftData; **values** in the Keychain.
- **`EndpointResolver`**
  1. If there's a manual override, use it.
  2. If Wi-Fi rules exist and location is authorized: current SSID (`NEHotspotNetwork.fetchCurrent` on iOS, CoreWLAN on macOS) matches a rule → use the local endpoint.
  3. Otherwise probe the local endpoint (HTTP `GET /` with a ~1.5 s timeout, cancelled as soon as the remote one is chosen), falling back to remote.
  4. `NWPathMonitor` changes trigger re-resolution and a smooth reconnect.

  Exposes `activeEndpoint` + `reason` for the UI badge ("Local · HomeNet", "Remote").
- **`ServerSession`** (`@Observable`, one per server) handles connect → `loginByToken` → initial `requestStackList` → applies pushed `stackList`/`agentList`. It exposes `connectionState`, `agents` and `stacks[agent]`, saves a **snapshot** (stack names + statuses + timestamp) for instant launch, and pauses or resumes with scene phase.
- **`ActionCoordinator`** runs user-started long actions (update, deploy, pull/restart, later Update All):
  - registers a `BGContinuedProcessingTask` with a title ("Updating immich") and progress derived from terminal output (e.g. pulled layers / total)
  - keeps the session alive, waits for the ack or `terminalExit`
  - posts a local notification ("✅ immich updated" / "❌ … tap for log") and deep-links to the action log

  If the system ends the task early, it marks the action as "result unknown". On next launch it checks status again and fills in the result. macOS runs actions directly with no task wrapper.
- **Mock mode:** `DECKHAND_MOCK=1` launch argument swaps in a fake transport with canned stacks, for UI tests and previews.

### 4.3 App (SwiftUI)

- **Navigation:** `NavigationSplitView` on iPad and Mac (Servers → Stacks → Detail); stack navigation on iPhone. The server switcher appears only when there are 2+ servers, and agent sections only when there are 2+ agents.
- **Screens**
  1. **Onboarding / Add Server:** name, endpoints (local URL, remote URL), "Behind Cloudflare Access" toggle → client ID + secret, optional custom headers, Wi-Fi rule ("Use local on: [current network]") with an explanation before the permission prompt, then a **Test connection** button showing which endpoint answered and why.
  2. **Login:** username, password, then a 2FA code field when `tokenRequired`.
  3. **Stack list:** status dot plus a capsule (Running / Exited / Partial / Inactive), search, pinned favourites at the top, pull-to-refresh, swipe actions (Update, Restart, Stop/Start), context menu, and a connection badge.
  4. **Stack detail:** header with status and primary actions (Update, Restart, Stop/Start, more…), services list (image, state, ports, health, CPU/mem from `dockerStats`, per-service start/stop/restart), Logs, Edit, and the last action's output.
  5. **Action sheet:** live, ANSI-rendered compose progress, with a "You can leave; we'll notify you" hint.
  6. **Logs:** streaming stack logs, a service filter, pause/auto-scroll, monospace with Dynamic Type.
  7. **Editor:** tabs for `compose.yaml` / `.env`, line numbers, accessory row (`:` `-` `"` `#` `{}` `[]`, indent/outdent, Tab = 2 spaces), "Save" / "Save & Deploy", and validation errors shown at their line.
  8. **New stack:** name (validated like Dockge: lowercase, `[a-z0-9_-]`), then the editor with a starter template.
  9. **Settings:** servers, iCloud sync toggle, notifications, Wi-Fi permission status, about / licenses.
- **Destructive actions** (Down, Delete, Stop) always ask for confirmation. Delete requires typing the stack name.
- **Mac:** menu commands and shortcuts (⌘R restart, ⌘U update, ⌘E edit, ⌘F search), a Settings scene, and multiple windows.
- **Accessibility:** VoiceOver labels on every status indicator (never colour alone), Dynamic Type, Reduce Motion respected.

### 4.4 Platform configuration

- **Deployment targets:** iOS / macOS / watchOS **26.0** in the Xcode targets (already 26 in `Package.swift`).
- **Info.plist / entitlements**
  - `NSLocalNetworkUsageDescription`, needed to reach LAN IPs on iOS.
  - ATS: `NSAllowsLocalNetworking` for LAN http. Plain http to non-local hostnames needs `NSAllowsArbitraryLoads`, which needs a justification for App Review. Proposal: allow it, and show an "insecure connection" warning in the UI for any non-local http endpoint.
  - `com.apple.developer.networking.wifi-info` (Access Wi-Fi Information) plus `NSLocationWhenInUseUsageDescription`.
  - iCloud (CloudKit container `iCloud.net.hackfoundry.Deckhand`) and Keychain sharing.
  - `BGTaskSchedulerPermittedIdentifiers` for the continued-processing task.
  - Notifications (requested on the first long action, not at launch).
  - macOS App Sandbox: outgoing network client and location.

## 5. Testing & CI

| Layer | What | Where |
|---|---|---|
| `DockgeClient` unit | Packet encode/decode, ack matching, ping/pong, reconnect, agent wrapping, error mapping, ANSI rendering. **TDD.** | `kit-tests` (macOS) + new Linux job |
| `DeckhandKit` unit | EndpointResolver decision table (rules × permission × probe × override), session state machine, snapshot cache, ActionCoordinator with a fake clock/transport | `kit-tests` |
| Integration (CI) | Real `louislam/dockge:1.5.0` container on `ubuntu-latest`: setup admin → login (+2FA case) → list → create/deploy `deckhand-it-<run>` (`nginx:alpine`) → update → stop → logs stream → delete | **new `dockge-integration` job**: required for staging/main, advisory on develop |
| Integration (local, opt-in) | Same suite against **your** Dockge via `.env.integration` (git-ignored): URL, credentials, CF headers. Read-only tests by default; destructive tests need `DECKHAND_IT_DESTRUCTIVE=1` and only touch `deckhand-it-*` stacks it created this run (refuses if a leftover exists). | `swift test --filter Integration` |
| UI | A few XCUITest smoke flows in mock mode: add server, list, update with progress, edit + save | existing `ui-tests` job |

Notes:
- The Linux job needs `DockgeClient` to build without Apple-only frameworks. `URLSessionWebSocketTask` on Linux comes from `FoundationNetworking`, imported behind `#if canImport(FoundationNetworking)`.
- CONTRIBUTING.md's CI table gets updated with the new job.

## 6. Milestones (each ≈ one PR into `develop`, Conventional Commit titles)

### M0 — Foundation
1. `build: lower deployment targets to 26.0`: Xcode targets to 26.0, to match `Package.swift`.
2. `build(kit): split DockgeClient and DeckhandKit modules`: remove `socket.io-client-swift` / Starscream, add the `DockgeClient` target and test targets, set strict concurrency.
3. `ci: add Linux dockge-integration job`: Dockge service container, setup script, `swift test` on Linux (initially just a smoke test).

### M1 — `DockgeClient` (TDD)
4. `feat(client): Engine.IO/Socket.IO v4 client over URLSessionWebSocketTask`
5. `feat(client): typed Dockge API, models and agent addressing`: auth (incl. 2FA), stack and service calls, pushed events.
6. `feat(client): terminal streams and ANSI screen renderer`
7. `test(client): integration suite against real Dockge`: CI + opt-in local.

### M2 — `DeckhandKit`

> **As built:** a Foundation-only `DockgeMock` module (an in-memory Dockge that speaks the real protocol and mimics 1.5.0's quirks) serves the session tests, previews, UI tests and the app's `-DeckhandMock` mode. Entitlements (iCloud/CloudKit, Keychain sharing, Access Wi-Fi Information) and Info.plist privacy strings are added in M3, when the app first uses this layer. `ServerStore` retains its `ModelContainer`, because a `ModelContext` alone doesn't keep it alive.

8. `feat(kit): server/endpoint models with CloudKit sync and Keychain secrets`
9. `feat(kit): endpoint resolver with Wi-Fi rules, probe and override`
10. `feat(kit): ServerSession with reconnect and snapshot cache`
11. `feat(kit): mock transport and launch-argument mock mode`

### M3 — App: connect & browse

> **As built (iOS first):**
> - **Launch flow.** First launch shows an Apple-style "Welcome to Deckhand" (the What's New layout), then **Connect Your Server** or **Explore the Demo**. Setup steps: home address → away from home (Cloudflare Access) → Wi-Fi rule → connection test (per endpoint) → sign in (2FA) → done. Later releases reuse the layout as a What's New sheet.
> - **Navigation.** A sidebar-adaptable `TabView` (Stacks · Activity · Settings · Search role). Stacks is a `NavigationSplitView`; the server switcher is the title menu, and connection status is the navigation subtitle.
> - **Stack list.** Inset-grouped, sectioned Pinned / Running / Stopped / Not Deployed. Swipe actions, context menus, pull to refresh.
> - **Stack detail.** Glass action tiles, services (image + state), compose.yaml and .env viewers (values masked), Stop and Remove / Delete (type the name to confirm).
> - **Activity.** A basic `ActionCenter` streams compose output into an Activity tab now; M4 adds background continuation and notifications.
> - **Appearance.** Accent picker (Deckhand Teal default + 8 system colors), Light / Dark / System.
> - **iPhone Duo.** Layout uses only adaptive containers and size-independent views, with no idiom, orientation or screen checks. Verified on the iPhone Duo simulator (vertical tab bar pose).
> - **Platform config.** `Config/Deckhand-Info.plist` (ATS), `Config/Deckhand-iOS.entitlements` (Wi-Fi info, CloudKit, push), privacy strings. CloudKit is only enabled when an iCloud account is available, because CKContainer traps without the entitlement (unsigned simulator builds).

12. `feat(app): onboarding, add server, Cloudflare Access, test connection`
13. `feat(app): login with 2FA`
14. `feat(app): stack list with status, search, favourites, swipe actions`
15. `feat(app): stack detail with services and stats`

### M4 — App: act & watch

> **As built:**
> - **Background actions.** Every stack action runs as a `BGContinuedProcessingTask` (`net.hackfoundry.Deckhand.action.<id>`, wildcard in `BGTaskSchedulerPermittedIdentifiers`). Progress comes from compose output, and the subtitle shows the latest line. When the system won't run the task, `beginBackgroundTask` (~30 s) takes over. Servers with an action in flight stay connected in the background and disconnect when it finishes.
> - **Notifications.** A local notification on completion while backgrounded: success, failure with Dockge's message, or "still running" when the connection dropped. Tapping one opens the action's output in Activity. Permission is asked on the first action.
> - **Logs.** Live logs (`LogBuffer`: ANSI stripped, sources parsed) with a service filter, search, pause with a "N new lines" pill, and share. `ServerSession.openLogs`/`closeLogs` reference-count Dockge's log subscription, and `stackDetail` unsubscribes the side effect of `getStack`.
> - **`DECKHAND_CAPABILITIES`** (default `NO`) gates the iCloud / Push / Wi-Fi-info entitlements so free Personal Teams can build. The app hides iCloud sync and Wi-Fi rules when it's off. See CONTRIBUTING.md › Running on your iPhone.
> - The simulator has no BGTaskScheduler; continuation and notifications need on-device testing.
>
> **Fixes after on-device testing:**
> - **Real progress.** `ComposeProgressTracker` (DockgeClient, fixture-tested) renders the PTY output through `ANSIScreen` and parses compose v2's TTY and plain layouts: `[+] Pulling 2/4` headers, per-service lines, layer lines (`Downloading [==>] 10MB/40MB`, `Extracting`, `Pull complete`) and resource lines (`Container x  Recreated/Started/Stopped/Removed`). It only re-parses at the end of a redraw frame (compose hides the cursor while drawing). Steps are weighted per action: update = pull 80% + up 20% when the stack is running, pull only otherwise; deploy/start share the bar between an implicit pull and `up`. The app maps it to short statuses ("Pulling 2 of 4 images…", "Downloading layers… 45%", "Recreating containers…") for the system's continued-processing UI, the stack's In Progress row, stack-list rows and Activity; the full output stays in the Activity detail. The mock now streams compose-style TTY frames.
> - **Stack detail.** The status header and action tiles live in a section header (rows are clipped to the section's rounded corners). Tiles are tinted per action (Update accent, Restart orange, Stop red, Start green) on tinted glass, each with its own symbol and title. Loading no longer restarts (and cancels) when the status arrives: it loads on appear and on status/connection changes, applies only the newest result, and never reports cancellation as an error.

16. `feat(app): stack and service actions with live progress output`
17. `feat(kit): ActionCoordinator with BGContinuedProcessingTask and notifications`
18. `feat(app): streaming stack logs with service filter`

### M5 — App: edit & create

> **As built:**
> - **Validation (D20).** `StackFileValidator` (DeckhandKit) checks `compose.yaml` with **Yams** 6 (libyaml): syntax errors at their line with friendlier wording, tab indentation, duplicate keys, a missing or empty `services:`, and services without `image`/`build`. It also checks `.env` (`NAME=value`, `export`, comments, valid names, duplicates as warnings). Yams is a dependency of the Apple-only DeckhandKit target only, declared inside `#if !os(Linux)`, so the Linux build of DockgeClient/DockgeMock doesn't fetch it.
> - **Editor.** A `UITextView` (TextKit 2) with a line-number gutter that marks lines with issues, auto-indent on Return (one more level after `:`), Tab = 2 spaces, and a keyboard accessory row (Tab, outdent, indent, `: - " # { } [ ] $`, hide keyboard). The text commands are pure functions in `EditorCommands` (unit-tested) applied as minimal replacements, so they work with undo. `compose.yaml` / `.env` are segmented tabs. Issues are checked live (debounced) and shown in a glass bar; tapping one jumps to its line. macOS falls back to a monospaced `TextEditor` until M6.
> - **Save / Save & Deploy.** Save calls `saveStack`. Deploy first saves (so Dockge's validation errors appear in the editor, with "Show Line N" when the message names a line), then runs `deployStack` through `ActionCenter` (new `.deploy` action: background continuation, progress, notification) and closes the editor. Saving is blocked while there are errors. Unsaved changes: Cancel asks to discard, and swipe-to-dismiss is disabled while edited.
> - **New stack.** + in the stack list toolbar and the empty state. The name is lowercased as you type, checked with `StackRef.isValidName` and against existing stacks, then the editor opens with a starter `nginx:alpine` template. After saving, the new stack is selected.
> - **Edit entry points.** An Edit button in the stack detail toolbar and "Edit Configuration" in its Configuration section (the read-only viewers stay). Not available for stacks Dockge doesn't manage, or while an action runs.
> - **Mock.** Like Dockge, it rejects tab-indented YAML, a single-line `.env` without `=`, and invalid names. A first deploy pulls, then creates and starts.

19. `feat(app): compose/.env editor with accessory row and validation`
20. `feat(app): create, save, deploy and delete stacks`

### M6 — Ship v1

> **As built:**
> - **Mac (21).** A **Stack** menu (Update ⌘U, Restart ⌘R, Edit Configuration ⌘E) acts on the stack shown in the key window, published with `focusedSceneValue` (`FocusedStack`; the editor sheet opens through a small relay object because focused values can't hold closures). **Find… ⌘F** focuses stack search, or opens the find bar when the editor has focus (also works with an iPad keyboard). A **Settings** scene replaces the Settings tab on the Mac. **Multiple windows:** File ▸ New Window, plus **Open in New Window** in a stack's context menu (`WindowGroup(for: StackWindowID)`, also on iPad). The Mac root is a three-column `NavigationSplitView` (Stacks / Activity | list | detail): a split view nested in a sidebar `TabView` laid its detail column out under the outer sidebar. The editor is an `NSTextView` (TextKit 1) with a line-number `NSRulerView` marking issue lines, auto-indent on Return, Tab = 2 spaces, Shift-Tab to outdent, undoable edits and the find bar; its sheet has a minimum size and Save + Deploy side by side. Mac-specific fixes: tiles use plain buttons on tinted glass (a tinted glass button style fills solid on macOS), destructive row buttons are red, toolbar items use `.automatic`, windows have default sizes, and the sandbox now allows outgoing connections (`ENABLE_OUTGOING_NETWORK_CONNECTIONS`; the Mac app couldn't reach Dockge before). There is no cross-server Search section on the Mac.
> - **Watch (22).** A placeholder screen: the shippingbox symbol in Deckhand Teal, "Deckhand" and "Coming soon to Apple Watch." The watch accent color is the iPhone app's dark-mode teal.
> - **UI smoke tests (23).** `SmokeTests` runs four flows against the demo Dockge (`-DeckhandMock`): add a server (details → connection test → sign in → done, replacing the demo), the stack list with sections and search, Update with progress until it finishes and shows in Activity, and edit + save of `compose.yaml`. In mock mode, the Add Server connection test also reaches a demo server (`DeckhandRuntime.makeConnection(to:)`). `StackDetailLoadingTests` covers slow servers and a lost reply. They run in the `ui-tests` job (promotion PRs and manual runs).
> - **App icon (24).** Three stacked shipping containers as Liquid Glass layers on a Deckhand Teal gradient: an Icon Composer document (`AppIcon.icon`) in both the app and watch targets, so the system renders the light, dark, tinted and clear variants and the round watch icon. The old `AppIcon.appiconset`s are removed.

21. `feat(mac): commands, shortcuts, settings scene`
22. `feat(watch): placeholder screen`
23. `test(ui): smoke flows in mock mode`
24. `chore: accessibility pass, app icon, privacy strings, TestFlight`
25. `docs: README with setup guide (incl. Cloudflare Access Service Auth policy)`

**Definition of done for v1:** from your iPhone, away from home through Cloudflare Access, you can browse, edit, create, deploy, update, stop and delete stacks. You can tap Update, lock the phone, and get a notification with the result. At home it uses the LAN IP automatically.

## 7. Later phases (planned, not designed in detail)

### v1.x
- Customizable stack rows (choose what the second line shows: service count, main image, uptime…). The default stays name + status dot.
- YAML syntax highlighting in the editor.
- Interactive container shell (`interactiveTerminal`), likely using SwiftTerm.
- Composerize (`docker run` → compose).
- **Watch app:** stack list with status, quick Restart/Update/Stop relayed through the iPhone over WatchConnectivity, a status-summary complication.
- Experiment: a locally updated Live Activity while a continued-processing task is alive.

### v2: optional companion (`deckhand-companion`)
- A small container that runs next to Dockge. Probably Swift on Linux, reusing `DockgeClient`.
- Holds its own Dockge session, so it sees when actions finish without the app → push updates to **Live Activities** and notifications.
- **Image update detection:** local image digest vs. registry manifest digest (Docker Hub, GHCR, others; anonymous or with credentials; respects rate limits) on a schedule → "Updates available" list → **Update All** (`updateStack` one at a time).
- **Push:** companion → **hosted push relay** (e.g. a Cloudflare Worker holding the APNs key) → APNs. Payloads are minimal and/or end-to-end encrypted with the app↔companion pairing key. **Fallback:** the app polls the companion during background refresh, so no third-party relay is used.
- Pairing: the app scans a QR code / enters a code shown by the companion → stores the companion URL + pairing key in `CompanionConfig`.

## 8. Risks & mitigations

| Risk | Mitigation |
|---|---|
| Dockge protocol changes (undocumented API) | Pin the tested Dockge version in CI. The `info` event gives the server version, so the app warns on untested majors. Typed API layer isolates changes. |
| Socket.IO edge cases in our client | Packet-level unit tests + real-server integration tests on every PR. |
| Cloudflare Access still redirects to the browser login | Clear error ("Got Cloudflare login page: check your Service Auth policy") found by detecting the redirect/HTML response; setup guide. |
| `BGContinuedProcessingTask` ended early by the system | Server finishes the work anyway; the app checks status again on next launch and shows the result. |
| ANSI progress output renders badly | `ANSIScreen` with fixture tests captured from real compose output; fall back to stripped plain text. |
| App Review: arbitrary http loads, location for Wi-Fi | Location only asked for when a Wi-Fi rule is set up, with a clear reason; warning shown on insecure endpoints; write-up in review notes. |
| CloudKit schema limits | Keep SwiftData models CloudKit-safe from day one (optional/defaulted properties, no uniqueness). |

## 9. Resolved follow-ups (2026-11-28)

| # | Question | Decision |
|---|---|---|
| D20 | YAML validation before save | **Yams** (libyaml) for local validation with line-level errors; added in M5. |
| D21 | Dockge's shared `global.env` | **v1.x**. |
| D22 | App name / bundle ID | Keep **Deckhand** / `net.hackfoundry.Deckhand` for now. |
| D23 | Dockge version support | **Latest Dockge release only** (currently 1.5.0). CI pins that tag; bump it when Dockge releases. |

## 10. Copy and design pass (2026-11-29)

> **As built:**
> - **Onboarding.** Welcome has three features (Private by Design removed) and a privacy note: how Deckhand connects, plus a **Sync with iCloud Keychain** toggle. The home and remote steps are one "Your Server" page (name, "At Home · Optional", "On the Go", Cloudflare Access with Client ID / Client Secret). Connect and sign-in copy is shorter.
> - **iCloud Keychain opt-out.** Credential syncing (Dockge token, Cloudflare and custom header values) follows the user's setting at every Keychain write, needs no paid capability, and is shown in Settings ▸ Privacy at all times. Turning it off moves existing items back to this device only. SwiftData/CloudKit server sync is still gated by `DECKHAND_CAPABILITIES` and follows the same toggle.
> - **Stack detail.** The Stop and Remove confirmation is anchored to the button (or the toolbar menu, or the list row) that opened it. Status text changes roll in place (`numericText`) instead of cross-fading. The progress row lays out as bar, then status, then percentage. On Dockge newer than 1.5.0 the Services section shows CPU and memory per container (polled every 5 s while visible) and a per-service Start / Restart / Stop menu. On 1.5.0 neither is shown, because that release has no API for them.
> - **Editor.** On iOS 27, swiping down with unsaved changes asks "Discard Changes / Keep Editing" (`dismissalConfirmationDialog`). On iOS 26 the swipe stays blocked and Cancel asks.

## 11. Review of the plan against the build (2026-11-29)

**Changed during implementation**
- **ActionCoordinator → app target.** Background actions live in the app (`ActionCenter` + `BackgroundActionKeeper` + `ActionNotifier`), not in DeckhandKit, and have no fake-clock tests. Progress is parsed from compose output (`ComposeProgressTracker`) instead of "layers pulled / total".
- **Mock mode.** It's a whole in-memory Dockge (`DockgeMock`) rather than a fake transport with canned replies. It's enabled with `-DeckhandMock` (`DECKHAND_MOCK=1` also works).
- **Navigation.** A sidebar-adaptable `TabView` (Stacks · Activity · Settings · Search) wraps a Stacks `NavigationSplitView`. The server switcher is the title menu, not a Servers column.
- **Action sheet (screen 5).** Replaced by the stack's In Progress row and the Activity tab (live output, share). There's no "you can leave" hint; completion notifications cover it.
- **Capabilities.** iCloud/CloudKit, Push and Wi-Fi-name rules sit behind `DECKHAND_CAPABILITIES` (default off) so a free Personal Team can build (D11 and D6 are partly deferred). Credentials can still sync through iCloud Keychain.
- **Stack list.** Sections (Pinned / Running / Stopped / Not Deployed) and a status dot, instead of a status capsule.
- **M5.** Shipped as one PR (editor + create/save/deploy). macOS uses a plain monospaced editor for now.

**Planned but not built yet** — all fixed on 2026-11-29 (see §13), except M6.

<details><summary>Original list</summary>

**Planned but not built yet**
- **Stop doesn't ask for confirmation** (4.3 says Down, Delete and Stop always confirm). Down and Delete do.
- **"Partial" status** (some containers running) isn't derived; the list shows Dockge's stack status only.
- **Ports and health in Services.** `ComposeOverview` parses ports but the UI doesn't show them; health appears only through the status text.
- **Agents.** Stacks on other agents show the agent name, but there are no agent sections, and New Stack always creates on the connected server (agent "").
- **Cloudflare login-page detection** (risk table): a redirect to the Access login isn't detected or explained yet.
- **Untested Dockge version warning** (risk table): the version is shown in Settings but there's no warning.
- **"Result unknown" reconciliation.** Interrupted actions say "still running", but Activity isn't persisted, so the result isn't filled in after a relaunch.
- **CPU/memory and per-service controls** are wired up but can only be tried against Dockge's main branch (or the demo with `-DeckhandMockVersion 1.6.0`).
- **M6** is not started: Mac commands and editor, Watch placeholder (the target builds with a default screen), UI smoke tests (one test file, no flows), accessibility pass, app icon, README.

</details>

## 13. Plan gaps closed (2026-11-29)

> **As built:**
> - **Stop confirms**: from the tiles, the ⋯ menu, swipe actions and context menus, anchored to the control.
> - **Partial status.** `ServerSession.health` reads service statuses of running stacks after each stack list (coalesced). Rows show an orange dot and "3 of 4 running"; the detail subtitle says "Partially Running". Unhealthy containers are counted too.
> - **Status placement.** The stack's status is the navigation subtitle under its name; the tiles row has no separate status line.
> - **Ports and health.** Services list published ports ("8080 → 80", with "Open Port" in the context menu) and a heart for healthy/unhealthy checks.
> - **Agents.** With 2+ agents the list is sectioned by agent, and New Stack has a "Create On" picker. The mock supports agents (`-DeckhandMockAgents`).
> - **Cloudflare Access.** `HandshakeFailure` recognises a redirect to (or landing on) `*.cloudflareaccess.com` / `/cdn-cgi/access/` and Access denials (`cf-access-*` headers), with errors that say to add a Service Auth policy.
> - **Untested version.** A dismissible banner when the server's Dockge minor version differs from `Dockge.supportedVersion` (`Dockge.VersionSupport`).
> - **Activity history** is saved (last 50, output trimmed) in Application Support. Actions that were interrupted, or running when Deckhand quit, are checked after reconnecting: once the compose output stops changing, the stack's status decides success, failure or "Result unknown".
> - **Server setup** is one screen: Server Name + Server URL grouped, Cloudflare Access, and a Local IP toggle revealing Local IP and Wi-Fi SSID. (Reading the SSID needs the Wi-Fi capability; without it Deckhand checks whether the local IP answers.)

## 14. First load on a slow server (2026-11-29)

> **As built:**
> - `ServerSession.hasReceivedStackList` is false from login until Dockge's first stack list arrives (building it can take seconds). Until then the stack list shows a spinner instead of "No Stacks".
> - Stack detail shows a spinner until its first load finishes. If that load is interrupted (the connection changed, or the server is still listing stacks), it retries after a second and again when the stack list arrives, instead of leaving an empty screen until pull to refresh.
> - The demo server can simulate this with `-DeckhandMockSlow` (3 s for the stack list and each `getStack`).
> - **Follow-up (on device the detail still needed pull to refresh).** The first load is now self-healing: while the screen is empty, it starts a load right away and again after 3, 6, 9 and then every 10 s, each one detached from the view's task. The first answer wins. Before, a reply that never came held the spinner until the 20 s request timeout, and a cancelled load was dropped silently. The screen shows as soon as `getStack` answers; container statuses (`docker compose ps`) fill in when they arrive. Loads are logged (`os.Logger`, subsystem `net.hackfoundry.Deckhand`, category `StackDetail`) with timings. `-DeckhandMockDropStackReply` drops the first `getStack` reply, and `StackDetailLoadingTests` (UI tests) cover both cases.

## 15. Security pass (2026-11-29)

> **As built:**
> - **Hostile-server robustness (DockgeClient).** `ANSIScreen` clamps CSI parameters (≤ 10 000), cursor rows (one screen below the last line) and columns (`maxColumns` 4096, longer lines are cut), and drops an unterminated escape sequence after 4096 characters. Before, `ESC[9223372036854775807B` crashed on overflow and `ESC[99999999C` allocated without limit. The Engine.IO ping interval/timeout are clamped to 25 ms…5 min (`Int.max` overflowed and crashed; 0 spun the watchdog). `LogBuffer` emits a line that grows past 64 KiB without a newline instead of buffering it forever.
> - **Credentials on redirects.** URLSession copies request headers onto redirects, so a redirect to another host received the Cloudflare Access client secret (verified with a local two-port server). `WebSocketTransport` now follows only same-origin redirects (or http → https on the same host and port) through `RedirectPolicy`; other redirects stop at the 3xx, which `HandshakeFailure` already explains (Cloudflare Access login). The transport's session is invalidated on close.
> - **Header injection.** `HTTPHeader` validates names (RFC 9110 token) and values (no CR/LF/NUL/control characters, ≤ 8 KiB). Invalid headers are never put on a request, and the server form doesn't accept a Client ID / Secret containing a line break.
> - **Addresses.** `ServerAddress.normalize` (DeckhandKit, tested) replaces the app's normaliser. It refuses `user:pass@` URLs (they'd be stored in plain text in SwiftData/CloudKit) and drops query and fragment.
> - **Secret lifecycle.** `ServerStore.save` deletes header values for removed endpoints, or ones whose preset no longer sends them. Before, removing the remote address left the Cloudflare secret in the Keychain. Deleting a server also removes its finished Activity entries (their output can contain anything a container printed) and their delivered notifications. Sign Out already deleted the token and snapshot.
> - **Logs and files.** The StackDetail logger hashes stack names and keeps error text private. The Activity history is excluded from backups, and snapshots are written with `completeUntilFirstUserAuthentication` on iOS.
> - **macOS sandbox.** Removed the unused `ENABLE_USER_SELECTED_FILES` (read-only user-selected files). The app keeps only outgoing network connections.
>
> **Reviewed and kept:**
> - Keychain items use `AfterFirstUnlock` (`…ThisDeviceOnly` when not syncing). `WhenUnlocked` would break actions that finish in the background while the phone is locked. Reads match either sync state; the data-protection keychain is used on macOS.
> - ATS keeps `NSAllowsArbitraryLoads` (plan 4.4: self-hosted Dockge often runs on plain http), with the existing warning for non-local http. TLS validation is never overridden; there's no custom trust handling.
> - The Dockge password is only held in view state for the login call. The JWT is in the Keychain; nothing secret is in UserDefaults (selected server, pins, appearance only).
> - Notification taps carry only an activity UUID; there are no URL schemes. "Open Port" only builds URLs from numeric ports.
> - Sharing logs, compose.yaml and Activity output is always user-initiated (share sheet). .env values stay masked until revealed.
> - JSON parsing uses `JSONDecoder` (nesting depth limited by Foundation); WebSocket messages are capped at 16 MiB.
>
> **Not fixed (by design or low risk):**
> - Turning iCloud Keychain sync off re-saves items as device-only, which deletes the synced copies on the user's other devices (they'll ask to sign in again). That's inherent to iCloud Keychain.
> - Keychain items survive an app reinstall. Wiping "orphans" on first launch could delete synced credentials still in use by other devices, so it isn't done.
> - `PollingTransport` (Linux only: CI and the future companion) has no redirect guard. corelibs' delegate API differs, and no secrets are used there today.
## 16. Overview tiles (2026-11-29)

> **As built:**
> - The top of the stack list has glass tiles in the style of Reminders' smart lists: **Running**, **Stopped** and **Not Deployed** always, plus **Partially Running** and **In Progress** (stacks with a running action) when any exist. Each tile shows a symbol, a count (`numericText`) and the existing status title. Partially running stacks count only as partial, so the tiles add up.
> - Tapping a tile filters the list to it (pinned and agent sections included); tapping it again clears the filter. The selected tile fills with its colour. Tiles hide while searching.
> - Tiles are a bare list row (no inset or background on iOS), so their edges line up with the search field, banners and the list's rows. (They first sat in a section header, which indented them.) Their glass uses `ConcentricRectangle(corners: .concentric(minimum: 16), isUniform: false)`: outer corners follow the section's rounded clip instead of being cut by it, and inner corners stay at 16. The grid is adaptive (`@ScaledMetric` minimum width), so it's two columns on iPhone and the iPad/Mac sidebar, and wider where there's room. VoiceOver reads each tile as one button with its count and a selected trait.
> - No new copy: the titles reuse the list's section titles, "Partially Running" and "In Progress". `OverviewFilter` is unit-tested (DeckhandTests). Debug hook: `-DeckhandOverviewFilter running|partial|stopped|notDeployed|inProgress`.

## 17. Mac Keychain without a provisioning profile (2026-11-29)

> **As built:** On macOS the data-protection keychain needs an application identifier from a provisioning profile. A free Personal Team Mac build (and `swift test`) doesn't have one, so every Keychain call failed with `errSecMissingEntitlement` (-34018). The app showed "DeckhandKit.KeychainError error 1" when saving a server or signing in. `KeychainSecretStore` now probes once and, when the data-protection keychain isn't available, uses the login keychain (no iCloud sync, no access group). `KeychainError` is a `LocalizedError` with the status and its message, and cleaning up stale header values on save is best effort. `KeychainFallbackTests` exercise the real Keychain from `swift test`, which has the same restriction.

## 18. Image updates and Update All (2026-11-29)

> **As built (design agreed with the user; strings approved verbatim: "Update All", "Updates Available", "Update Available", "Release Notes", "View on GitHub", "Check for Updates"):**
> - **Why a baseline.** Dockge 1.5.0 doesn't expose local image digests or IDs. Its API has compose files and `docker compose ps` State/Health only; `docker image inspect` would need the main console, which is off unless `DOCKGE_ENABLE_CONSOLE`. So Deckhand compares each image tag's **registry digest** with a **baseline**: the digest it saw when the stack was last updated or deployed through Deckhand, or when it first checked the image. A different digest means "Update Available". Limitation: an image that was already outdated when first checked isn't flagged until upstream publishes again (or after one Update). True local-digest comparison stays with the v2 companion (D19).
> - **DockgeClient (Foundation-only, reusable by the companion).** `ImageReference` parses and normalises compose image names (Docker Hub `library/`, registries with ports, pinned `@sha256` digests are skipped). `RegistryClient` uses anonymous bearer tokens from the `WWW-Authenticate` challenge (https realms only, token cached per repository) and `HEAD` manifest requests, which don't count against Docker Hub's pull limit. Private registries report `unauthorized` and are skipped; a 429 stops the run. Source labels (`org.opencontainers.image.source`/`.version`) come from the index/manifest annotations or the config blob, cached by digest. `GitHubReleasesClient` calls the unauthenticated releases API with ETag caching (a 304 is free), serves its cache when rate-limited, and picks the release matching the image's version label, else the newest stable one.
> - **DeckhandKit.** `ComposeInterpolation` resolves `$VAR`/`${VAR:-default}` from `.env`. `UpdateChecker` (`@Observable`) reads every managed stack's compose file, checks each unique image once, keeps baselines per server + stack + image (`image-baselines.json` in Application Support), and loads release notes for stacks with updates. Checks run on pull to refresh, on **Check for Updates** (toolbar ⋯ menu), and automatically when a server connects or the app comes to the foreground, at most every 6 hours. A successful Update or Deploy moves the stack's baselines to the current digests.
> - **App.** An **Updates Available** section under the overview tiles, with **Update All** in its header. Update All runs `updateStack` for each listed stack one at a time through `ActionCenter`, so each gets background continuation, progress and its notification. In the stack detail, services with a newer image show **Update Available**, and a **Release Notes** section shows the release title, date, notes and **View on GitHub**.
> - **Privacy.** Requests go straight from the device to the image's registry and api.github.com (image names and the device's IP), only when checking. There are no accounts or tokens and no third-party service, and it works on a free Personal Team.
> - **Demo.** `MockImageRegistry` (DockgeMock) plus seeded baselines make immich and jellyfin show updates with release notes. Debug hook `-DeckhandAutoAction updateAll`. `SmokeTests.testUpdateAllClearsUpdates` covers the flow. **Fix:** "Explore the Demo" in the real app used the live checker, which recorded the real registries' current digests as baselines, so the demo showed no updates. `AppModel.updates(for:)` now gives the demo server its own demo checker and saved servers the live one. Covered by `DemoUpdatesTests` (unit and UI).

## 19. Background runs and Live Activity (2026-12-26)

> **As built:**
> - **One run.** All in-flight work belongs to a single run: it starts with the first action and ends when nothing is running, reconciling or queued. One run gets one `BGContinuedProcessingTask` and one Live Activity; actions started while a run is live join it. `BackgroundRunCoordinator` owns the logic and imports neither BackgroundTasks nor ActivityKit: those sit behind `BackgroundTaskDriving` and `LiveActivityDriving` protocols so tests use fakes.
> - **Batches.** `AppModel.update(_:in:)` runs a batch through `ActionCenter`, one stack at a time, in a single run whose queue is known up front; `updateAll(in:)` calls it with the update checker's stacks. Pending plans are kept per server: a run takes only its own server's plan, another server's plan survives the run (keeping that session busy), and a plan whose action joins a live run brings its entries into that run. Between stacks the session waits up to 2 minutes for the connection and then goes on; a stack that cannot start is recorded as a failed activity with a clear reason (never silently skipped). Idle sessions are stopped on entering the background, busy (running, reconciling or queued) sessions stay connected until the run ends, then stop if the app is still in the background. Finishing actions only updates the run when they started in it; matches are by activity ID (stack-name matching is only for starting a waiting entry), so an old reconcile can't alter a live batch. `AppModel.queuedStacks` follows the coordinator's pending plans and waiting entries (observable, only assigned when changed): queued stacks are left out of `stacksToUpdate`/Update All, show a disabled "Waiting…" button in Updates Available, have every other start action disabled (row swipes, context/detail menus, tiles, Stop/Remove/Delete, service actions, Mac Stack menu), and `update(_:in:)` drops already queued or running refs as a safety net.
> - **System task.** iOS 27+ submits with `try await submitTaskRequest(_:)`; earlier versions use `submit(_:)`. Strategy `.fail` is tried first and falls back to `.queue` on `immediateRunIneligible`. A `UIApplication` assertion is held from the start of the run until the continued-processing task attaches, and again after expiration. Progress uses 10,000 fine-grained units, never decreases, never reaches 100% before the end, and gets a tiny heartbeat every few seconds while work is really in progress so a long layer doesn't look stalled. Expiration updates the system card's title/subtitle to say the action continues on the server and calls `setTaskCompleted(success: true)`; `success: false` is only used when an action really failed. iOS always shows its own card for a `BGContinuedProcessingTask` (no API hides it); its title/subtitle are kept short and correct.
> - **Interrupted actions.** After an operation is sent, connection-level errors (`.disconnected`, `.heartbeatTimeout`, `.timeout`, non-Dockge transport errors) are `.interrupted`, not `.failed`; only a Dockge reply is a failure. `.notConnected` is thrown before sending: Deckhand reconnects and retries the send once, and only a second failure records `.failed("Not connected to <server>.")`. An interrupted action stays in progress in a "Reconnecting…" state (included in `ActionCenter.running` / `runningActivity`, so the UI shows it and blocks a second action), reconnects on a fresh connection, and `perform` returns the final reconciled outcome. An `.interrupted` finish ends the run and posts the "still running" notification once without consuming the final `didFinish` hook; the later real result from `reconcile` still reaches AppModel once (notification, update baseline), without starting another background task or Live Activity. If reconnect fails within 2 minutes it finishes `.interrupted`. `ActionCenter.reconcile` polls the terminal buffer: non-empty feeds a `ComposeProgressTracker`, finished means empty for 8 s in a row, with a 120 s unchanged fallback and an overall timeout that counts from the last change, keeping the longest output. `ReconcileMonitor` returns `(output, end: ended / unchanged / timedOut)` and `judge()` only declares update/deploy/restart successful when the terminal actually ended (otherwise `.unknown`). All waits and polling count awake time only through the shared `AwakeClock` (each step capped at ~2 poll intervals, empty streak restarted after a suspension, injectable clock), so time on the Home Screen doesn't expire deadlines. `MockDockge` deletes terminals when a compose process exits and is briefly empty between `pull` and `up` in `updateStack`, like Dockge 1.5.0.
> - **Network changes.** While a session is busy, `networkDidChange()` defers the reconnect instead of dropping the socket carrying the action's ack; it reconnects when busy ends, or via the existing close/heartbeat path if the socket is really dead.
> - **Live Activity.** New iOS-only `DeckhandWidgets` extension (bundle id `net.hackfoundry.Deckhand.widgets`, deployment target 26.0, embedded in the app's PlugIns for iOS only) with `NSSupportsLiveActivities` in `Config/Deckhand-Info.plist`. Shared `DeckhandActivity/` holds `ActionActivityAttributes` (`runID`, `serverName`, accent raw value), stage maths from the tracker's real weights (update running: Download 0–0.68, Unpack 0.68–0.80, Restart 0.80–1; pull only: Download 0–0.85, Unpack 0.85–1; other actions one segment), the capped `ActionActivityContent`, the strict `deckhand://activity/<uuid>` deep link, `AccentChoice` and `Color(light:dark:)`. Lock Screen shows a gradient ring with the action's symbol, title, server name and `Text(timerInterval:)` elapsed timer, a large rounded monospaced percentage with `numericText`, a segmented stage track with checkmarks/active emphasis, and a detail line ("Downloading layers…", "2 of 4 images"); for a batch the detail line becomes "2 done" (or "1 failed" with a warning symbol, or "1 to check" for an unconfirmed/unknown stack) and "Next: jellyfin, paperless +2" using readable full names up to two, with a VoiceOver sentence. While a batch is running, the title names the current stack; the system card says "Updating N stacks" / "Updated N stacks" only when every queued action is an update, otherwise "Working on N stacks" / "Finished N stacks". Sample states share the production content fields (covered by a comparison test). Finished is a green checkmark ("Updated immich", duration), failure a red cross and message (a failed batch also shows counts such as "5 done, 1 failed"), a succeeded batch shows its counts ("2 done") instead of the last stack's image count, finished unconfirmed stacks say "Check <stack>" or "Check N stacks", reconnecting orange. Background is an accent gradient legible in light, dark, tinted and Always-On (`isLuminanceReduced`). Dynamic Island shows ring/symbol, percentage or "2/5", expanded ring and percentage beside the camera with the title/server first row in the inset bottom region, stage track and detail, `keylineTint`, and Watch Smart Stack gets `supplementalActivityFamilies([.small])` with a compact layout. Every update sets a stale date ~90 s ahead; when stale and unfinished the view shows "Still running on <server>"/"Open Deckhand to check" instead of a frozen bar. Updates throttle to ~1/s but state changes and the final state always go through; the final activity dismisses after ~10 minutes, and a new run ends the previous finished activity immediately so cards don't pile up. Leftover activities from a previous process are ended on launch, SwiftUI previews use no-op drivers and don't activate the notifier, and everything else works when Live Activities are off. Tapping opens that action's detail in the Activity tab (`widgetURL` + `onOpenURL` → `model.openActivityRequest`) after strict URL validation. SwiftUI `#Preview`s cover every state, plus DEBUG `-DeckhandScreenshotActivity running|batch|reconnecting|finished|failed` for screenshots.
> - **Verification.** Background continuation cannot be exercised in the simulator (no `BGTaskScheduler`); it needs a real device. The Live Activity UI (Lock Screen and Dynamic Island) works on the simulator.

## 20. Hidden stacks, ignored updates and UI polish

> **As built:**
> - **Stack preferences.** `StackPreferences` (`@MainActor @Observable`) stores one Codable JSON value in `UserDefaults` (injectable for tests), per server: hidden stacks, `hidesUnmanaged`, ignored-update stacks, skipped digests per stack, and `ignoresStoppedUpdates`. Unreadable data falls back to defaults. Stacks are identified by agent + name. Decisions are pure: `isHidden(_:server:)` covers chosen hiding and unmanaged hiding; `showsUpdate(_:serviceUpdates:server:)` requires a visible, non-ignored stack, a running stack when stopped updates are ignored, and at least one changed digest that wasn't skipped (so a newer digest appears again). `AppModel` exposes `visibleStacks(in:)` and `stacksToUpdate(in:)` (used by the list, tiles, search, Updates Available and Update All), and `deleteServer` removes its preferences. Provided through the environment alongside favorites in every scene and preview.
> - **Hiding.** Stack row context menus and the detail ⋯ menu have Hide Stack / Unhide Stack. Hidden stacks disappear from the list, pins, tiles and counts, Updates Available, Update All and Search. The list's ⋯ menu has Hide Unmanaged Stacks (when the server has unmanaged stacks or it's on) and Ignore Updates for Stopped Stacks. A quiet Hidden Stacks row with a count opens a screen with each stack's status, Unhide, and an Unmanaged section with the toggle. If everything is hidden the empty state says so and opens that screen.
> - **Unmanaged stacks.** Dockge can't act on stacks outside its stacks folder: swipe actions, context menus, detail tiles, per-service controls, Stop and Remove / Delete and the Mac Stack menu items are omitted or disabled. The detail shows a lock explanation instead of tiles and hides Configuration. The lock symbol stays on rows. The demo has a running unmanaged `ix-plex` stack, and tests that count demo stacks expect six.
> - **Ignoring and skipping updates.** Updates Available rows have Skip This Update (until a newer digest) and Ignore Updates in trailing swipes and context menus, plus a distinct update row (update symbol, release version or changed images, small Update button) while still appearing in their status section. The detail ⋯ menu has an Ignore Updates toggle; ignored or skipped updates hide the Update Available badge, Release Notes and release versions in Update All, while the plain Update action remains. Ignored Updates is also in the list's ⋯ menu whenever something is ignored or skipped, opening its own sheet with Done; that screen lists skipped stacks in their own section while their current digests are skipped, with Offer Update calling `StackPreferences.clearSkipped`.
> - **Update All sheet.** Update All opens a sheet listing updatable stacks that don't already have an action running (with checkmarks, all selected), changed images and release versions when known, a note when a stack is stopped (Dockge only pulls its new image), a primary button following the selection (inflected: Update 1 Stack / Update 2 Stacks, disabled at zero) and an Ignored Updates link to turn ignored or skipped stacks back on. Busy stacks stay in Updates Available with their button disabled. Starting closes the sheet; stacks queued in the run are excluded from the sheet and Update All until their turn, and their Update button says "Waiting…". `-DeckhandAutoAction updateAll` still starts directly through `AppModel.update(_:in:)`. AppModel.preview uses a throwaway preferences suite and never writes selected-server state to standard defaults; deleting a stack clears its hidden/ignored/skipped entries. The sheet and Hidden Stacks screen get macOS minimum/ideal frames.
> - **Polish.** Progress status words cross-fade with an opacity transition (identity when Reduce Motion), keeping numeric transitions for numbers. Overview keeps §16's concentric glass corners but drops the In Progress tile (a real In Progress section above the stack list shows each running action with its stack title, progress and status, opening the stack), hides zero-count tiles except Running and Stopped, is more compact and tightens section spacing. Detail action tiles align with the section cards and use continuous 16-point rounded glass. Service rows shorten images to repo name and tag, keep the full name in the context menu with Copy, and show "Port 2283" when host and container ports match. Healthy running stack rows show their service count, and finished activity rows include how long the action took.
> - **Accessibility checks.** At the largest accessibility text size, detail tiles stack full-width, service rows put status on its own line, and images, versions and headers wrap instead of truncating; checked light, dark, largest accessibility text and iPad. Temporary evidence tests were removed after capturing screenshots.

## 12. Still open

- Telemetry / crash reporting: none in v1; revisit before a public release.
