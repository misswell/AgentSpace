# Protocol

`protocolVersion = 1`

AgentSpace has one wire contract. The GUI, the CLI and the MCP server all speak
it, so there is one core API rather than three implementations that drift
(plan §49).

Transport is a **unix domain socket**, never a localhost HTTP port: a unix socket
cannot be reached from off the machine, and its directory ACL is a second lock
behind the session token.

```
/Library/Application Support/AgentSpace/
  Runtime/
    <space-uuid>/
      worker.sock        the socket
      worker.pid         pid of the listening worker
      token              the 256-bit session secret, mode 0600
      status.json        last known status, written by the worker
      worker.lock        flock'd by bind() so a second worker fails fast
      worker.out.log     the worker's stdout, via the LaunchAgent
      worker.err.log     the worker's stderr, via the LaunchAgent
      space.json         written by the privileged helper (roots, main user)
      screenshots/       where captures land by default
  Spaces/index.json      the Space registry
  Logs/
```

`/Users/Shared` rather than `/tmp` because it survives a reboot — which is
exactly when a stale socket would otherwise be mistaken for a live one.

---

## Framing

One JSON object per line, UTF-8, `\n` terminated. **One request per connection:**
the client sends one line, the worker answers with exactly one line, then closes.

| Limit | Value |
|---|---|
| Max request | 1 MiB (`BAD_REQUEST` beyond, thrown *while* reading so the memory is never spent) |
| Max response | 64 MiB (screenshots are base64 here) |

## Request

```json
{
  "protocol": 1,
  "requestId": "8B1B0C0A-...",
  "token": "9f2c…64 hex chars…",
  "method": "screenshot",
  "params": { "maxWidth": 1280 }
}
```

`token` is required for every method except `hello`. `hello` answers without one
because it is how a client discovers that a token is required; it returns only
non-sensitive liveness facts.

## Response

Exactly one of `result` / `error` is present.

```json
{ "id": "8B1B0C0A-...", "ok": true, "result": { "performed": 3 } }
```

```json
{
  "id": "8B1B0C0A-...",
  "ok": false,
  "error": {
    "code": "SESSION_IS_CONSOLE",
    "message": "refusing to inject input: the 'Frontend' session is currently on the console, so events would land on the user's own screen.",
    "recoverable": true
  }
}
```

`recoverable` is derived from the code, not chosen per call site, so a hard
failure cannot be accidentally advertised as retryable.

---

## Methods

### `hello` — token exempt

```json
{
  "protocol": 1,
  "worker": { "version": "0.1.0", "pid": 55007, "mode": "nativeAqua" },
  "space": { "id": "…", "name": "Frontend" },
  "user": { "uid": 502, "name": "_agentspace_a37f91", "home": "/Users/_agentspace_a37f91" },
  "session": { "verdict": "usable", "onConsole": false, "permitsInput": true, "windowServer": true, "mode": "nativeAqua", "phase": "WORKER_READY" },
  "display": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "scale": 2 },
  "permissions": { "screenRecording": true, "accessibility": true, "fileAccess": false },
  "requiresToken": true
}
```

`session.verdict` is one of `usable`, `isConsole`, `noWindowServer`,
`indeterminate`. Only `usable` sets `permitsInput: true`.

`worker.mode` is `nativeAqua` or `headless`. A pre-headless Worker omits it and
must retain the old Aqua-only interpretation. A headless Worker reports
`session.verdict=noWindowServer`, zero display dimensions,
`capabilities.gui=false`, `capabilities.exec=true`, and serves only
`hello`, `status`, `ports.list`, `exec` and `shutdown`.

`permissions.fileAccess` is Full Disk Access — the grant that decides whether
this account's worker may read the folders macOS protects. It is **optional**:
`screenRecording` and `accessibility` gate whether the desktop can be operated at
all, and only those two move `state` to `needsPermission`. A worker from before
this field existed simply omits it, which a client must read as "never probed",
not as "denied".

### `status`

Params: `{ "resources": "full" | "disk" | "summary" }`. `full` adds a `resources`
block (one `ps` fork); `disk` adds the same block plus the home-directory walk;
`summary` — the default — forks nothing, because the UI polls this every few
seconds and §53 wants that to be nearly free.

```json
{
  "space": "Frontend", "spaceId": "…", "uid": 502, "user": "_agentspace_a37f91",
  "state": "ready", "stateLabel": "Ready", "acceptsInput": true, "backend": "nativeAqua",
  "capabilities": { "gui": true, "exec": true, "screenshot": true, "input": true },
  "worker": true, "workerPid": 55007, "workerUptimeSeconds": 412,
  "screenRecording": true, "accessibility": true, "fileAccess": false,
  "session": { "verdict": "usable", "onConsole": false, "mode": "nativeAqua", "phase": "WORKER_READY" },
  "display": { "width": 1920, "height": 1080, "pixelWidth": 3840, "pixelHeight": 2160, "scale": 2 },
  "workspace": { "confined": true, "allowedRoots": ["…"], "writableRoots": ["…"] },
  "resources": { "cpuPercent": 8.4, "memoryBytes": 1460000000, "processCount": 47 }
}
```

A headless Worker returns `"backend":"headless"` and
`"state":"needsLogin"`. That persisted-compatible state means the Aqua desktop
is absent, while `session.phase="HEADLESS_RUNNING"` and
`capabilities.exec=true` say the background runtime is usable. Every GUI method
outside the headless set above returns the existing `NO_WINDOW_SERVER` error.

