# Native Aqua and headless Worker backends

AgentSpace keeps the existing macOS-account product. A headless Worker is a
second execution mode for that same account and runtime. It is not a virtual
machine, a container, a fake Aqua session, or permission to drive the human's
desktop.

## Backends

| Backend | Starts | What it can do | What it cannot do |
|---|---|---|---|
| Native Aqua | Existing `gui/<uid>` session | Existing desktop, capture, input, Accessibility, clipboard and app control | Its Worker cannot start until macOS has created that account's GUI session |
| Headless | System `LaunchDaemon` with `UserName` | `hello`, `status`, `exec`, `ports.list`, `shutdown` | Screenshot, input, Accessibility, clipboard, app, window and frame methods, which refuse with `NO_WINDOW_SERVER` |

The GUI LaunchAgent and the headless system LaunchDaemon use the same Worker
label in different launchd domains and the same per-account runtime. Only one
can hold `worker.lock` and bind `worker.sock`.

## Session state

The live state is derived from the helper's Aqua-session probe plus the
Worker's mode and status:

- `NO_SESSION`
- `HEADLESS_RUNNING`
- `GUI_SESSION_READY`
- `WORKER_STARTING`
- `WORKER_READY`
- `DESKTOP_LOCKED`
- `NEEDS_LOGIN`
- `FAILED`

`backend` and `session.phase` are additive protocol fields. The persisted
`SpaceState` values do not change. A headless account therefore remains
`needsLogin` in `Spaces/index.json`, which older AgentSpace versions can still
decode, while the new UI displays **Headless running** from the live Worker.

## Lifecycle

`installWorker` installs both launchd definitions under the existing privileged
helper boundary:

- `~/Library/LaunchAgents/<worker-label>.plist` has
  `LimitLoadToSessionType=Aqua`.
- `/Library/LaunchDaemons/<worker-label>.plist` has `UserName`, `RunAtLoad`,
  restart-on-abnormal-exit, `--headless`, and no Aqua session restriction.

The helper starts the headless daemon when `gui/<uid>` is absent. When the
account has an Aqua domain, it stops only AgentSpace's exact headless job and
starts the existing GUI LaunchAgent. This uses `launchctl enable`, `bootstrap`,
`kickstart` and `kill` against AgentSpace's service label. It never runs
`launchctl bootout system`. Detach also disables that exact label before the
plist is removed.

On reboot, macOS loads the root-owned system plist without a GUI login. On
disconnect, the helper terminates that exact job, disables its label and removes
the plist. At the next boot, no absent plist can be reloaded.

## Compatibility and safety

- Wire protocol remains version 1.
- Existing method names, device paths, Worker versioned path, GUI LaunchAgent
  label and `gui/<uid>` behavior are unchanged.
- `HelperRequest.allowHeadless` is additive and absent by default. An older
  App therefore keeps the original Aqua-only install/start behavior even if a
  newer helper is already running.
- Old status readers ignore the additive `backend`, `session.mode`,
  `session.phase` and `capabilities` fields.
- `SpaceState` gains no new persisted raw value.
- The headless process runs as the attached standard user, not root.
- Headless startup and `hello`/`status` do not query WindowServer, Screen
  Recording, Accessibility or display geometry. Those capabilities are reported
  unavailable until a native-Aqua Worker starts.
- It creates no WindowServer session, does not call Screen Sharing, does not
  change the console user, and does not modify VPN, DNS, routes, interfaces,
  Network Extensions or system settings.
- GUI methods have one centralized headless refusal before their implementation
  can run.

## Verification

Unit and real-process coverage lives in:

- `tests/Unit/WorkerBackendTests.swift`
- `tests/Safety/HeadlessWorkerTests.swift`

`scripts/headless-native-verify.sh` records the real-Mac pre-reboot and
post-reboot checks. Reboot recovery, GUI login reuse, logout fallback and VPN
continuity must be run on a real Mac and recorded in `docs/validation.md`.
`scripts/headless-launchd-smoke.sh` separately proves that launchd can spawn
this Worker, answer a real socket request, execute a command, restart it and
stop it cleanly in the current user's GUI domain. It does not stand in for the
system-domain `UserName` and reboot checks.