Only `"resources": "disk"` runs the walk, and the block then also carries:

```json
"diskBytes": 4823482368, "diskTruncated": true, "diskExcludesProtected": true
```

`diskBytes` is `null` when the walk did not run (never a `0`, which a client
would read as a measured empty home), `diskTruncated` means the file budget was
hit, and `diskExcludesProtected` means the walk stopped at the macOS folder gates
because this process has no Full Disk Access — so the figure is a lower bound for
part of the home, not the home. `diskTruncated` and `diskExcludesProtected` are
omitted rather than sent as `false`. See
[`security.md`](security.md) for why a metric is not allowed to enter
`Documents`.

Since 0.1.96 the answer also carries a `clipboard` block — this binary's static
clipboard-bridge capability, constants only. A worker from before it answers
without the key, and absent ≠ false; the `clipboard.push` / `clipboard.pull`
section below is where that block is described.

### `screenshot`

Params: `maxWidth` (positive int), `display` (1-based; 1 is the main display),
`path` (confined to the workspace when one is declared), `inline` (bool).

```json
{
  "path": "/Library/Application Support/AgentSpace/Runtime/…/screenshots/shot-1789712260381.png",
  "width": 640, "height": 360,
  "pixelWidth": 3840, "pixelHeight": 2160,
  "scale": 2, "originX": 0, "originY": 0
}
```

`width`/`height` describe the file that was written (after any downscale) and are
read back out of the PNG's IHDR rather than remembered from the request.
`pixelWidth`/`pixelHeight` describe the full framebuffer.

With `inline: true` the result additionally carries `pngBase64`.

**Checked before anything else:** `CGPreflightScreenCaptureAccess()`. Without the
grant the call fails `SCREEN_RECORDING_DENIED` *without invoking
`screencapture`*, because running it unpermitted can raise a TCC prompt in a
session nobody is looking at.

**Coordinates.** `scale` is the display's backing scale. Input coordinates are
**points**:

```
pointX = originX + imagePixelX * pixelWidth / width / scale
pointY = originY + imagePixelY * pixelHeight / height / scale
```

Measured on macOS 27.0, `CGDisplayPixelsWide()` returns the *point* width on a
scaled Retina display, so the scale comes from
`CGDisplayCopyDisplayMode().pixelWidth / .width` instead. See
`docs/validation.md` §2.

### `input`

```json
{ "actions": [ … ] }
```

| type | fields |
|---|---|
| `move` | `x`, `y` |
| `click` | `x`, `y`, `button` (`left`\|`right`\|`middle`), `count` (1–5), `modifiers` |
| `doubleClick` | as `click`, with `count` forced to 2 |
| `rightClick` | as `click`, with `button` forced to `right` |
| `drag` | `fromX`, `fromY`, `toX`, `toY`, `button`, `modifiers` |
| `scroll` | `dx`, `dy`, and the point `x`, `y` to scroll at — without the point nothing moves in a background session (§315) |
| `type` | `text` |
| `key` | `key` (`"cmd+l"`) **or** `keys` (`["cmd","l"]`) |
| `sleep` | `ms` (0–30000; alias `wait`) |

The answer is `{ "performed": N, "channels": [ … ] }`, where `channels` has one
entry per performed action, in order, naming what it actually did: `performed`
for a posted event, `scrolledViaAccessibility` for a scroll that moved a scroll
bar, and `scrolledViaWheel` for one that only posted a wheel event. That last
distinction is not bookkeeping: in a session that is not on the console a posted
wheel event enters the stream and reaches no app (§315), so `performed: 1` alone
would describe a scroll that moved nothing. `channels` is additive — a worker
older than it answers as it always did, and a client that does not read it is
where it was.

### Binary Frame Engine — `frame.*` + `frame.sock`

Current Desktop and Fusion clients call additive protocol-v1 methods
`frame.open`, `frame.close`, `frame.configure`, `frame.requestFull` and
`frame.stats`. `frame.open` names a `display`, `(pid, windowId, generation)`
window target, or the additive `retinaDesktop` target (`"kind":
"retinaDesktop"`) plus FPS and target pixel dimensions; it returns a stream
UUID and the per-account `Runtime/<id>/frame.sock` path. `retinaDesktop` asks
for one logical main desktop at the session's real 2× display: while such a
stream is open the worker makes that display the session's main display and
mirrors its other displays onto it, and the saved arrangement returns when the
last such stream closes — through `frame.close`, through the connection
ending, or, if the worker died mid-stream, from the marker file the next
worker start reads. A display-id target keeps working unchanged.

The frame socket is one persistent Unix connection. Its first line is a
`FrameHello` containing protocol version, account UUID, stream UUID, token,
client pid and capabilities. The worker checks all of those plus `getpeereid()`
against the configured controller UID before returning its instance UUID,
session generation and modes. A wrong token, UID, account, stream or protocol
closes the connection without a frame.

For the normal `sharedBGRA` mode the worker creates a random POSIX shared-memory
object at mode 0600, maps and immediately unlinks it, then passes the only
controller descriptor with `SCM_RIGHTS`. The socket carries fixed 52-byte
`FrameHeader`s and small `SharedFrameNotice`s; pixels never enter JSON or the
socket. Two slots are owned by socket ACKs. If both are busy, the worker keeps
only the newest CVPixelBuffer and unions damage; it never overwrites a reader
or queues historical frames. A delta names `baseSequence`; mismatch requests a
full frame. New connection, resolution, worker instance or session generation
also requires a full baseline and a new mapping.

ScreenCaptureKit supplies BGRA CVPixelBuffers and dirty rectangles to the same
CaptureEngine for displays and windows. Static frames publish no pixel payload.
Sustained high damage switches to low-latency VideoToolbox H.264 (no frame
reordering); the app decodes to a Metal-compatible CVPixelBuffer. Returning to
delta always begins with a full BGRA baseline. Desktop and Fusion both render
through one persistent Metal texture and never create an NSImage per frame.

Every captured/published frame re-checks the live session verdict. Console,
indeterminate or missing-WindowServer state stops capture and refuses output;
there is no fallback to the controller's desktop or to a disk screenshot loop.

### Legacy live preview — `preview.start`, `preview.frame`, `preview.stop`

Compatibility surface for clients predating the Frame Engine. It remains a pull
model that fits the one-request-per-connection protocol. The current GUI does
not call it. `preview.start { maxFPS }` → `{ streaming, fps }`;
`preview.frame` → `{ inline }` (base64 JPEG of the newest frame — frames captured
faster than the client pulls are dropped, newest wins); `preview.stop` closes it.

- `preview.start` is refused like every observation method: `SESSION_IS_CONSOLE`
  on a console-session worker, `SCREEN_RECORDING_DENIED` without the grant.
- A stream nobody pulls stops itself after ~10 s (`PREVIEW_NOT_RUNNING` on the
  next pull) — a viewer that crashes must not leave the worker capturing forever.
- `preview.frame` without a stream is `PREVIEW_NOT_RUNNING`, never a silent
  success.
- Every `preview.frame` pull re-evaluates the live session verdict. A Fast User
  Switch to the agent account, an indeterminate verdict, or loss of its
  WindowServer stops the `SCStream`, discards the last frame, and refuses the
  pull. Start-time safety is not treated as a lifetime grant.

### The fast input channel — `input.sock`

A GUI pointer is *state*, and the JSON RPC above is request/reply: one socket,
one encoded request, one awaited reply, per event. Measured on this machine that
was p95 3.98 ms per call (§327 row 894), which a 5 FPS preview hides and a 60 Hz
one does not. So the pointer and the keys have a second endpoint, and the rules
did not move with them — `input.sock` re-asks the session verdict, the desktop
readiness, the Accessibility grant and the human lease for **every** packet, from
the same code the RPC path uses.

`Runtime/<id>/input.sock`, one persistent Unix connection per account, shared by
the desktop viewer and every Fusion proxy of that account. Packets are fixed
binary records, all integers network byte order:

```
header 32 bytes: magic "ASFI" | version u16 | kind u16 | sequence u64 | timestampNs u64 | payloadSize u32 | flags u32
payload: a fixed struct per kind, then an optional tail (text, cursor image)
```

Client → worker: `hello` (token, capabilities, client pid, account), `pointerMove`,
`pointerDown`, `pointerDrag`, `pointerUp`, `scroll`, `key`, `type`, `humanAcquire`,
`humanRelease`, `ping`, `bye`. Worker → client: `helloAck`, `ack`, `cursor`,
`lease`. Each kind belongs to exactly one direction and the other one is refused
rather than interpreted.

The handshake proves the peer exactly as `frame.sock` does: `getpeereid()` uid
against the controller recorded by root, the account UUID, the protocol version,
and the session token compared in constant time. A wrong token gets no reply —
the connection closes.

Three things are deliberately not like the RPC path:

- **Travel is not a request.** `pointerMove` is written and forgotten; the
  newest position wins. Travel is acknowledged every 16th packet, and a
  *repeating* refusal every 32nd — the first refusal of a run and any *changed*
  one are always sent, so a client always learns that the session started
  refusing it. This is not an optimisation: answering every packet of a 500-move
  run filled the worker's socket buffer until its own write blocked and the
  connection died on a send timeout.
- **Packets are not JSON.** A fixed record per kind, so nothing has to be parsed
  to know how many bytes follow.
- **A press is a press.** `pointerDown` carries `NSEvent.clickCount` and is sent
  the moment the button goes down rather than after a three-point threshold, so
  the remote window server — which is what decides click versus drag — sees it
  while the button is still held.

Coordinates are display points for the whole-desktop targets (`desktop` names
the session's main display; the additive `retinaDisplay` role and a `display`
id are resolved against that display's own geometry and origin) and 0…1
fractions of the window for a `window` target, which the worker resolves
against the window's frame *at apply time*. A drag's basis is the frame its
`pointerDown` named: `GestureFrameStore` holds it by window identity until
`pointerUp`, so a title-bar drag that moves its own window does not chase its
tail.

`cursor` packets carry the session pointer's position and, when the shape
changed, its BGRA pixels, hotspot and size. A worker advertises `cursorShapes`
**only after measuring** that it can read its own session's cursor through public
AppKit (`NSCursor.current`, no CGS private API); until then the viewer keeps the
cursor that is painted into the frames. When the measurement succeeds mid-
connection the worker sends a second `helloAck`, which a client reads as "the
facts about this connection have changed".

### Fusion windows — `window.*`

`window.list` returns the visible layer-0 standard application windows in the
worker's Aqua session. Each record carries `id`, `pid`, app metadata, title,
frame, visibility and `generation`. The identity for every later call is the
triple `{ windowId, pid, generation }`. The catalog advances the generation
when it observes a `(pid, windowId)` disappear and later reappear, so a stale
identity cannot authorize that observable reuse. Public CGWindow metadata
cannot prove replacement that begins and ends entirely between two catalog
snapshots; destructive AX actions therefore also require a unique live
pid/title/frame match and refuse ambiguity.

The legacy `window.stream.start`, `.frame` and `.stop` use that identity. Capture uses
`SCContentFilter(desktopIndependentWindow:)`, so the returned JPEG is the
selected application window rather than the whole agent display. Like Desktop
preview, every frame pull is fail-closed and the controller retains only the
latest frame.

`.frame` also answers with `sequence`, the number of frames that stream has
captured. A client that already drew frame *N* may send `seenSequence: N`; if
nothing newer has been captured the answer is `{ "unchanged": true, "sequence":
N }` with no `inline`, so a window that is not moving stops costing a JPEG
encode, a base64 round trip and an image decode. The pull itself still happens,
because the pull is what keeps the stream's idle watchdog from reaping it. A
client that sends no `seenSequence`, and a worker too old to answer one, both
keep receiving every frame as before.

`window.input` takes the identity plus one action. Pointer actions use
`xFraction` / `yFraction` in 0...1; the worker re-reads the current global
window frame immediately before posting the event, so a moved remote window
does not make a cached coordinate dangerous. Past the geometry the action is the
**same** object `input` accepts — `button`, `count`, `modifiers`, `dx`, `dy` —
because the worker resolves the fractions and hands the result to the same
parser, rather than maintaining a second dialect. `type` and `key` reuse the
normal input action shapes. Returns `{ "performed": N, "channel": "…" }`, with the
same vocabulary `input` reports in `channels`.

Direct Fusion interaction holds a five-second human input lease; ordinary
`input` calls during that lease fail `INPUT_BUSY_BY_HUMAN`. The lease is claimed
by a deliberate gesture, and `window.human.claim` lets a proxy claim it when the
button goes *down* instead of when the finished gesture is posted. It takes the
identity and nothing else, performs no input, activates nothing, and answers
`{ "claimed": true, "remainingSeconds": S }`.

A `move` with no button held — pointer travel across the proxy — is the one
action that never claims the lease. It is forwarded only while a lease someone
else already took is still live, and then without activating or raising anything;
otherwise the answer is `{ "performed": 0, "skipped": "hover" }`. Crossing a
proxy with the mouse must not change which application the agent is working in.

`window.activate` activates the owning pid. `window.close` maps the CG window to
exactly one AX window by pid, title and frame (±5 points) and refuses ambiguous
matches instead of guessing. `window.minimize` is registered for compatible
clients; the V4 app minimizes its local proxy and stops capture without changing
the remote window.

**Console refusal covers observation too.** The same `SESSION_IS_CONSOLE`
verdict gates every method that observes or manipulates the GUI session —
`screenshot`, `apps`, `launch`, `quit`, `forceQuit`, `activate` and all `ax.*`.
A console-session worker serves only `hello`, `status`, `exec` and `shutdown`:
on the console, the framebuffer and window list belong to the user, and §54
forbids a screenshot of the user's desktop.

**The order of checks is the safety contract:**

1. **Session verdict.** `isConsole` → `SESSION_IS_CONSOLE`.
   `indeterminate` → also `SESSION_IS_CONSOLE` (fail closed). `noWindowServer` →
   `NO_WINDOW_SERVER`.
2. **Accessibility.** Absent → `ACCESSIBILITY_DENIED`.
3. **Whole batch validated.** One bad action performs *nothing*; the error names
   the offending index.
4. **Coordinates** checked against the real display → `INVALID_COORDINATE`.
5. **A keyboard action needs a frontmost app** → `NO_INPUT_TARGET`. A `type` or
   `key` with nothing focused is a silent no-op, and a silent no-op is worse than
   an error because the caller believes it worked. Pointer actions are excluded:
   the window server hit-tests them against the point they name, so a click has a
   target on the Dock or the bare desktop, and refusing it would block the only
   input that can open a window in a session that has none (§322).
6. **Perform.** Nothing above this line has a side effect.

Every event is posted with `CGEvent.post(tap: .cgSessionEventTap)`. The function
that posts takes no tap parameter, so `.cghidEventTap` — the global entry point
that the window server routes to whichever session is *on the console* — is
unreachable from the code by construction.

Limits: 512 actions per call, 10000 characters per `type`, 30000 ms per `sleep`,
120000 ms of sleep per batch.

### `apps`

Every app in the session, `regular` **and** `accessory`, each with its `policy`.
Omitting accessory apps makes every launch of a menu-bar app look like a failure.

```json
{ "count": 62, "apps": [ { "pid": 5852, "name": "Zed", "bundleId": "dev.zed.Zed", "path": "/Applications/Zed.app", "policy": "regular", "active": true } ] }
```

### `apps.available`

Every application **installed** in the session, as opposed to the ones running.
The Fusion app picker shows this before anything has been launched; an agent that
wants to start something uses it to find out what exists.

Params (all optional):

| field | meaning |
|---|---|
| `query` | case-insensitive match against name, bundle id or file name |
| `limit` | cap on the reply, default 250 |
| `icons` | default **true**: a 32-point PNG, base64, per app |
| `all` | default **false**: include menu-bar agents and background-only services |

The default list is the *regular* apps — a person can open one and look at it,
which is what a picker is for. Measured in the agent account's session on
2026-09-23: the six search roots hold **372** applications, of which **224** are
regular; the rest are `/System/Library/CoreServices` daemons (`AddPrinter`,
`AddressBookUrlForwarder`, `AccessibilityUIServer`) that have no window to fuse.
Both of those flags are read from `LSBackgroundOnly`/`LSUIElement`, spelled as a
boolean in some bundles and as the **string** `"1"`/`"YES"` in others.

```json
{ "count": 2, "total": 224, "truncated": false,
  "roots": ["/Applications", "…", "/Users/agentuse/Applications"],
  "apps": [ { "name": "Safari", "bundleId": "com.apple.Safari", "version": "27.0",
              "path": "/Applications/Safari.app", "pid": 887, "icon": "iVBORw0…" } ] }
```

`total` is the list's size **before** `query`, so a client can say "2 of 224"
rather than leaving a person unsure whether the search worked or the scan
failed. `pid` is present only while that app is running in the session, which is
how a picker knows to offer 「显示窗口」 instead of a second copy. `roots` is where
the scan looked — the same list `launch` searches when given a name, so an app
the picker offers is an app `launch` can find.

Additive at protocol version 1: `apps` keeps answering exactly what it always
has, and a worker that predates this method answers the ordinary `unknown
method` error, which is what the CLI reports verbatim.

### `launch` / `activate` / `quit` / `forceQuit`

Params: `{ "app": "Google Chrome" }` — a name, a bundle id, or an absolute path
to a `.app`. `launch` also takes `timeoutSeconds` (default 30).

`launch` does **not** trust `open`'s exit code: it waits until the app has a pid
and, for a regular app, until it owns an on-screen window. A menu-bar app never
owns one, so the window wait is bounded to half the timeout rather than stalling
every `LSUIElement` launch.

### `exec`

Params: `command`, `cwd`, `env` (object of strings), `timeoutMs` (1–3600000),
`stdin`.

```json
{ "exitCode": 0, "signal": null, "timedOut": false,
  "stdout": "…", "stderr": "", "duration": 25, "truncated": false }
```

- Runs as the **Space's own user**, via `/bin/sh -c`. There is no `sudo` path and
  no helper round-trip.
- `HOME`, `USER`, `LOGNAME`, `TMPDIR` are forced to the agent user's own, never
  the caller's. `DISPLAY` is removed.
- The child gets its own process group (`POSIX_SPAWN_SETSID`), and
  `POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF` are set because connections are
  served on libdispatch threads that run with signals blocked, and that mask
  survives `exec`.
- On timeout: SIGTERM to the group, 2 s grace, SIGKILL. `timedOut: true` forces
  `exitCode: null` so a timeout is never mistakable for a clean exit.
- A non-zero exit is a **normal result**, not an RPC error.
- Output is capped at 4 MiB per stream; the tail is kept and `truncated` is set.
- `cwd` is confined to the Space's declared roots when it has any
  (`WORKSPACE_DENIED` otherwise).
- Commands on the refusal list fail `EXEC_DENIED`. That list is a guardrail
  against mistakes and prompt injection, **not a sandbox** — the containment is
  the uid. See `docs/security.md`.

### `ax.snapshot` / `ax.frontmost` / `ax.windows` / `ax.perform`

`ax.snapshot`: params `pid` (defaults to frontmost), `maxDepth` (12),
`maxNodes` (2000), `interestingOnly` (true). Returns a bounded breadth-first walk
with role, title, description, value, identifier, enabled, focused, valueSettable, frame
(including `centerX`/`centerY` for clicking) and the supported actions.

`ax.perform`: params `pid`, `action` (`"AXPress"`, or `click: true` to find the
element and click its frame centre through the session event tap), plus the
predicate `role`, `titleContains`, `identifier`.

Bounded on both depth and node count: a browser accessibility tree is tens of
thousands of nodes and walking one unbounded would wedge the worker.

### `ax.elementAt` / `ax.setValue` (additive at version 1)

`ax.elementAt`: finite `x`, `y` in desktop points; returns `pid`, `point`,
`element`, and application name/bundle ID when available.

`ax.setValue`: `pid` (default frontmost), selector `role`, `titleContains`,
`identifier`, and `value` (string/finite number/boolean; strings up to 1 MiB).
At least one nonempty selector must match **exactly one** element in the bounded
walk. Multiple matches, a search exceeding the node budget or a non-writable
AXValue return an error. Snapshot `valueSettable` helps choose the operation.
Success is `{ "written": true }`, without echoing the value. Explicit AX PIDs
must belong to an application registered in the Worker's own session.

### `resource.open` / `clipboard.read` / `clipboard.write` (0.1.82+)

All three recheck the background desktop session before any observation or
mutation, including clipboard access. They remain authenticated methods at
protocol version 1; an older Worker responds `METHOD_NOT_FOUND`.

`resource.open`: `resource` is an absolute local path or a URL with scheme
`http`, `https`, `file` or `x-apple.systempreferences`. Web URLs require a host
and cannot embed credentials; file URLs must be local. The Worker opens it via
NSWorkspace in its own session. This does not request or grant TCC permissions.
Success is `{ "opened": true }`.

`clipboard.read`: returns `{ "hasText": true, "text": "…" }` or
`{ "hasText": false, "text": null }` for a non-text clipboard. Text over
1 MiB fails rather than being silently truncated.

`clipboard.write`: `text` (UTF-8, up to 1 MiB, empty permitted), replacing all
existing formats with plain text. Returns `{ "written": true, "bytes": N }`.
The CLI transports both clipboard writes and AX scalar writes on stdin; MCP
error context and the acknowledgement contain no supplied text.

### `clipboard.push` / `clipboard.pull` (0.1.96+)

The person's clipboard crossing into an agent's desktop, and back. Both begin
with `requireDesktopSession`, so a worker whose session is on the physical
console refuses before it reads, moves or writes anything — that refusal is the
product (AGENTS.md §3).

The transfer is **on demand**: the person's board is read once, at the ⌘V they
press in a Desktop Viewer or Fusion window, and written only after a ⌘C for which
the agent's board actually changed. Nothing polls and nothing mirrors; there is no
wire method meaning "make these two boards agree".

**Why a directory, not a payload.** `NSPasteboard.general` is per Aqua session, so
the person's board and the agent's are two different boards and a paste is a
*transfer*. And the agent account cannot read the person's home, so a file cannot
cross as a path: the bytes cross **by value** through the account's own runtime
directory, which already carries the two-user inherited ACL
(`RuntimePaths.applyACL`):

```text
/Library/Application Support/AgentSpace/Runtime/<uuid>/clipboard/
  inbox/<batch>/…    written by the controller; read and moved by the worker
  pasted/<batch>/…   the worker's copy of inbox files — what the agent's
                     clipboard points at, so it outlives the transfer
  outbox/<batch>/…   the worker's copies of agent-side files, which the
                     controller copies out and puts on the person's board
```

The three sides are separate because each answers a different question: `inbox/`
is "the bytes for this request" and is spent once carried; `pasted/` is "what the
agent's board points at", so a paste ten minutes later still finds the file; and
`outbox/` exists only long enough for the controller to take its own copy, because
the person's paste must survive the agent's next copy. Inside a batch the items sit
in `items/`, and staged text, when there is one, sits beside that directory as
`text.txt` — so a copied file called `text.txt` cannot collide with it. A batch
name is the only user-influenced component of a staged path, so it is validated
(plain letters, digits and `-`, at most 64 bytes) rather than escaped.

| Limit | Value |
|---|---|
| Plain text | 1 MiB (1,048,576 bytes) — the same number `clipboard.read`/`clipboard.write` enforce |
| Items per transfer | 32. A folder counts as **one** item, however many files are inside it |
| Bytes per transfer | 128 MiB (134,217,728 bytes) |
| Batches kept per side | 8, or 512 MiB, whichever comes first |
| Unused batch retention | 7 days |

Both clipboards hold *paths*, so deleting a batch breaks a paste that has not
happened yet. The sweep is therefore generous and ordered: anything untouched for
seven days goes first, then the oldest while a side is over 8 batches or 512 MiB —
and the newest batch is never removed, however large, because it is the one a
paste is about to use. The budgets are re-checked on the receiving side rather than
trusted from the sender, but each is enforced by the rule that fits it: text over
1 MiB is refused (`push` re-validates it, `pull` asks the board for it and fails
`BAD_REQUEST`), a `files` list over 32 items has its tail dropped with
`truncated: true`, and the 128 MiB bytes budget is enforced where each copy is
actually made — the controller bounds its own staging before it calls `push`, and
`pull` bounds what it copies out of the agent's board.

**`clipboard.push`** — params
`{ "batch": String, "text": String?, "files": [entry], "hasText": Bool? }`.

- `batch` is the `inbox/` batch name the controller staged its bytes in. Required.
- `text` carries a *short* selection inline (the GUI inlines at 64 KiB or less).
  A large one does not travel here: one JSON line is capped at 1 MiB (`Framing`)
  and escaping can multiply a string, so the controller writes the text to
  `<batch>/text.txt` and the worker reads it with the same bound. `hasText` says
  whether such a file exists; absent means "look for one", which is what a staged
  push sends.
- `files` entries are `{ "name", "path", "bytes", "directory" }`. Only `path` is
  load-bearing — the name, the size and the directory flag are advisory, because
  the worker measures the copy it makes and sanitizes the name it creates.

Every path must resolve inside `inbox/` (`ClipboardStaging.contains`, which
resolves symlinks and delegates to `WorkspaceGuard`). A path outside it, an entry
without an absolute path, or a symbolic link is `BAD_REQUEST`. The worker **moves**
the files: it copies them into `pasted/` and then removes the inbox batch, in that
order, so a failure midway leaves the bytes recoverable. A text-only push leaves no
empty `pasted/` batch behind.

```json
{ "written": true, "textBytes": 62, "files": 2, "totalBytes": 14,
  "truncated": false }
```

Counts only — never the names and never the bytes. `truncated` means part of the
copy did not fit; the board is still written with what did, because the ⌘V that
follows must find what the person copied rather than the agent's previous
clipboard.

**`clipboard.pull`** — params `{ "waitMilliseconds": Int?, "knownChangeCount": Int? }`.

`knownChangeCount` is the agent board's `changeCount` from an earlier read. When it
is present the worker polls that one integer every 25 ms until it differs or the
wait runs out, because the ⌘C the person pressed reaches the agent as an
asynchronous keystroke and the reply cannot be there the instant the caller asks.
`waitMilliseconds` defaults to 800 and is clamped to 0…2000; with no
`knownChangeCount` there is nothing to wait for and the call answers at once. The
wait is a series of one-value hops on the clipboard lane rather than one long hold
— a ⌘V arriving during a waiting ⌘C must not queue behind two seconds.

```json
{ "text": "…", "hasText": true,
  "files": [ { "name": "note.txt", "path": "…/outbox/…/items/note.txt",
               "bytes": 9, "directory": false } ],
  "totalBytes": 9, "truncated": false,
  "batch": "6E8A6026-…", "changeCount": 7 }
```

`batch` is the `outbox/` batch's **name**, not a path — the controller derives the
directory from the same runtime path, and a plain name is what
`ClipboardStaging.isSafeBatchID` can keep checking. It is `null` when no files were
copied (a text-only answer still carries its `text`). `changeCount` is the board's
count at the moment it was read, so a caller that was waiting can tell "nothing
new" from "read it again". Unlike `push`, `files` here is the list of copies, not a
count. Text over the limit is `BAD_REQUEST`, the same rule as `clipboard.read`:
the caller is told rather than handed a truncated selection it would believe was
whole.

**Symbolic links ride neither direction.** A link is the one item that would carry
a *path* across instead of bytes, and a **broken** link cannot be resolved at all:
`fileExists` follows the link, reports it absent, the resolver falls back to its
enclosing directory, and the path then passes a containment test that a working
link to the same target fails (measured, validation §397 row 1327). The two
directions enforce it differently, and the difference is deliberate: `push`
refuses the **whole request** with `BAD_REQUEST` "does not carry symbolic links",
because a request that named a link is not one the worker can vouch for; `pull` and
`ClipboardTransfer.stage`/`collect` **skip** the link and set `truncated`, because
one unreadable entry among a multi-file copy must not lose the rest. A folder
copied whole is checked as one item — its own name, not its contents — so a link
*inside* a copied folder travels as a link, pointing at something the agent account
still cannot read.

One consequence worth knowing before writing a client: because `push` refuses
rather than skips, a `files` list containing a link also costs the request its
`text`. The shipped GUI therefore filters links out of the person's own copy before
listing them — `FileManager.copyItem` preserves a link, so without the filter the
staged copy would be a link inside `inbox/` and one Finder-copied link would sink a
paste that was otherwise fine. The GUI skips it and reports "some of the clipboard
did not fit", on the same footing as an over-limit item, so the text and the other
files still arrive. `push` keeps refusing (a request that names a link is not one
the worker can vouch for); `pull` and `ClipboardTransfer.stage`/`collect` skip and
set `truncated`.

**One board, one lane.** A `NSPasteboardItem` that has passed through
`writeObjects` can never be written again: AppKit raises
`NSInternalInconsistencyException` inside the call and the process dies with
SIGABRT, which is not a catchable Swift error. So every board access in the worker
goes through one serial queue, and every item is built fresh for the write it
belongs to. The lane is deliberately not the main queue — that process's main
thread is parked in `accept()` for its whole life, so `DispatchQueue.main.sync`
would deadlock rather than hop. `clipboard.read`/`clipboard.write` take the same
lane; their params and results are unchanged.

**Recovery: an older Worker.** Both methods are additive at `protocolVersion = 1`,
and both are in `WorkerCompatibility.postV1Methods`. A worker from before 0.1.96
answers `METHOD_NOT_FOUND`, which that list turns into `recoverable: true` with
`recoveryHint: "reinstallWorker"` — the existing typed 「reinstall the worker」
path, not a protocol failure.

How a client learns this *before* offering the bridge is `status`, which carries
this binary's static capability. Constants only — no pasteboard read and no
directory walk — so a 2–5 s status poll pays nothing for it, and it answers even
when the desktop is not ready:

```json
"clipboard": { "bridge": true, "files": true,
               "maxTextBytes": 1048576, "maxFiles": 32,
               "maxFileBytes": 134217728 }
```

A worker that predates the bridge answers `status` with **no `clipboard` key at
all**, and absent ≠ false: 「cannot」 is a `false` in `bridge`, while a missing key
means nobody was asked, which a client must not render as a refusal (a sleeping
account has not been asked either).

No new error codes: `BAD_REQUEST` for a malformed request, a refused path, a
symbolic link, an unsafe batch name or an oversized/undecodable staged text;
`INTERNAL_ERROR` when the board or a staging directory could not be written; and
the existing `SESSION_*` / `NO_WINDOW_SERVER` codes from the session gate.

### `systemSettings.open`

Params: `{ "pane": "accessibility" | "screenRecording" | "fullDiskAccess" }`.
Opens that privacy pane **in the attached account's own Aqua session** — the
worker is the only process that can do it, and a controller that opened the URL
through its own `NSWorkspace` would show the human's settings instead, which is
the confusion the whole feature exists to remove.

`SystemSettingsPane` (in Core) is the closed allow-list of `x-apple.systempreferences:`
anchors; no other destination is reachable through this method. Each pane is
paired with the silent pre-check that makes the worker appear as a row the user
can switch on: `AXIsProcessTrustedWithOptions(prompt:)`,
`CGRequestScreenCaptureAccess()`, and for Full Disk Access one deliberately-gated
read (`FilePrivacy.registerForFullDiskAccess`). macOS never prompts for that last
grant — a gated open is simply denied — so without the attempt there is no row
to approve.

### `shutdown`

Params: `reason`. Replies, then exits 0 after 0.2 s so the reply is delivered.

---

## Error codes

Every code, and what a caller should do. `recoverable` is derived from the code.

| Code | Recoverable | Meaning |
|---|---|---|
| `SESSION_NOT_READY` | yes | No usable background session |
| `SESSION_IS_CONSOLE` | yes | The session is the physical console, **or its state could not be determined** |
| `NO_WINDOW_SERVER` | yes | No window server in this session |
| `WORKER_OFFLINE` | yes | Nothing listening on the socket |
| `HELPER_UNAVAILABLE` | yes | The privileged helper is not installed or did not answer; install it from the app |
| `HELPER_REJECTED` | yes | The helper answered and refused — bad argument, a non-AgentSpace account, or a caller whose code signature failed the check |
| `WORKER_IS_ROOT` | **no** | The worker refused to run as root |
| `ACCESSIBILITY_DENIED` | **no** | TCC Accessibility missing; an agent cannot fix this by retrying |
| `SCREEN_RECORDING_DENIED` | **no** | TCC Screen Recording missing |
| `INVALID_COORDINATE` | **no** | Off-display, negative, or non-finite |
| `INVALID_ACTION` | **no** | Malformed action batch; nothing was performed |
| `NO_INPUT_TARGET` | yes | Nothing focused to deliver a keyboard event to; pointer input is never refused for this |
| `INPUT_BUSY_BY_HUMAN` | yes | A person interacted with a Fusion proxy in the last five seconds |
| `APP_NOT_FOUND` | yes | No such app in this session |
| `APP_LAUNCH_TIMEOUT` | yes | Launched, never registered |
| `WORKSPACE_INVALID` | **no** | The workspace reference does not resolve to a prepared workspace |
| `PREVIEW_NOT_RUNNING` | yes | `preview.stop` (or a frame request) with no live preview stream |
| `APP_NOT_RUNNING` | yes | Not running, so cannot be quit or activated |
| `WORKSPACE_DENIED` | **no** | Path outside the Space's roots, or a read-only root |
| `COMMAND_TIMEOUT` | yes | The process group was terminated |
| `EXEC_DENIED` | **no** | On the refusal list |
| `UNAUTHORIZED` | **no** | Missing or wrong session token |
| `BAD_REQUEST` | **no** | Malformed request |
| `METHOD_NOT_FOUND` | **no** | Unknown method |
| `PROTOCOL_MISMATCH` | **no** | GUI, CLI and worker are different builds |
| `INTERNAL_ERROR` | **no** | A bug; export diagnostics |

## The `unavailable` envelope

Client entry points (the CLI's `--json` failures, and the MCP server's errors)
surface a failure as plan §2 requires:

```json
{ "status": "unavailable", "reason": "SESSION_IS_CONSOLE",
  "ok": false,
  "error": { "code": "SESSION_IS_CONSOLE", "message": "…", "recoverable": true },
  "fix": "…" }
```

There is deliberately **no variant of this value that means "carry on in the
user's session"**. That is the whole point of the type: the failure case is
first-class and typed, so no caller can catch it and be tempted to fall back.

## Server/client behaviour worth knowing

- **Signal mask.** The worker serves connections on libdispatch threads with most
  signals blocked, and that mask survives `exec`. `exec` therefore spawns with an
  explicit empty mask and default dispositions; without it a timed-out child
  would ignore SIGTERM until the SIGKILL.
- **Client disconnect.** A failed write (EPIPE; `SIGPIPE` is ignored
  process-wide) or EOF marks the peer gone and stops further writes. Clients must
  keep the socket open until they have read the full response line.
- **Stale sockets.** The worker unlinks the socket before binding. A socket file
  whose worker has died is removed on the next start rather than causing
  `EADDRINUSE` forever.
- **`sun_path` is 103 bytes.** The default layout uses 83. An over-long root is
  detected and refused rather than silently truncated into a socket nobody can
  find; `agentspace doctor` reports the budget.

## Hand-testing with `nc`

```bash
sock=/Library/Application Support/AgentSpace/Runtime/<uuid>/worker.sock

printf '{"protocol":1,"requestId":"1","method":"hello"}\n' | nc -U "$sock"

token=$(cat /Library/Application Support/AgentSpace/Runtime/<uuid>/token)
printf '{"protocol":1,"requestId":"2","token":"%s","method":"status","params":{}}\n' "$token" | nc -U "$sock"

printf '{"protocol":1,"requestId":"3","token":"%s","method":"screenshot","params":{"maxWidth":640}}\n' "$token" | nc -U "$sock"
```

Use plain `nc -U`, not `nc -N -U`: `-N` half-closes after stdin EOF and the worker
reads that as a client disconnect.
