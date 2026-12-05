# Project status — V3 handoff

Read this first when resuming AgentSpace. The binding product direction is
[`docs/v3-plan.md`](v3-plan.md); detailed historical evidence remains in
[`docs/validation.md`](validation.md).

Last updated: 2026-12-06 on `master`. Current public release: **0.1.116**.

## The agent sign-in rewrites the physical panel's mode (§417)

Measured twice on the owner's Mac (2026-12-05 22:52, 2026-12-06 00:10): while
`ScreensharingAgent` created and deallocated a `3840×2160` virtual display for the
agent desktop, the built-in panel fell from `1800×1169` to `1512×982` and its mode
list came back with 10 entries, **all 1×** — "More Space" could not be chosen
again until the next login. Re-applying the current mode does not rebuild the
list, and ending the agent session needs root.

What does work: a `CGDisplayMode` captured before the rewrite still applies
afterwards, even when it is no longer enumerated (measured on the degraded
display: a captured 1512×982 object was set while absent from the list). So
0.1.115 captures the panel's mode before `NSWorkspace` opens Apple's window and
puts it back in `.connected`, `fail`, `failRepair` and `stop`
(`MainDisplayModeSnapshot`, `DisplayModeGuardTests`). Recovering a machine that is
already degraded still needs one logout or restart, because only a fresh
WindowServer enumeration rebuilds the list.

0.1.116 adds the second half measured at 00:42: after the Screen Sharing window
closes, the session can keep a display entry that delivers no frames at all
(`desktop ready`, no gap, 1512×982) while WindowServer logs `display = NULL` — a
zombie display. A viewer that never receives a frame now stops after four silent
connections instead of reconnecting every five seconds (§418).

## A closed Screen Sharing window leaves no display, and the record cannot be written (§416)

Two facts measured on 2026-12-05, both from the owner's machine after 0.1.113 was
installed and he opened the agent desktop through it.

**The write is refused.** The §415 correction ran for real and macOS answered
`kSCStatusAccessError` (SCError 1003) every time: the console-user record is
write-protected on macOS 27. The attempt stopped being made; the app now reports
it once per run and never retries (`ConsoleUserRecordWiringTests`). So 0.1.113's
central claim is **refuted on this OS**, and the working arrangement is: agent
desktop first, VPN second — or a VPN client that does not gate on that record.

**The desktop outlives its display.** A High Performance Screen Sharing window
owns the agent's virtual display. Closing the window left `loginwindow` and the
worker running with no display at all, while the worker still called the session
ready: the viewer opened on nothing, and WindowServer logged
`WSDisplayStreamGetDisplay: display = NULL` every ~1.5 s until AgentSpace was
quit — the flicker the owner reported (rows 1489–1490). Core now has a
`DesktopGap.display` fact filled from `CGGetActiveDisplayList` inside the
session; a display-less session is not ready, Open Desktop reopens Apple's client
(which reconnects without a login and gives the session a display again), and an
open viewer closes itself instead of reconnecting forever (row 1491).

0.1.114 carries these fixes and is published (rows 1493, 1495). Its gate: layers 1–3
on the runner and locally; layer 4 not runnable (no agent desktop during the round).
The restart that followed the round also restored the display's saved 1800×1169 mode
and put the console-user record back on the human account, so a normal main-account
login is the recovery path for both.

## One-click native desktop launcher and 0.1.113 (§414)

The owner rejected 0.1.112's `NEEDS_LOGIN` stop and repeated the product goal:
from the main account, one click must start or reopen the standard AgentUse
Aqua desktop without manually switching users. 0.1.113 restores the explicit
Apple Screen Sharing path and asks for High Performance with one virtual
display. The system client still owns password entry and login selection.

`Open Desktop` now carries the whole path. A missing or locked session hands
the same click to `AccountLoginController`, which starts the loopback relay,
opens the system client, waits for a fresh helper verdict naming the target
UID, prepares the Worker, and only then opens the Desktop Viewer. The existing
account panel, Use Existing Desktop path, headless Worker, CLI and MCP remain.

The URL builder admits only a loopback TCP relay and the High Performance
virtual-display options. AgentSpace starts no external listener, stores no
password, terminates no Screen Sharing process, and never substitutes the main
GUI session. The full Swift suite and the other two local layers pass on the final tree
(validation §415 row 1486).

Build **651** from code commit `02e033f` is Developer ID signed, notarized, stapled and
Gatekeeper-clean. Apple accepted app ZIP `f0bf7ac7-c956-49d8-9e0e-2356421600e0` and DMG
`aa7ef648-55c7-41d3-9d10-c5d37f62fdbd`. The candidate is `dist/AgentSpace-0.1.113.dmg`,
29,860,758 bytes, SHA-256
`ea6c0affeebde2cf7ebdd9b2579cb9deb8fb78321fbc43fac4c999a2dd8435e5`,
App CDHash `5fc564016cc57ebeba211dc26ed830fe6f8b332a`. It replaces build 645, which
predated the sign-in panel fix (row 1475), the abandoned-window fix (row 1476) and the
console-user correction of §415.

The retained controller also learns when the last Screen Sharing connection
closes and drops that account's launcher state. A later Open Desktop click can
therefore start a fresh login instead of being blocked by the previous
connection's `.connected` phase.

Apple's log from the partial real-machine run records the existing
off-console AgentUse session being attached with
`wantConsole=0 createLoginWindow=0` and then
`set virtual display count to 1`. That evidence does not yet cover a fresh
login with the main account's VPN connected. At the time of the run both
desktops were locked, both OpenVPN profiles were disconnected, and OpenVPN
reported its extension terminated mid-session. Row 1485 says what can and cannot be claimed about VPN continuity; the
acceptance run is still owed. The console UI gate refused with exit 3 while the
main session's screen was locked and ran once when it was unlocked (row 1488).
The system-domain script also refuses before changing anything because no
VPN profile is connected.

## The console-user record is what OpenVPN watches (§415)

The §414 candidate cannot keep a connected VPN, and the reason was read rather
than guessed. OpenVPN Connect's tunnel extension watches the system-wide
`State:/Users/ConsoleUser` record (`[FUS] watching console-user changes`,
`console switched to uid=… — disconnecting VPN`, `owningUid=… != currentConsoleUid=…
— refusing`), and `-[Login1 doLogin]` in `loginwindow` rewrites that record's
top-level identity at **every** login — the live log shows it for the Screen
Sharing login at 10:41:30 on 2026-12-05, with no condition on a virtual display
or on `wantConsole`. The per-session console flag that row 1467 watched was
never the thing OpenVPN reads (row 1418 had measured the same flag unchanged
for the plain request).

0.1.113 therefore also carries a correction. `ConsoleUserRecord` (Core) names a
correction only when the record says another uid while its own per-session flag
puts the asking account on the console. `HelperOperation.restoreConsoleUserRecord`
(the closed list, now 14) checks that the asking process runs as that account
and writes the rule's dictionary back on the rule's key — the same write
`SCDynamicStoreSetConsoleInformation` makes for `loginwindow`. The app reads the
record on every status tick and asks right after a login finishes; a refusal is
said once, a missing or outdated helper is the helper state's to report.

What this does not do: prevent the disconnect at the instant of a fresh agent
login while a tunnel is up. That write is `loginwindow`'s and that watcher is
OpenVPN's. After it the record is put right within one tick, so the tunnel can
be reconnected and stays usable — which the stale state never allowed without a
restart. Signing in to the agent desktop *before* connecting the VPN avoids the
disconnect altogether.

Open on this machine: the helper's write has not been exercised (it needs the
installed helper, i.e. the owner's administrator approval) and the post-correction
VPN connection is unmeasured. The console UI gate ran once on build 651 — 15 passed,
1 failed on the gate's own retired 0.1.112 rule, since corrected — and has not been
re-run (row 1488). Nothing is pushed and nothing is published.

## Existing-desktop safety and 0.1.112 (§413)

The owner's 0.1.111 screenshot was reproduced from the logs, not guessed. At
07:47:59 `loginwindow` created a new AgentUse GUI login. OpenVPN then logged the
console-user switch and disconnected the main account's tunnel. The headless
Worker had already been running since 07:45:47 and was stopped only after that
login, so it did not cause the disconnect.

0.1.112 removes AgentSpace's Screen Sharing and `vnc://` launch path. Every
desktop surface now checks a fresh helper session, prepares only an already
existing Aqua desktop, and checks the same UID once more before creating a
viewer. A missing session returns `NEEDS_LOGIN` without starting, stopping or
reinstalling a background Worker. **Start Agent** uses the existing Aqua
session when present and otherwise keeps headless CLI/MCP/exec available.

The helper no longer scans `/bin/ps` and signals processes by UID/prefix. It
controls only the exact AgentSpace launchd job, reuses an already healthy
headless PID, waits for that job to exit before an Aqua switch, and continues to
avoid `launchctl bootout system`.

Published 0.1.112 (build 641): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.112),
[source](https://github.com/misswell/AgentSpace/commit/7cb68bdd73a198167085cfbd19d109191373b07e),
[Actions](https://github.com/misswell/AgentSpace/actions/runs/47453248927).
The full local four-layer gate passed before publication: 1078 Swift tests with
7 skipped and no failures, 19 updater checks, 31 MCP tests with 30 passed and
one skipped, the live MCP smoke, and 16 UI checks with no failures. The runner
then passed its gate, signing, notarization and publication jobs. The official
DMG is 29,026,298 bytes with SHA-256
`b7c3dce1e54530a5dbe3331aed031afe3881a70e1d6d73a13897862c44b29637`;
`releases/latest` answers v0.1.112, and the official build 641 passed the UI
gate locally after download.

The installed build reused AgentUse's existing desktop without a `doLogin`,
console-user change, VPN-state change, default-route change, interface-address
change or System Extension change. Connected-VPN live reuse and the earlier
system-domain reboot gate remain separate checks because both OpenVPN profiles
were disconnected and macOS currently reports a stale aggregate ConsoleUser.

## Native headless Worker backend (implementation round)

The native account remains the product. A second, additive Worker mode can run
without Aqua from a system-domain LaunchDaemon after reboot. It serves
`hello`, `status`, `exec`, `ports.list` and `shutdown`; screenshots, input,
Accessibility, clipboard, app and frame methods refuse with
`NO_WINDOW_SERVER`. The existing Aqua Worker, desktop capture/input, Desktop
Viewer, runtime and protocol keep working. The separate Screen Sharing login
launch was removed in 0.1.112 (§413).

The helper installs the headless plist only when a new caller sends the
additive `allowHeadless` request field. Older callers keep the exact
Aqua-only behavior. `SpaceState` gained no persisted value: a headless account
stays `needsLogin` in the registry, while the live `backend` field and
`session.phase=HEADLESS_RUNNING` drive the new UI. The service is controlled
with enable/bootstrap/kickstart/disable/kill for AgentSpace's exact label and
never with `launchctl bootout system`.

Architecture and acceptance details live in
[`headless-backend.md`](headless-backend.md). The real-process tests cover
status, exec and GUI refusal. Reboot recovery, Aqua-login switching, logout
fallback and VPN continuity still require the documented real-Mac run; they are
not inferred from unit tests.

A signed, notarized and stapled 0.1.111 candidate exists from `ff4f377`
(build 637), but it is not published. The four-layer local gate now passes
section 4 with 16 checks, but both OpenVPN profiles were disconnected when the
real reboot/VPN gate was attempted. `validation.md` §412 records the exact
artifact and the remaining system-domain acceptance gate.

## A signed-out agent has no desktop session (§411)

After the user signed out of AgentUse, `launchctl print gui/503` kept
returning 125 even though account-owned background processes remained.
0.1.110 reads that answer as a missing graphical session, avoids blocking
the main thread on a helper query, and checks whether the helper is stale
before asking it about the session. Update the helper after installing.

Published 0.1.110 (§411 row 1440): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.110),
[source](https://github.com/misswell/AgentSpace/commit/cc8150a7e8336f492f7ee786cc739840665f4ea3),
[Actions](https://github.com/misswell/AgentSpace/actions/runs/47377173353).
The runner passed layers 1–3. The queued signing job was cancelled to use
the notarized local DMG after the signed app passed the authorized console
GUI gate. The updater serves the exact local DMG digest.

Host VPN recovery was verified on this Mac (§411 rows 1441–1442). After a
new Screen Sharing login interrupted OpenVPN, the owner switched to the
already signed-in AgentUse session and back to the main account, then
reconnected OpenVPN from the main account. The AgentUse worker stayed
usable in the background. A worker command and desktop capture both
succeeded while the main account's VPN stayed connected.

## An existing native desktop without a new macOS login (§410)

0.1.108 still let a new Screen Sharing login change the system-reported
console user and interrupt a host service (§410 row 1421). The owner asked
for an application-independent answer and chose to stay with native macOS
accounts. The account's connection panel now leads with **Use Existing
Desktop**: the shared controller verifies the target account's graphical
session through the helper and prepares that account's Worker, without
opening Screen Sharing. Screen Sharing remains a separate, explicit action,
and a missing session asks the operator to sign in through macOS first.

This does not make a remote sign-in harmless. Establishing a new session can
still update the reported console user while the physical screen stays on the
main account, so the release notes tell a person to complete that sign-in
before starting host services which need continuity. A desktop inside a
separate macOS was not built.

Published 0.1.109 (§410 row 1428): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.109),
[source](https://github.com/misswell/AgentSpace/commit/c9ca83d1fae1a6ff9c4024d7e9a5c698b7c216cb),
[Actions](https://github.com/misswell/AgentSpace/actions/runs/47356706188).
No GitHub job gated or built this release: its gate job was cancelled with no
runner having acquired it. It was cut on the owner's Mac — `scripts/release.sh`,
`scripts/notarize.sh`, then the four layers one by one, layer 4 inside
AgentUse's session on the signed bundle. Apple accepted both submissions,
`releases/latest` serves v0.1.109 with the gated DMG digest, and the published
asset matched `dist/` byte for byte. Not measured: the primary path while a
host VPN is connected (§410 row 1427).

## Screen Sharing and host network compatibility (§409)

OpenVPN Connect 3.9.1 logged a console-user change and an intentional VPN
disconnect at 20:00:11 on 2026-12-04, during the AgentUse graphical login.
AgentSpace no longer sends launch-time loopback deletions or asks the
Screen Sharing application to quit. After a successful sign-in, dismissing
the panel stops accepting new relay clients and leaves the connected window
usable until its owner closes it. Settings has a System Compatibility report
based on read-only snapshots immediately before opening Screen Sharing and
when the helper first confirms the agent's graphical session.

Published 0.1.108 (§409 row 1420): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.108),
[source](https://github.com/misswell/AgentSpace/commit/70b256fe0a392d840c72e42f6f118f6976586823),
[Actions](https://github.com/misswell/AgentSpace/actions/runs/47338662696).
All three runner jobs passed, Apple accepted both submissions, and
`releases/latest` serves v0.1.108 with the gated DMG digest.

## Added: what the memory really costs (§407)

The resources card's memory figure is a sum of resident sizes, which counts
every page the whole system shares once per process — this machine measured
5.7 GB displayed against ~4.2 GB real. 0.1.106 adds 「实际新增内存」 beside
it: `ri_phys_footprint` summed over the same `ps` snapshot by the worker (one
`proc_pid_rusage` syscall per pid, under a millisecond for a realistic table;
the offset and return code are measured facts in `ProcessFootprint`'s header,
cross-checked against `vmmap`). The wire key is additive — an old worker
yields one figure, never a fake zero. Also in this round: the session-side UI
verifier learned to order a never-fronted window forward before declaring its
accessibility blind (§407 row 1409), which is what let layer 4 run to
completion inside a busy session.

## The two settings titles that never localized (§408)

「Virtual Network」 → 「虚拟网络」 and 「Update」 → 「更新」: the last two
`Label(_:)` titles whose keys had never been written into the tables, so the
raw English key was the display text. Both keys added beside the existing
「Advanced」 cluster in `en` and `zh-Hans`; tab order untouched (the verify
gates are index-based). Shipped as 0.1.107, one release behind §407's 0.1.106
whose tag landed while this fix was uncommitted. §408 rows 1409–1410.

## Removed: the port map and the fixed per-account address (§406)

The owner's verdict, after measuring the shared loopback end to end: the
feature could not do the two things it existed for — the main system already
reaches every account's port at `127.0.0.1:<the same number>` (forwarding was
never needed for reachability), and two accounts can never hold the same port
(errno 48) while a service bound hard to `127.0.0.1` never moves to a
per-account alias. Removed in 0.1.105: the mapping store, forwarders and
rules, the card's add/manage UI, the CLI's `map`/`unmap`/`address` verbs, the
address choice record, and `VirtualNetworkPaths`' two mapping fields.
**Kept**: `ports.list` (wire protocol v1 unchanged — old CLIs keep working),
`PortInventory`, the account page's new 「监听端口」 card (the same 5-second
worker poll the old card ran), `agentspace ports <account>` as a pure list,
`TCPProbe`/`SharedRootWrite`/`LocalNetworkProbe` (the API feature's shared
plumbing), and `AgentLoopbackAddress` for one job — the launch cleanup that
removes any `127.100.x.y` alias 0.1.99–0.1.104 left on `lo0`, through the two
alias operations that stay in the helper's closed list so an old helper
accepts the call. §406 rows 1399–1402.

Published 0.1.106 (§407 row 1412, 2026-10-25): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.106),
Published 0.1.105 (§406 row 1403, 2026-10-25): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.105),
source [d890895](https://github.com/misswell/AgentSpace/commit/d890895),
[Actions 40194622809](https://github.com/misswell/AgentSpace/actions/runs/40194622809)
all three jobs green. Runner gate: Swift **1050** (7 skipped), matching local.
`releases/latest` answers v0.1.105; Apple live readback: app ZIP `404bf7d2-…`
and DMG `bc13151e-…` both **Accepted**. DMG 29,679,653 bytes.

## Shipped: the listening refusal that names the right suspect (§405)

The owner's 「监听问题」 screenshot investigated, measured on both sides of
the account wall: nothing was wrong with the detection. The 3425 listener is
the **main system's** gateway process (magpie tray, LISTEN `127.0.0.1:3425`);
the account's copy holds only a client connection (`52728 → 3425
ESTABLISHED`) — 「由另一个 magpie 提供」 was literal. Every account shares one
kernel loopback, so the fail-closed refusal was correct, and such a service is
already reachable from the main system at the same port with **no mapping at
all**. What was wrong was the sentence: a port that answers machine-wide but
is not the account's now says so — 「监听者在本账号之外…主系统已经可以直接访
问…无需映射」 — through one pure Core function
(`PortMapRules.notListeningRefinement`) shared by the app card and the CLI,
unit-attacked and measured live in both directions (`map 3425` upgrades,
`map 3426` stays flat). The account's exposed ports remain where they were:
the 「正在监听」 row and `agentspace ports <account> list`. §405 rows
1394–1397.

Published 0.1.104 (§405 row 1398, 2026-10-25): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.104),
source [218ffb1](https://github.com/misswell/AgentSpace/commit/218ffb1),
[Actions 40186965283](https://github.com/misswell/AgentSpace/actions/runs/40186965283)
all three jobs green. Runner gate: Swift **1074** (7 skipped). `releases/latest`
answers v0.1.104; Apple live readback: app ZIP `956181ed-…` and DMG
`5a947841-…` both **Accepted**. DMG 29,270,068 bytes.

## Shipped: the forwarding review's fixes (§404)

The owner's code review of the network forwarding found the flapping defect —
every 3-second reconcile rebuilt every forwarder, leaving endpoints dark half
the time and killing in-flight connections on each switch — shipped since
0.1.99 because no test drove two passes. Fixed with `forwarderPlan` (keep
identity-matching running listeners, recreate otherwise; pinned by
`PortMapPlanTests`), plus: `map()` moved off the main actor (a hung worker
could freeze the UI for 5 s), per-side EOF ledger in the pipe (half-closing
clients keep their whole response; EOF-delimited protocols remain the stated
casualty), alias cleanup confined to derivable addresses, and typed
EADDRINUSE classification. §404 rows 1387–1391.

## Shipped: the port map as a person meets it (§403)

The owner's direction — operation logic, error reporting and retries must
satisfy a normal user — delivered as one rule: **every state says what it is,
every problem names its fix.** A precondition strip (folder not prepared /
worker too old / worker offline) appears only when something stands in the
way, with an 「更新 Worker」 button wired to the app's existing flow; every
refusal is a typed, localized sentence (`ActionError`,十余 keys × two tables);
the add path is fail-closed through one pure rule function in Core
(`PortMapRules`, unit-attacked); every endpoint carries copy / open-in-browser
/ remove; retries are automatic (3 s / 20 s / 5 s, stated in the copy) and
explicit (「重试」 on failures). Layer 4 pressed none of it — stated in §403
row 1385.

## Shipped: the Network directory nobody created (§402)

The owner's screenshot from a second machine: first use of the port map
answered Cocoa 513/EACCES on `/Library/Application Support/AgentSpace/Network`.
The shared root is root-owned by design and **nothing ever created `Network`**
— a defect since 0.1.98's `api.json`. The helper now hands that directory to
the main user on **every worker install/update** (the §332 path an
already-attached machine runs anyway) as well as at attach; until it has, the
port-map card, the API toggle and the CLI all translate the refusal into the
sentence that names the fix (`SharedRootWrite`, unit-tested). No protocol
surface changed (the closed list stays at 13). §402 rows 1377–1379.

Published 0.1.101 (§402): take the update, allow the helper and worker
prompts once — that is the whole fix on any machine.

## Shipped: chosen ports, the visual port map, and the fixed per-account address (§401)

0.1.99 delivered the generated-port mapping. 0.1.100 delivers the owner's
three-part direction on top of it — read [`docs/virtual-network.md`](virtual-network.md)
→ "Port map" and "The fixed per-account address"; §401 has the evidence:

1. **Off by default, no authorization for those who never switch it on.**
   The fixed address is a per-account switch; while it is off, the app makes
   no helper call for it at all.
2. **Chosen ports + a visual interface.** `map 8080 28080` (CLI) or the
   account page's add-mapping form: the account's port pickable from what its
   session is listening on right now, the main-system port optional with a
   generate-when-empty rule; the mapping list shows `8080 → 127.0.0.1:28080`
   live. Chosen ports stay ≥1024, outside the generated 45,000–46,999, and
   never the service's own port.
3. **The controllable payment.** `addLoopbackAlias`/`removeLoopbackAlias` —
   one typed operation in the helper's closed list, ioctl not shell, its
   whole world one address inside 127.100.0.0/16 (adversarially tested in
   `AccountAddressTests`). The app verifies after acting through `getifaddrs`
   — the helper's reply is never the verdict — and an alias no enabled
   account owns is removed on the next pass. With the address on, every
   mapping also answers at `127.100.x.y:<its own port number>` behind the
   same ownership gate.

Stated, not claimed (§401 row 1375): the alias ioctl has not yet run as root
on this Mac (installing the 0.1.100 helper needs a GUI admin approval a
headless session cannot give); it ships reviewed against `sockio.h`'s own
definitions and the first toggle after the helper update is its first live
run. Layer 4 pressed no part of the new UI.

What is **not** here, and must not be implied:

1. **No built-in tunnel.** A virtual address other machines can reach comes
   from a mesh VPN or the user's own WireGuard (§399 rows 1355–1357).
2. **IPv6 is stored, not implemented.**

**The bundle identifier is unchanged (`com.agentspace.AgentSpace`)**, so an
existing installation updates with no re-grant; the helper binary's version
moves with the app, so updating offers the standard one-time helper
alignment (§332) — for everyone, including people who never touch this
feature, and the release note says so.

Published 0.1.99 (§400, 2026-10-25): the generated-port mapping, the API
listener's first real owner, and the messages that pointed at removed things.

Published 0.1.100 (§401 row 1376, 2026-10-25): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.100),
source [e7e4613](https://github.com/misswell/AgentSpace/commit/e7e4613) (the
gate refused the first tag — the closed-list count test caught the two new
operations, exactly its job; §401 row 1376),
[Actions 40141270837](https://github.com/misswell/AgentSpace/actions/runs/40141270837)
all three jobs green. Runner gate: Swift **1064** (7 skipped). `releases/latest`
answers v0.1.100; Apple live readback: app ZIP `b38c6aea-…` and DMG
`4735dfbf-…` both **Accepted**. DMG 29,098,325 bytes.

**What 0.1.100 changes for a person**: 端口映射有了完整图形界面（账号页「端口
映射」卡片：添加映射、点选正在监听的端口、实时状态），外部端口可以自己指定
（8080 → 28080），并且新增默认关闭的「账号固定地址」开关——打开后由已安装的特
权助手把一个 127.100.x.y 放到回环网卡上，每条映射同时以原端口号在该地址应答。
**这是助手变更**：更新后请允许一次「重新安装助手…」（标准对齐流程）；不打开固
定地址开关，此功能不会做任何事、不会多要任何授权。

## Shipped in 0.1.99: the port map (§400)

The owner's requirement: 「我在子系统中有一些本地的API 我需要在主系统中使用
那么就是生成一个IP 然后就可以调用」, with no network at all. Read
[`docs/virtual-network.md`](virtual-network.md) → "Port map" first; §400 has
the measured evidence.

What shipped in 0.1.99:

- **The mapping**: every (agent account, internal port) gets a **generated
  port** in 45,000–46,999, stored in `<root>/Network/port-map.json`; the app
  runs a forwarder on `127.0.0.1:<generated>` → the account's
  `127.0.0.1:<internal>` while it is open. `PortMap.swift`,
  `PortForwarder.swift`, `PortMapRuntime.swift`.
- **Why a port and not an IP, measured**: a plain POSIX `bind()` on
  `127.0.0.2` / `127.1.2.3` / `127.100.231.7` answers **errno 49
  (EADDRNOTAVAIL)** — only addresses assigned to `lo0` bind without root, and
  `ifconfig lo0 alias` is root (§400 row 1363). §399 row 1354's "routes
  127.0.0.2" was about routing, not binding.
- **Ownership is fail-closed**: the shared stack cannot say whose service
  `127.0.0.1:<port>` is, so the forwarder asks the account's own worker
  (`ports.list`, new additive protocol-v1 method, lsof as that uid) before
  every accepted connection; no evidence, no bytes. `map` verifies up front
  and refuses non-loopback-bound ports.
- **Surfaces**: `agentspace ports <account> [map|unmap <port>]`; the account
  page's Port Map card (both `.lproj` tables); the Remote API section now
  shows the runtime's real phase.
- **The 0.1.98 defects fixed**: the API listener has an owner at last
  (`APIRuntime` reconciles `api.json` into a real `APIServer`; `api status`
  probes it over TCP); `SystemExtensionProbe` and every message pointing at
  the removed tunnel or a non-existent button are gone; loopback mode needs
  no virtual-network configuration.

Still true and stated on every surface: forwarders live while the app is open
(no LaunchAgent); against a pre-0.1.99 worker the port list shows the usual
「update the worker」 notice and mapping fails closed. The worker binary moved
with this release, so the first use after updating offers the one-time worker
update per account.

What is **not** here, and must not be implied:

1. **No built-in tunnel.** A virtual address other machines can reach comes
   from a mesh VPN or the user's own WireGuard (§399 rows 1355–1357).
2. **IPv6 is stored, not implemented.**
3. **Layer 4 produced no verdict on the new card** (§400 row 1369) — it rests
   on source, localization and the identifier gate, not a live press.

**The bundle identifier is unchanged (`com.agentspace.AgentSpace`)**, so an
existing installation updates with no re-grant; the worker update above is the
one-time alignment the app offers after every update (§332).

Published 0.1.99 (§400 row 1370, 2026-10-25): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.99),
source [d952f01](https://github.com/misswell/AgentSpace/commit/d952f01),
[Actions 40116447432](https://github.com/misswell/AgentSpace/actions/runs/40116447432)
all three jobs green. Runner gate: Swift **1053** (7 skipped), updater and MCP
smoke green. `releases/latest` answers v0.1.99; Apple live readback: app ZIP
`41f821fe-…` and DMG `6db3faad-…` both **Accepted**. DMG 29,269,195 bytes.

**What 0.1.99 changes for a person**: 子账号里跑的本地 API 可以在主系统直接调
用——每个映射得到 `127.0.0.1` 上一个固定生成的端口，断网可用。账号详情页新增
「端口映射」卡片，CLI 新增 `agentspace ports`。转发由打开的 App 提供；每一次
连接前都会向该账号自己的 Worker 验证端口归属，无证据即拒绝。这是 **Worker 变
更**（新增 `ports.list`），更新后第一次使用请允许一次 Worker 更新（可能需要一
次管理员确认）。生成的是端口不是独立 IP——macOS 不允许普通进程绑定
127.0.0.1 以外的回环地址（§400 row 1363 实测 errno 49），文档已如实说明。

Published 0.1.98 (§399 row 1362, 2026-10-24): the loopback-default API, the
tunnel's removal, and the measured reason it cannot ship. 0.1.97's release
notes are two paragraphs below, unchanged.

Published 0.1.97 (§397 row 1335, 2026-10-23): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.97),
source [c36ffec](https://github.com/misswell/AgentSpace/commit/c36ffec),
[Actions 39952582607](https://github.com/misswell/AgentSpace/actions/runs/39952582607)
all three jobs green. DMG 27,554,549 bytes, sha256
`0d5f9f979337b1a140c4474cc224009a54b11a3e4d04baee835cbe849322b3ce`. Apple live
readback: App ZIP `ec055210-95f8-4f99-ae36-3c1442b5f908` and DMG
`74016449-a705-421a-87d7-85dd23c6d453` both **Accepted**. The downloaded asset
reads back as **0.1.97**, CLI 0.1.97 (protocol 1), CDHash
`3816e5cd49074dc8199402c49dee15b98091c02e`, hardened runtime, Gatekeeper accepted,
staple valid.

**0.1.97 changes nothing a person runs** — the version exists because the tree
moved, and its note says so in the first line: `clipboard.push`/`clipboard.pull`
and `status.clipboard` are identical to 0.1.96, so no 「重新安装助手…」 is needed
again. What it carries is the acceptance the 0.1.96 notes promised:
`tests/App/ClipboardCompositeLiveTests.swift` runs the whole clipboard gesture
through the production types (a real ⌘V `NSEvent` → the real monitor → the real
bridge → a real worker in AgentUse's session → the agent application actually
holding the pasted content), opt-in behind `AGENTSPACE_LIVE_CLIPBOARD_TEST=1`, and
it passes (row 1334). The same row records a defect in that test's own clipboard
save/restore, which cost the owner an image once and is now fixed and asserted
rather than swallowed. Because nothing a user runs changed, the note says so in
its first line and does **not** ask for another 「重新安装助手…」.

Published 0.1.96 (§397, 2026-10-23): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.96),
source [23393a8](https://github.com/misswell/AgentSpace/commit/23393a8),
[Actions 39944583033](https://github.com/misswell/AgentSpace/actions/runs/39944583033)
all three jobs green; `releases/latest` answered v0.1.96 on attempt 1 with no §318
lag. DMG 26,934,473 bytes, sha256
`397414875a5746211c89c86253121024ce566e5f83fcea676cc25d0c46262022`. Apple live
`asc notarization list` readback: App ZIP `2fa31513-c300-4722-908a-6f354b4097ac`
and DMG `ca4429e7-a014-47e8-9aee-c89bbdff2b08` both **Accepted**. Runner gate:
Swift **941** (6 skipped), updater **19**, MCP smoke passed, and step 1b reads
**22** UI handles (the new `agentClipboardBridgeValue` among them) plus the four
bundled binaries ok. **Layer 4 is not run on a runner**, and this round's local
run produced no verdict — the session twin refused with exit 3 and the TextEdit
control §381 names failed identically at the same moment — so the shipped UI is
recorded as 「nothing verified」 rather than as a pass (row 1332). The downloaded
asset reads back as **0.1.96 (598)**, CLI 0.1.96 (protocol 1), Developer ID +
hardened runtime, CDHash `0d47fbdea7bac5466dba64515f28de3a2829655f`, ticket
stapled to both DMG and app, Gatekeeper accepted (row 1333).

**What 0.1.96 changes for a person**: ⌘V in a Desktop Viewer or Fusion window now
carries what they copied — plain text **and files**, a Finder folder as one item —
into the agent's desktop, and ⌘C brings what the agent copied back out onto theirs.
It is on demand at the keystroke, never a mirror: their board is read at ⌘V and
written only after a ⌘C for which the agent's board actually changed. This is the
owner's 「要支持复制粘贴进子窗口，文字和文件都要支持」. **It is a Worker change as
well as an app change** (`clipboard.push` / `clipboard.pull`, plus a `clipboard`
block in `status`), so the note leads with the one-time 「重新安装助手…」; against an
un-updated Worker, ⌘V is forwarded untouched exactly as before, for the cost of one
informational line and one extra round trip per account. Protocol stays 1 and the
two methods are additive. Files cross by value through
`<runtime>/clipboard/{inbox,pasted,outbox}/` — the account's runtime directory is
the one place both users reach, through its inherited two-user ACL — because the
agent account cannot read the person's home. Text is capped at 1 MiB, files at 32
items and 128 MB, and the newest staging batch is never swept because that is the
one a paste is about to read. Images, rich text and drag and drop are not carried:
the keystroke still lands and the agent's own clipboard answers. Both directions
refuse symbolic links, a defect the validation probe found rather than the review
(§397 row 1327). This tree's local gate before the tag: Swift **941** tests (6
skipped, 0 failures — 901 before, +40 this round — 35 clipboard, 5 GUI staging), updater **19 checks**, MCP smoke
passed, MCP package **30 pass / 1 skip**. Section §397 has the measured evidence
and, in row 1332, what this round did not verify.

Published 0.1.95 (§396, 2026-10-22): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.95),
source [008d877](https://github.com/misswell/AgentSpace/commit/008d877082e93b22cdccc9ce1f64a6b5631a7ab6),
[Actions 39706795203](https://github.com/misswell/AgentSpace/actions/runs/39706795203)
all three jobs green; `releases/latest` answered v0.1.95 on attempt 1 with no §318
lag. DMG 27,377,230 bytes, sha256
`3957fec1d9c42accd22c1dbfe01d9c39cc0bf8a7a8d2a6f8ad88944b7c5a9636`. Apple live
`asc notarization list` readback: App ZIP `5218fd47-914c-4ad0-8c88-0f776aed9e3b`
and DMG `da8dbc98-c45f-4ab0-a050-35c3fbc682b3` both **Accepted**. Runner gate:
Swift **901** (3 skipped), updater **19**, MCP smoke passed, and step 1b reads
**21** UI handles plus the five bundled binaries ok. **Layer 4 is not run on a
runner**; on this Mac the console instrument refused (an AgentSpace copy was
running) and the session twin passed **18 checks, 0 failed** in AgentUse's
session against a debug bundle of this tree (0.1.95 (596)), including the new
`Dock reopen returns from Settings to the dashboard` check (row 1320). The
downloaded asset reads back as **0.1.95 (596)**, CLI 0.1.95 (protocol 1), MCP
0.1.17, Developer ID + hardened runtime, CDHash
`17278cd6c59876fa66daf4026d11b4542c10db38`, ticket stapled to both DMG and app,
Gatekeeper accepted; `dist/` now holds the published app and DMG, staples
included (row 1321). The release numbers were re-taken: this round was prepared
as 0.1.94/§395, and while it was in the local gate the marketing round published
**v0.1.94** with its own §395; nothing was force-pushed and no tag was moved.

**What 0.1.95 changes for a person**: clicking the Dock icon brings the
dashboard — or an open agent desktop — to the front, instead of leaving the
Settings window there. The old rule identified the dashboard as “the window with
a toolbar”, but macOS 26 draws a toolbar on the Settings window too (five buttons,
one per tab; the dashboard has seven), and AppKit's default reopen leaves
whichever window was frontmost in front. Windows now register a role when their
content attaches — dashboard or agent desktop — and the reopen path orders that
role front; Settings has no role and is never a Dock target. If the dashboard
window was closed, the Dock click recreates it (one window, not a duplicate).
Transport, protocol, helper operation list, permission model and sign-in flow are
unchanged; the helper binary's version moved with the app, so the first sign-in
after updating asks for the usual one-time 「重新安装助手…」.

Published 0.1.94 (§395, 2026-10-22): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.94),
source [1dda15d](https://github.com/misswell/AgentSpace/commit/1dda15d640ef638d915d4e31bffe12ea16ba5970),
[Actions 39699598370](https://github.com/misswell/AgentSpace/actions/runs/39699598370)
all three jobs green; `releases/latest` answered v0.1.94 on attempt 1 with no §318
lag. DMG 28,818,706 bytes, sha256
`9c2514c1dab07505904356e0d7d5c73ccbe1d081d08fd791b5ea53357fafdc5a`. Apple live
`asc notarization list` readback: App ZIP `6d3b5843-24c4-441e-98ac-154a93392a46`
and DMG `2ce16f76-ec0e-4b13-adf4-9a221dbf3f87` both **Accepted**. Runner gate:
Swift **898** (3 skipped), updater **19**, MCP smoke passed, and step 1b reads
**21** UI handles plus the five bundled binaries ok. **Layer 4 is not run on a
runner**, and this round changed no app code or UI, so no local layer-4 run was
made (§395). The downloaded asset reads back as **0.1.94 (594)**, CLI 0.1.94
(protocol 1), MCP 0.1.17, Developer ID + hardened runtime, CDHash
`9b1d4b62a1de28416283e872647775ad075fea7e`, ticket stapled to both DMG and app,
Gatekeeper accepted (row 1317). The tagged notes claimed the app was “完全相同”
and that no helper reinstall was needed; version matching compares the Worker's
hello with `helperVersion`, so an update does need the one-time reinstall, and
the live body was corrected to say so. The bytes did not move.

**What 0.1.94 changes for a person**: nothing in the app, and updating is
optional. `marketing/promo/` now holds a 45-second, bilingual, eight-scene film
in 16:9 and 9:16 with an original score; the four MP4s are local build artifacts
and the tracked source is `promo.html`, `audio.mjs` and `render.mjs`. Transport,
protocol, helper operation list, MCP tools and sign-in flow are unchanged. If a
person does update, the helper version moves with the app, so the first use asks
for the usual one-time 「重新安装助手…」 — alignment only, no new behaviour.

Published 0.1.93 (§394, 2026-10-21): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.93),
source [5fa14d7](https://github.com/misswell/AgentSpace/commit/5fa14d76ff2749cab1a7e8c5340a79f9b4335cdc),
[Actions 39569709821](https://github.com/misswell/AgentSpace/actions/runs/39569709821)
all three jobs green; `releases/latest` answered v0.1.93 on attempt 1 with no §318
lag. DMG 28,765,978 bytes, sha256
`390fec5e7b1c14824f85abd8ad247a04156983eaa2ffd6290d38b0dcbe7a396d`. Apple live
`asc notarization list` readback: App ZIP `a1f6dabf-6444-456d-9f05-1dba49e88c58`
and DMG `72392c45-3232-4ec3-b6cc-90f008c8a1c4` both **Accepted**. Runner gate:
Swift **898** (3 skipped), updater **19**, MCP smoke passed, and step 1b reads
**21** UI handles plus the five bundled binaries ok. **Layer 4 is not run on a
runner**; on this Mac the console instrument refused (an AgentSpace copy was
running) and the session twin passed **17 checks, 0 failed** in AgentUse's
session against a debug bundle of this tree (0.1.93 (590)), but those checks
never sign in, so the quit at `.connected` still has to happen in a real sign-in
(row 1311). The downloaded asset reads back as **0.1.93 (591)**, CLI 0.1.93
(protocol 1), MCP 0.1.17, Developer ID + hardened runtime, CDHash
`887ae9e5c88d1910c4897ea897b4713d7c1fd93d`, ticket stapled to both DMG and app,
Gatekeeper accepted; `dist/` now holds the published app and DMG, staples
included (row 1312). The live release body was corrected after the tag: the
sign-in that failed to close ran on **0.1.91**, not 0.1.92 (row 1313).

**What 0.1.93 changes for a person**: the temporary Screen Sharing window
really closes once the desktop is connected. The old close counted every
layer-0 window the window server lists — five to eleven for one connection — and
took a still-running Screen Sharing app for a session, so on 2026-10-21 the
owner's window stayed open and the next sign-in skipped the close silently. The
count is now of visible windows (the app's AX window list, or on-screen windows
with a real size), the sheet records how many were visible **before** it opened
its window, and quits the app only when there were none and no second one
appeared. A window that was already open is left alone by design. The 0.1.92
stable-port fix for 「记住密码」 is included; the owner's `/Applications` copy was
still 0.1.91 (587) when the close failed, so this update carries both. Transport,
protocol, helper operation list and permission model are unchanged, but the
helper binary's version moved with the app, so the first sign-in asks for a
one-time 「重新安装助手…」; after updating, close any Screen Sharing window left
from the earlier attempts before signing in.

Published 0.1.92 (§393, 2026-10-21): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.92),
source [ad674d5](https://github.com/misswell/AgentSpace/commit/ad674d5264a6bf6b41da0b7ced5052aef96b0300),
[Actions 39566195078](https://github.com/misswell/AgentSpace/actions/runs/39566195078)
all three jobs green; `releases/latest` answered v0.1.92 on attempt 1 with no §318
lag. DMG 28,541,192 bytes, sha256
`c9debfbcc2a71bbfc61eabd6d9e2070b83d6835fcb128f7a2c9d02330b0a1dab`. Apple live
`asc notarization list` readback: App ZIP `e95e288f-f36b-455e-b108-4d272b0ce09d`
and DMG `98a571d1-9913-4561-9a82-2fa560292107` both **Accepted**. Runner gate:
Swift **897** (3 skipped), updater **19**, MCP smoke passed, and step 1b reads
**21** UI handles plus the five bundled binaries ok. **Layer 4 is not run on a
runner**; on this Mac the console instrument refused (an AgentSpace copy was
running) and the session twin passed **17 checks, 0 failed** in AgentUse's
session against a debug bundle of this tree (0.1.92 (588)), but those checks
never sign in, so the remembered password has not been exercised live (rows
1306–1307). The downloaded asset reads back as **0.1.92 (589)**, CLI 0.1.92
(protocol 1), MCP 0.1.17, Developer ID + hardened runtime, ticket stapled to both
DMG and app, Gatekeeper accepted; `dist/` now holds the published app and DMG,
staples included (row 1308).

**What 0.1.92 changes for a person**: 「记住密码」 can now actually take effect.
macOS files a remembered Screen Sharing password under the exact
`127.0.0.1:<port>` it was entered on — four old keychain items name four old
ports — and the relay used to ask for a fresh port every sign-in, so the saved
item could never be looked up again. Each agent account now signs in through its
own stable port (47,000–47,999, derived from its id, below the ephemeral range);
if another local process holds that port the relay falls back to any port, the
sign-in still works, and the log says `sign-in relay fell back to port …` because
that attempt cannot reuse the saved password. The four saved items are stale:
after updating, tick 「记住密码」 once more on the next sign-in, and that item is
the one later sign-ins find. AgentSpace still never reads, stores or submits the
password itself — the credential is macOS's keychain item, entered by a person in
Apple's window. Whether the client then submits it without a prompt is macOS's
behaviour, not something this release claims; the notes ask for a screenshot and
`Export Diagnostics` if a prompt still appears. The 0.1.91 window close is
unchanged, as are transport, protocol, helper operation list and permission
model; the helper binary's version moved with the app, so the first sign-in asks
for a one-time 「重新安装助手…」.

Published 0.1.91 (§392, 2026-10-21): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.91),
source [7b09b48](https://github.com/misswell/AgentSpace/commit/7b09b48368048469a34da3c7e75ee774743e48fc),
[Actions 39561380534](https://github.com/misswell/AgentSpace/actions/runs/39561380534)
all three jobs green; `releases/latest` answered v0.1.91 on attempt 1 with no §318
lag. DMG 29,453,523 bytes, sha256
`cc99791e9d41938968213f2ed49aa6ab25187605562db438e949f3a1cc3567cc`. Apple live
`asc notarization list` readback: App ZIP `b4837504-c5ee-44db-8017-fb4db65b86f9`
and DMG `cbe5dbd8-3684-49d9-9a3e-5e8dd0339811` both **Accepted**. Runner gate:
Swift **893** (3 skipped), updater **19**, MCP smoke passed, and step 1b reads
**21** UI handles plus the five bundled binaries ok. **Layer 4 is not run on a
runner**; on this Mac the console instrument refused (an AgentSpace copy was
running) and the session twin passed **17 checks, 0 failed** in AgentUse's
session against a debug bundle of this tree (0.1.91 (586)), but those checks
never perform a sign-in, so the window close has not run live (row 1302). The
downloaded asset reads back as **0.1.91 (587)**, CLI 0.1.91 (protocol 1), MCP
0.1.17, Developer ID + hardened runtime, ticket stapled to both DMG and app,
Gatekeeper accepted; `dist/` now holds the published app and DMG, staples
included. The tagged notes were corrected after the tag — the first sign-in
needs a one-time helper alignment, and macOS's own 「记住密码」 checkbox is the
password-memory answer, replacing a false claim that the client had none — and
the published body was edited in place; the bytes did not move (row 1304).

**What 0.1.91 changes for a person**: the 「登录 / 解锁 Agent」 door no longer
leaves a Screen Sharing window to close by hand. Once the agent desktop is
connected, AgentSpace ends the window it launched; the account stays signed in
and the desktop moves to AgentSpace's own Open Desktop. The quit only happens
when this sign-in started Screen Sharing and it owns no second window, so a
Screen Sharing session the person already had is never ended. 「用屏幕共享打开
该桌面」 and the permission guide keep their window — those exist to watch and
approve. Closing does not lock the desktop, because the agent account's
password delay is pinned to never while a Worker runs (§376). The password is
still typed by a person: AgentSpace holds none, and ticking Apple's 「记住密码」
may let macOS keychain it. Transport, protocol, helper operation list and
permission model are unchanged; the helper binary's version moved with the app,
so the first sign-in asks for a one-time 「重新安装助手…」.

Published 0.1.90 (§391, 2026-10-20): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.90),
source [a5261ea](https://github.com/misswell/AgentSpace/commit/a5261ea248389f73b88d0e66492f19a374261a1e),
[Actions 39416036272](https://github.com/misswell/AgentSpace/actions/runs/39416036272)
all three jobs green; `releases/latest` returns v0.1.90 with no §318 lag. DMG
28,536,724 bytes, sha256
`11ffcdc7e0160e02e49ed7eafefadd1f6463d8a065a09b34823b48beb4fac4b2`. Apple live
`asc notarization list` readback: App ZIP `e79dcc40-6577-4629-86be-317057e0b55f`
and DMG `22e92c48-742e-43ff-b99e-8de73c28fe68` both **Accepted**. Runner gate:
Swift **889** (3 skipped), updater **19**, MCP suite + smoke all passed, and step
1b reads **21** UI handles plus the five bundled binaries ok. **Layer 4 is not run
on a runner**; on this Mac the console instrument refused (an AgentSpace copy was
running) and the session twin passed **17 checks, 0 failed** in AgentUse's session
against a debug bundle of this tree (0.1.90 (584)), but those checks never open or
drag an Agent window, so the live frame-rate curve rests on the policy tests and
the old logged measurements (row 1295). The downloaded asset reads back as
**0.1.90 (585)**, CLI 0.1.90 (protocol 1), MCP 0.1.17, Developer ID + hardened
runtime, ticket stapled to both DMG and app, Gatekeeper accepted; `dist/` now
holds the published app and DMG, staples included.

**What 0.1.90 changes for a person**: a Fusion window being used no longer starts
every burst at the 5 FPS idle probe or oscillates between 5 and the ceiling. The
capture ceiling now follows attention — the window is key, or the pointer is over
it while AgentSpace is active — and holds through still stretches; a still picture
at a high cap draws no frames, so this costs almost nothing. Leaving attention
grants the 1.5 s idle window before the 5 FPS probe, a held button and scrolling
still raise the rate to 60, and the desktop viewer makes the same decision through
the same Core tracker. Transport, protocol, helper operation list and permission
model are unchanged; the fix is in the App. The helper's version-alignment prompt
after updating is unrelated and may be done later.

Published 0.1.89 (§390, 2026-10-20): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.89),
source [f5b1b92](https://github.com/misswell/AgentSpace/commit/f5b1b92a4bed21a4ee555adcbfb7932b57034c70),
[Actions 39411240673](https://github.com/misswell/AgentSpace/actions/runs/39411240673)
all three jobs green; `releases/latest` returns v0.1.89 with no §318 lag. DMG
28,482,541 bytes, sha256
`e8009f095f1b9d2cd24634228f0d57918d494b68917eee628338fd998de70cf6`. Apple live
`asc notarization list` readback: App ZIP `35b752b5-0666-4991-945a-9e2c67d2c6c3`
and DMG `6e2ed846-2481-4e1e-b1cd-7664d64e74f3` both **Accepted**. Runner gate:
Swift **886** (3 skipped), updater **19**, MCP suite + smoke all passed, and step
1b reads 21 handles ok. **Layer 4 is not run on a runner**; on this Mac the console
instrument refused (an AgentSpace copy was running) and the session twin passed
**17 checks, 0 failed** in AgentUse's session against a debug bundle of this tree
(0.1.89 (582)), but those checks never create a launchd transition, so they do not
press start against a settling domain (row 1290). The downloaded asset reads back
as **0.1.89 (583)**, CLI 0.1.89 (protocol 1), Developer ID + hardened runtime,
ticket stapled to both DMG and app, Gatekeeper accepted; its
`agentspace-helper` carries `asking again in` and `has no desktop session yet`,
both string tables carry the new sentence, and `dist/` now holds the published
app and DMG, staples included.

**What 0.1.89 changes for a person**: the intermittent `HELPER_REJECTED` /
`Bootstrap failed: 125: Domain does not support specified action` no longer needs
a second press. The helper now asks launchd again while its answer can still
change (17/112/125, 0.25 s apart, 10 s at most) and repeats the bootout before
each bootstrap retry. A desktop that genuinely does not exist is answered at once
as `SESSION_NOT_READY` with an interface sentence telling the person to open that
desktop, instead of a helper refusal carrying launchctl's prose. **The fix lives
in the root helper**, so 0.1.88's helper still asks once: after updating, use
「重新安装助手…」 once (one macOS administrator approval). Worker, CLI and the
wire protocol are unchanged; no shell, sudo, password or new helper operation.

Published 0.1.88 (§389, 2026-10-20): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.88),
source [66cdbcf](https://github.com/misswell/AgentSpace/commit/66cdbcfee1492c1e8a5b011c110fbdc515b9a974),
[Actions 39407826177](https://github.com/misswell/AgentSpace/actions/runs/39407826177)
all three jobs green; `releases/latest` returns v0.1.88 with no §318 lag. DMG
29,331,951 bytes, sha256
`a298106c8cb70422db8abf6da39ee1c7af9f00759ec0aed747ee5974bcdc39b6`. Apple live
`asc notarization list` readback: App ZIP `8bd4718e-3dd2-4cc3-a2ab-3983fba7e121`
and DMG `9af67af2-36c9-4f77-b013-f6b9ffb90bdd` both **Accepted**. Runner gate:
Swift **880** (3 skipped), updater **19**, MCP suite + smoke all passed, and step
1b reads 21 handles ok. **Layer 4 is not run on a runner**; on this Mac the console
instrument refused (an AgentSpace copy was running) and the session twin passed
**17 checks, 0 failed** in AgentUse's session against a debug bundle of this tree
(0.1.88 (581)) — those checks never create a helper fault, so they do not press
the new repair button (row 1284). The downloaded asset reads back as **0.1.88
(581)**, CLI 0.1.88 (protocol 1), Developer ID + hardened runtime, ticket stapled
to both DMG and app, Gatekeeper accepted; its binary carries
`signInReinstallHelperButton` and all three new failure sentences, and `dist/` now
holds the published app and DMG, staples included.

**What 0.1.88 changes for a person**: 「登录 / 解锁 Agent」 no longer tells anyone
to go install or repair the helper somewhere else. The three failures that mean
the helper this app needs is not the one answering — no answer, an older build
answering, or ten minutes of unusable probes — now put 「重新安装助手…」 in the
dialog's action row. It runs the same waiting swap as Doctor (one macOS
administrator approval, the retry budget included), shows a refusal in place,
and resumes the blocked sign-in once the current helper answers. App-only:
Worker, helper, CLI, protocol and the helper's operation list are unchanged.

Published 0.1.87 (§388, 2026-10-20): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.87),
source [c583584](https://github.com/misswell/AgentSpace/commit/c583584c39284de144951fddea01930a824df32d),
[Actions 39380832595](https://github.com/misswell/AgentSpace/actions/runs/39380832595)
all three jobs green; `releases/latest` returns v0.1.87 with no §318 lag. DMG
28,563,921 bytes, sha256
`d37d0c06ae2ddc7ba98053eb6cc6e9e659ee34237db0969eaea68120c917a34a`. Apple live
`asc notarization list` readback: App ZIP `cd1ce0d4-e58e-4578-b77a-bcd588ffaf54`
and DMG `4ce0460b-5b69-427b-912d-d9efa253c89c` both **Accepted**. Runner gate:
Swift **877** (3 skipped), updater **19**, MCP suite + smoke all passed, and step
1b reads **21 handles ok, 0 MISSING**. **Layer 4 is not run on a runner**; on
this Mac the console instrument refused (an AgentSpace copy was running) and the
session twin passed **17 checks, 0 failed** in AgentUse's session against a
debug bundle of this tree — but those checks do not press the new Install menu
(row 1279). The downloaded asset reads back as **0.1.87 (579)**, CLI 0.1.87
(protocol 1), MCP service 0.1.17, Developer ID + hardened runtime, ticket
stapled to both DMG and app, Gatekeeper accepted, and step 1b over *those* bytes
finds all 21 handles present (row 1281). `dist/` now holds the published app and
DMG, staples included.

**What 0.1.87 changes for a person**: the Install MCP menu now suffixes each of
the 24 clients with the scanner's state — 就绪 / 可运行，但不是本次安装 /
需要修复 / 未配置 — sorts ready clients first, and refreshes with the account
page's 3-second poll; a client that was never opened stays a plain name.
Installing judges the bytes it just wrote and appends **Verified** (or why not)
to the confirmation instead of stopping at 「已配置」. The bundled MCP service
(0.1.17) gains read-only `agentspace_doctor`/`agent_doctor` and
`agentspace_diagnostics`/`agent_diagnostics` — 31 pairs, 62 tools. Doctor
returns failing checks with their fixes as a report even at exit 1; diagnostics
returns the redacted bundle without writing a file. Client configs need no
rewrite; restart the client to pick up the new service. Worker, helper,
protocol and the other 29 pairs are unchanged. Layer 4 passed its 17 checks on
a 0.1.87 bundle but did not press the new menu, so the menu's live rendering
rests on source and unit evidence (§388 rows 1272–1274, 1279).

Published 0.1.86 (§387, 2026-10-20): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.86),
source [90a0fe8](https://github.com/misswell/AgentSpace/commit/90a0fe80619928fee857218778844be79fdf2342),
[Actions 39370691489](https://github.com/misswell/AgentSpace/actions/runs/39370691489)
all three jobs green; `releases/latest` returns v0.1.86 with no §318 lag. DMG
27,766,061 bytes, sha256
`6d8be4c44b7322c0c06e173b8422afc05373826fca70a6cc0dba4144970362fe`. Apple live
`asc notarization list` readback: App ZIP `9f85d316-7af0-458c-bc37-0f3b7d8cf844`
and DMG `cd562e67-6685-48e3-9b32-071246e6c9e9` both **Accepted**. Runner gate:
Swift **875** (3 skipped), updater **19**, MCP suite + smoke all passed, and step
1b against the runner's own bundle reads **21 handles ok, 0 MISSING**; **layer 4
is not run on a runner**, and it did not run on this Mac either (row 1267: the
console was locked, `dist/` had no bundle, and the agent session's accessibility
answered the application element for its window list — reproduced against the
installed 0.1.84 as an A/B control). The downloaded asset reads back as
**0.1.86 (577)**, CLI 0.1.86 (protocol 1), MCP service 0.1.16, Developer ID +
hardened runtime, ticket stapled to both DMG and app, Gatekeeper accepted, and
step 1b over *those* bytes finds all 21 handles present (row 1271). `dist/` now
holds the published app and DMG, staples included.

**What 0.1.86 changes for a person**: 「把 MCP 安装到…」now covers **24 clients**
plus a copy-only `generic` target. The menu groups them as 命令行 Agent / 编辑器 /
桌面应用 / 编辑器扩展, and each one is written in the exact schema its client
reads — `mcpServers` for most, VS Code's `servers` + `type`, Zed's
`context_servers` + `source`, Amp's `amp.mcpServers`, OpenCode/MiMo's `mcp` with
an argv array and `environment`, ZCode's nested `mcp.servers`, Crush's `mcp`,
MiniMax's `type`+`enabled`, Codex's TOML. `agentspace integrate` with no target
now lists all 24 with their files and exits 0; `generic --install` requires
`--config PATH`. The merge still touches only AgentSpace's own key, backs an
existing file up as `<file>.agentspace.bak`, refuses a Codex block it did not
generate, and refuses to rewrite a `//`-comment file rather than deleting the
comments. Worker, helper, protocol and the MCP tool set are unchanged; updating
the App needs no re-login. The empty-state caption now says the menu is on the
page (it sits in the Maintenance card) instead of 「above」. Layer 4 for this
round is **unverified**: the menu's live press was not performed, so the release
rests on 875 tests, the shape/merge/scanner suites, the runner's 21-handle byte
gate and the downloaded-byte re-check.

Published 0.1.85 (§386, 2026-10-15): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.85),
source [84e0e28](https://github.com/misswell/AgentSpace/commit/84e0e283403d17eac5a7b1b68cbeb43d4a4578a8),
[Actions 38613511851](https://github.com/misswell/AgentSpace/actions/runs/38613511851)
all three jobs green; `releases/latest` returns v0.1.85 with no §318 lag. DMG
28,065,942 bytes, sha256
`bf9e102ece2f31b5f305e95f229e0bc530c5c2dbed28938e65b4d0ea84ba71f8`. Apple live
`asc notarization list` readback: App ZIP `ed2cb4d2-c5e9-451c-bc3c-491e07972f7d`
and DMG `c0cda9e4-454f-4336-91c6-f1b282cb0f9b` both **Accepted**. Runner gate:
Swift **862** (3 skipped — the four new gate checks are the difference from
0.1.84's 858), updater **19**, MCP suite + smoke all passed, and step 1b against
the runner's own bundle reads **21 handles ok, 0 MISSING**; **layer 4 is not run
on a runner**, and it did not run on this Mac either (row 1255) — so the door's
placement rests on source assertions and its handle on the byte check, not on a
live press. The tag moved three times (`7f27e64` → `ff96cff` → `84e0e28`): the
first attempt was rejected by this round's own new gate, whose `pipefail` bug
turned a hit into a miss (row 1256), and the second carried a measurement that
had compared two trees at once (row 1249). Because the workflow creates the
Release only in its last step, no 0.1.85 page or asset existed for anyone until
the third run succeeded. The downloaded asset reads back as **0.1.85 (573)**,
Developer ID + hardened runtime, ticket stapled to both DMG and app, and step 1b
over *those* bytes finds all 21 handles present (row 1259).

**What this release changes for a person**: where the Screen Sharing entry sits,
and the names of six accessibility handles. The owner's screenshot of a sleeping
account (「此时如果我退出登录…那么应该要显示登录的按钮才对」) showed the first: §385
moved the entry onto the Permissions & authorization card and put it *after* the
three 「打开…设置」buttons, so in the state where nothing below it works without that
session, the way in was the last thing on the page. It now leads the card while
`signInDoorIsUrgent` and stays after the grant buttons when the account is
healthy — still exactly one door on screen, because the two branches are
mutually exclusive, and the caption's 「上方/下方」 follows the position. On this
Mac `/Applications/AgentSpace.app` is the owner's 0.1.84 (build 569), so this
arrives with the next 「检查更新」 and the app then offers the usual
worker/helper reconcile (§332).

The second half is the handle names, and the record matters because the first
conclusion was wrong. Reading 0.1.84's downloaded bytes for row 1247, this
repo's own note said the release binary contains no `signInAgent` — and the
inference drawn from that, 「so the shipped door had no handle to press」, is
**retracted**. Re-running the sweep as three matched source↔binary pairs gives a
clean cut: 0.1.84's own 62 identifiers against its own shipped binary — 8 absent,
every one ≤15 bytes, 54 present, shortest 17 — and this tree's 63 against its own
release binary — 3 absent (the three left short on purpose), 60 present including
`newAgentContinue` at exactly 16 — while §385's debug bundle of the old sources
carries all 62 at every length. (The first count of that sweep, "4 absent of 54",
compared this tree's names to the old binary and is corrected in row 1249.) Swift stores
ASCII literals of ≤15 bytes inside the `String`'s own two words, so an optimized
build emits them as `mov`/`movk` halfword immediates (`mov x0, #0x6e49` = "In")
rather than a contiguous `__cstring` entry — the runtime name was always there,
only the bytes a grep can look at are not. So `scripts/release.sh` step **1b**
(now matching `strings -a` of the bundle it is about to sign with `grep -qx`, a
whole pooled string, `exit 1` on a miss) can only speak for names ≥16 bytes, and
that is why six handles were renamed up out of the small-string range
(`agentNameField`→`newAgentNameField`, `macOSUserPicker`→`newAgentUserPicker`,
`wizardContinue`→`newAgentContinue`, `appBuildVersion`→`appBuildVersionStamp`)
and why the two door surfaces got separate names
(`agentSignInDoorCard`, `agentViewerSignInDoor`) — they can be on screen
together, and one shared name cannot say which one a search found. Short names no
instrument presses (`fusionAppRow`, `fusionAppList`, `updateStateText`) were left
alone. All 21 gated names measure present in this tree's release binary — and
the first runner attempt said the opposite, 3 ok / 18 MISSING, because step 1b
piped a megabyte of `strings` into `grep -q` and `pipefail` counted *printf*'s
SIGPIPE as a failed check (row 1256); it now greps a file, and `./scripts/release.sh`
answers 21 ok end to end.
`tests/Unit/ReleaseIdentifierGateTests` (4 checks) keeps the list from rotting:
pressed ⊆ gated, gated ⊆ sources (both `accessibilityIdentifier("…")` and the
`Field` helper's `identifier: "…"` form), nothing under 16 bytes, nothing hidden
inside another identifier as a substring.

Still unchanged: three grants are three toggles in three panes, the console
account is never offered the door (§3), and how many displays Apple's Screen
Sharing window shows is that client's own choice, not ours to script.

Two things this round leaves open rather than closed. **Layer 4 never pressed
the door** (row 1255): the session instrument refuses while the only attached
account is `misswell` with `"worker": false`, and the console instrument was
withheld because the owner is at this Mac (§324) — so the placement fix and the
renamed handles rest on source assertions plus the byte check on the shipping
bundle, and a live `agentSignInDoorCard` press in a release bundle is still
outstanding. **`release.sh` should refuse to write a distribution DMG over an
ad-hoc signature** (row 1257): with no `Developer ID Application` identity on
this Mac it prints the ad-hoc warning, then reports `signatures ok`, writes
`dist/AgentSpace-0.1.85.dmg` and exits 0 — and Apple answered Invalid on that
artifact. The published bytes have since been downloaded, digest-matched and put
back in `dist/`'s place, so it is release-grade again — but because the release
was fetched, not because this Mac could have built it, and the guard itself is
still missing (row 1259).

Published 0.1.84 (§385, 2026-10-14): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.84),
source [032b868](https://github.com/misswell/AgentSpace/commit/032b86899e1db9305017e2253f7612cb74afe607),
[Actions 38578225178](https://github.com/misswell/AgentSpace/actions/runs/38578225178)
all three jobs passed; `releases/latest` returns v0.1.84 with no §318 lag. DMG
27,528,491 bytes, sha256
`6547c6e2cf9e8ea5ffc16bed06141a4d113e004db2dfcdc3a18039d64b3d664f`. Apple live
`asc notarization list` readback: App ZIP `90502f25-337d-4d48-9670-4f01226df520`
and DMG `74b89b77-733b-491a-a00d-3fc4db12e5ac` both **Accepted**. Runner gate:
Swift 858 (3 skipped), updater 19, MCP smoke all passed; **layer 4 is not run on
a runner** and this round's verdict came from the session instrument — 17 checks
green — because the owner is at this Mac (§324). Its door handle is the one
0.1.85 renames for attributability, not because it was missing (§386).

**What 0.1.84 changed for a person**: the first time they authorize an
agent account they no longer switch macOS users. The owner's report named an
experience, not a defect — 「首次的权限授权体验很糟糕，需要用户来回切换账号」 — and
behind it was a real one: the account page offered the Screen Sharing entry
**only while the worker was offline or the desktop locked**, so signing in
successfully deleted the only way to look at that session again, exactly when a
person with one grant ticked and two to go needs it. The entry became permanent
on both authorization surfaces — the Permissions & authorization card and inline
inside 「授权此 Agent」 — drawn as 「用屏幕共享打开该桌面」 when healthy and as the
prominent 「登录 / 解锁 Agent」 while `!workerOnline || desktopLocked`.
`SpaceSnapshot.offersSignInDoor` / `signInDoorIsUrgent` replaced the inline
condition; the console account is never offered it (§3). The guide embeds the
sign-in panel rather than presenting a second sheet because
`AccountLoginController.stop()` closes the loopback relay that *is* the Screen
Sharing data path, and a window presents one sheet at a time (§269). On this Mac
`/Applications/AgentSpace.app` is still 0.1.83 (567) with a 0.1.83 worker —
0.1.85 arrives with the next 「检查更新」, and the app then offers the usual
worker/helper reconcile (§332).

Published 0.1.83 (§384, 2026-10-12): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.83),
source [62ed042](https://github.com/misswell/AgentSpace/commit/62ed042f22c4f09519a2bb24920df95f6024cbe4),
[Actions 38242703235](https://github.com/misswell/AgentSpace/actions/runs/38242703235)
all jobs passed; `releases/latest` returns v0.1.83 with no §318 lag. DMG
27,545,346 bytes, sha256
`d514045e3c236f2d24cb329cc746af4f420924934aaf662f41e570ef76a46f12`.
Apple live `asc notarization list` readback: App ZIP `5786d6a1-7359-478c-a368-c4d63ebf70b4`
and DMG `9c0b725f-5dd9-4878-86cd-5fb6e5addb66` both **Accepted**.
Downloaded DMG matches that digest and `hdiutil verify` says VALID; inner App
**0.1.83 (567)**, CLI 0.1.83 (protocol 1), MCP 0.1.16, deep strict signature,
Developer ID / Team U8U443D7ZL, App and DMG staples, Gatekeeper verified; the
mounted bundle's own `doctor` prints `✓ Agent connections` and its `--json`
check 13 reads `The MCP service is ready for Codex, ZCode.` (17 checks, 2
warnings — console input isolation is correct for the CLI, and the installed
helper is still 0.1.82's, so the next update offers the usual worker/helper
reconcile, §332); the
bundle-gated MCP suite passes 29/29 against the mounted copy, including the
live `launch.sh` handshake + `agent_list`. The DMG's 4.3 MB growth over 0.1.82
is UDIF container padding, not content (in-use compressed payload +82 KB;
row 1238). **Why this release exists**: an AI client said 「当前环境没有可用的
AgentSpace」 and proposed driving the human's own session while the account page
showed 就绪 — the command in the *client's* config still named
`npx -y @agentspace/mcp`, a package that was never published, so the client had
zero `agentspace_*` tools (the owner's screenshot, row 1229). New in Core:
`MCPClients` reads all six clients' documented config paths and classifies each
entry — absent / current / packageNeverPublished / commandMissing /
agentCLIMissing / other / unreadable — without writing anything (13 unit tests).
`agentspace doctor` gains check 13 「Agent connections」: a broken client is
named with its verdict line and the `agentspace integrate <target> --install`
fix; on this Mac it named the stale Codex and ZCode registrations, and both
were repaired through the product's own path (backups beside each config). The
account detail page gains 「Agent 连接」 beside 就绪 (identifier
`agentConnectionsValue`, both `.lproj` tables). **Layer 4 has no verdict for
this round**: the session twin refused with the §381 AX wedge (`1 element(s) in
the window list, none with role AXWindow, while the window server reports 1
window(s)`) identically for the candidate bundle and for the installed 0.1.82
bytes, so it is that session's accessibility, not this build (row 1235); the
console instrument was not run (§324). Runner layers 1–3 green (Swift 852 with
3 skipped, updater 19, MCP smoke incl. 29 tool pairs). On this Mac
`/Applications/AgentSpace.app` is 0.1.82 (565) — this fix arrives with the next
「检查更新」.

Published 0.1.82 (§383, 2026-10-12): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.82),
source [ddfdb7a](https://github.com/misswell/AgentSpace/commit/ddfdb7a7af2c51db4e82dfbe959dee74fba8aacb),
[Actions 38192769508](https://github.com/misswell/AgentSpace/actions/runs/38192769508)
all jobs passed; `releases/latest` returns v0.1.82. DMG 23,212,728 bytes,
sha256 `b5562ba36790aadb3481959b12df3df1112a0cd1424748e2d8b6555a1505922a`.
Apple live `notarytool info` readback: App ZIP `4d53cfe6-de2f-4fdf-b90d-be86ca8a4ddf`
and DMG `be7f74de-2c5d-4945-97db-f803e3e4bee5` both **Accepted**.
Downloaded DMG matches that digest; inner App 0.1.82 / MCP 0.1.16,
deep strict signature, Developer ID / Team U8U443D7ZL, App and DMG staples,
and Gatekeeper (`accepted`, `Notarized Developer ID`) verified.

The MCP surface gains application
and window discovery/control, named AX actions and unique scalar writes,
resource opening, hover and the agent account's text clipboard. Both naming
families are generated from the same schemas/callbacks. Screenshot point
conversion now includes downscaling and display origins, and the display index
is correctly 1-based. The service and production dependencies travel in the App;
integration prefers its launcher instead of an unpublished npm package, and
binary discovery uses Helpers rather than a case-insensitive GUI collision.
**Worker + MCP delivery change**: update/reinstall the Worker as needed, rerun
client integration, and restart that client. Node 18+ remains required. See
`docs/MCP_SYSTEM_FEATURES.md` for coverage and human-only boundaries. Local source
gates and the current-source agent-session GUI check pass (§383 rows 1225–1227);
live scalar writes and window operations pass after the session’s AX recovers.
Minimized windows restore through AXRaise, then need a fresh listed identity.
The downloaded official bundle completes a real MCP handshake and list call
against an empty scratch registry (count=0, accounts/spaces=[]). Final MCP
run: 30 tests, 29 passed, 1 optional checkout-CLI test skipped, 0 failed.
Installer: `/Users/guofeng/Downloads/AgentSpace-0.1.82.dmg`.

Published 0.1.81 (§382 rows 1207–1216, 2026-10-10): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.81), source [7ee8b54](https://github.com/misswell/AgentSpace/commit/7ee8b540d50883707e1ad1da12f0f49773654f58), [Actions 38057526887](https://github.com/misswell/AgentSpace/actions/runs/38057526887) all jobs passed; published 14:02:37Z, DMG 6,887,511 bytes with sha256 `cc3e1460ca1484f2c2f6688f335d6d7dd9452f6c5c1ea534c61a7cb2fb83d12c`, Apple **Accepted** for both `AgentSpace-app-notarize.zip` (`402d8e03-b01b-4d51-a110-12fb795cb61a`, 14:00:12Z) and `AgentSpace-0.1.81.dmg` (`e24be1eb-6222-4380-b343-5537226f96f5`, 14:01:23Z); the downloaded asset re-hashes to that digest and its mounted App is **0.1.81 (563)**, `codesign --verify --deep --strict` clean, `spctl -a -vvv -t install` → `accepted`, `source=Notarized Developer ID` (`Developer ID Application: Guofeng Liu (U8U443D7ZL)`), `stapler validate` → `The validate action worked!`. Runner layers 1–3 green (Swift 832 with 3 skipped, updater 19, MCP smoke) and the local run before it agreed (832/3, MCP 24/24, updater 19, smoke) — **and layer 4 answered 14/14 in the agent account's session this time** (`/tmp/as-382/AgentSpace.app` via `session-gui-verify.sh`), the same instrument that refused in §381: that session's accessibility has recovered. **What changed**: every delivered frame used to write `surfaceSize`/`lastError`/`streamNotice`, queue an arrival notice to the main queue, and (once per layout) rewrite the layer's `drawableSize` — 30–60 complete interface updates a second on the thread that also services the hand. Now a frame publishes only what an interface reads changed (`FrameSurfaceStatus` in Core, six deterministic unit tests), arrival notices are throttled to 4 Hz, the CPU fallback layer is retired once, a layout that changed nothing leaves the layer alone, and the pointer path remembers the panel's rate for a second. Measured with one test file on two trees, same agent and same live stream: **14 frames cost 48 interface publishes before the fix and 5 after** (the assertion fails on the pre-fix tree, 48 > 8), with a settled still desktop showing 25 frames and 0 publishes. A new log line — `viewer cost retinaDesktop: frames=29.3/s mainThreadUpdates=0.0/s layoutPasses=0.0/s sinceOpen received=71` — now puts frames, main-thread updates and layout passes side by side in the field. **What this round does not claim, stated rather than smoothed over**: the 92.4%-of-one-core window that started it published **zero** frames in its 13 s (whole-surface damage, a stream restart every ~5 s), so that number is not attributed to the per-frame path; the stall is recorded as its own lead (§382 row 1213), as is a `frame.requestFull` observation with its numbers and no cause. The console instrument was not run and the owner's own screen was not measured (§324). On this Mac `/Applications/AgentSpace.app` is **0.1.80 (561)** — this fix arrives with the next 「检查更新」. App-side only: no Worker, no helper, no protocol or registry change, no admin approval.

Published 0.1.80 (§381 rows 1194–1206, 2026-10-10): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.80), source [0c21bdd](https://github.com/misswell/AgentSpace/commit/0c21bdd3f9be9066163c701e9a493450f8ac94f6), [Actions 38043707379](https://github.com/misswell/AgentSpace/actions/runs/38043707379) all jobs passed; published 10:14:10Z, DMG 6,879,092 bytes with sha256 `fe66973e1e5365c17ea305c9d808b7b2a088bceb7c59a95d8a2f5e3a70af814c`, Apple **Accepted** for both `AgentSpace-0.1.80.dmg` (`98b2a023-8bcd-42d6-9772-477047f264bc`, 10:12:57Z) and the App ZIP (`eeb2d45e-1ce2-4525-a444-1181390ed61b`, 10:11:47Z); the downloaded asset re-hashes to that digest and its mounted App is **0.1.80 (561)**, `codesign --verify --deep --strict` clean, `spctl -a -t install` → `source=Notarized Developer ID` (`Developer ID Application: Guofeng Liu (U8U443D7ZL)`), `stapler validate` → `The validate action worked!`. Runner layers 1–3 green (Swift 825 with 2 skipped, updater 19, MCP smoke) and the local run before it agreed (825/2, npm, updater 19, smoke). **Layer 4 has no verdict for this release** — see the last paragraph. **What changed**: the Desktop Viewer crashed five times this afternoon (16:13, 16:29, 17:02:25, 17:02:58 — the report the owner pasted — and 17:03:53), every one on 0.1.79 (558) and every one the same mechanism: a window's per-display-cycle budget for constraint updates runs out (`Marking window … (limit: 47, count: 49)` in AppKit's own DisplayCycle log) and the NSException that follows either reaches `NSApplication _crashOnException:` (SIGTRAP) or escapes the display cycle (SIGABRT). Two owners were trading one window frame inside a single cycle — the aspect conform in `DesktopViewerWindowController.viewportDidLayout` (keeping the remote desktop undistorted) and SwiftUI's `updateAnimatedWindowSize` (keeping the window at the content's own minimum) — and at 749 pt wide the arithmetic has no answer: a 16:9 desktop wants a 421 pt viewport, the viewer's own minimum is 520, so the frame alternated `552 ↔ 454` while the origin walked off the screen. **It is a 0.1.79 regression, and the ingredient is §380's safe-area release** — the same saved window frame fed to four builds in `/tmp` (never `dist/`, per the dist rule): 0.1.78 survives, 0.1.79 crashes, 0.1.79 minus `.frame(minHeight: titlebarHeight)` *still crashes*, 0.1.79 minus `.ignoresSafeArea(.container, edges: .top)` survives. The fix, App-only: the conform is queued out of the layout pass that measured it and re-checks the aspect when it runs; its target must satisfy the aspect **and** the viewer's minimum, so a narrow window is *widened* instead of having its viewport pushed under the minimum (`DesktopViewportSizing.contentSize` computes inside the legal band and returns `nil` when the band is empty, which the caller logs and leaves alone); and a saved frame the window cannot be reached from is moved back on screen after the window is ordered. Measured on the window that crashed: `conform #1 viewport 749x520, expected height 421: window 749x552 → asked 924x552 → 925x552`, then nothing for 90 s where the old build produced dozens a second; §380's merged strip line, its ⓘ popover and a +80/+60 drag were re-verified on the fixed window, and a corner drag (1120×662 → 1025×609) still lands the viewport on the display's aspect. The cost, stated rather than hidden: on a 16:9 desktop the viewer window can no longer be dragged narrower than about 924 pt (the width that keeps the aspect at the viewer's minimum), and on a display whose shape cannot hold at that minimum on this screen the picture is left as it is with a `no re-fit is available` log line. **Layer 4**: the session twin ran and **refused** — that agent session's accessibility stopped reading *any* newly launched app's windows at about 17:40 (this app *and* a TextEdit control opened with a real document answer the app element in place of their windows; Finder, launched earlier, reads normally), so `tests/SessionUI` now exits 3 naming the control instead of scoring checks it could not see; the shipped 0.1.79 bytes show the same four FAILs in that state, so none of it belongs to this build. The console instrument was not run (§324). App-side only: no Worker, no helper, no protocol or registry change, no admin approval.

Published 0.1.79 (§380 rows 1182–1193, 2026-10-10): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.79), source [15e9bbf](https://github.com/misswell/AgentSpace/commit/15e9bbff9cd33fb2944bdfcc573f1c44790bfb61), [Actions 38033277509](https://github.com/misswell/AgentSpace/actions/runs/38033277509) all jobs passed; published 07:14:55Z, DMG 6,874,955 bytes with sha256 `4b95b18cfc17ed48dfd9e7cf79beb840a0c61fc9259ee3407b525094e9c5a075`, Apple **Accepted** for both `AgentSpace-0.1.79.dmg` (`ff11d497-c93b-400a-8e64-880fb8a3573f`) and the App ZIP (`ebb50355-5794-4a61-bf5b-a4c04bda6444`), channel readback 0.9 s later with `ok the update channel offers the gated bytes`; the downloaded asset re-hashes to that digest and its mounted App is 0.1.79 (558), notarized, stapled, deep-strict clean. Runner layers 1–3 green (Swift 816, updater 19, MCP smoke) and layer 4's **session twin answered 14/14 on this candidate** — the first time that instrument ran against a bundle carrying this feature, though it drives the management window and never a viewer (row 1191). **What changed**: the Desktop Viewer's control strip is now one row with the traffic lights, and *centred* with them. Two facts, both measured in the agent account's own session on the real window: §361's merge never took because `NSHostingView` hands the title bar to SwiftUI as a **top safe-area inset** (released with one modifier, row 1182/1185), and once it did take, the strip's own 24 pt height inside the 32 pt band sat its text 4 pt above the lights — so the header now matches the band (`window.frame.height − contentLayoutRect.height`), reading 103.5 against the lights' 104.0 (row 1188). The viewer writes one `viewer-chrome` log line per window saying where the strip landed, and that line is what surfaced the 4 pt: it said `one row with the window buttons` while its own numbers (`736..760` of a 32 pt band) said *not centred* (row 1187). **One release was cancelled mid-publish on that reading** — run 38031557398 stopped during sign/notarize, `releases/latest` was still v0.1.78, the tag was deleted and re-created on the aligned commit, and `AgentSpace-0.1.79.dmg` therefore exists twice at Apple; the digest distinguishes them (rows 1190, 1192). Clicks inside the band still reach their buttons, ⓘ still anchors its popover, and the strip's empty space still drags the window exactly the distance of the drag (row 1189). **The owner took it the same afternoon, and the instrument answered on their own screen** (row 1193): `/Applications/AgentSpace.app` is 0.1.79 (558), and the first viewer window they opened logged `control strip occupies 630..662 of a 662 pt window; title bar is 32 pt, so the strip starts 0 pt below the top edge — one row with the window buttons` — `662−630 = 32`, the strip *is* the band. The same update re-ran §379's pin chain in order from the live logs (old worker restored both keys at 15:46:12 → new worker read the before-state and wrote `the account will not lock itself: unset→0, unset→2147483647` at 15:46:23), and the ByHost plist holds both keys as that user. Two things that sentence does not buy: every in-app update leaves an **11-second window** in which that account's screensaver is back to macOS's own settings, and **row 1176 still has no answer** — no `lock evidence` line exists after the apply, so the next 「关闭屏幕共享窗口」 is the test. App-side only: no Worker, no helper, no protocol or registry change, no admin approval.

Published 0.1.78 (§379 rows 1171–1181, 2026-10-10): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.78), source [0531d51](https://github.com/misswell/AgentSpace/commit/0531d51eb9ab1d5a463b701a50261491924bf51c), [Actions 38018914509](https://github.com/misswell/AgentSpace/actions/runs/38018914509) all jobs passed; published 03:07:38Z, DMG 6,867,955 bytes with sha256 `da28885b9c294c94620205691e591273d0e315bbc24f08741f70977d10c401f5`, Apple **Accepted** for both `AgentSpace-0.1.78.dmg` (`9f75c20e-b614-4ca3-b7eb-1906838cbacf`) and the App ZIP (`ea4d6edf-66e9-4289-9baa-95401af28578`), and the channel readback closed 1.2 s later with `ok the update channel offers the gated bytes`. Runner layers 1–3 green (Swift 816, updater 19, MCP smoke); layer 4 did not run, and this time its prerequisite probe actually answered on the runner (row 1181) — the blocker is the console session and this app's own grant, not the absence of any grant, so row 1150 still stands. **What changed**: §376's sentence that no screensaver setting can prevent a disconnect lock was true of `idleTime` and false of the lock. Apple asks loginwindow `SACScreenLockEnabled:` before it locks, loginwindow answers it from the account's own `askForPasswordDelay`, and `INT_MAX` turns the lock off (`Lock on, but int_max, setting to NO`, read out of the live binary and matched against the 09:56:11 field chain). The Worker therefore pins a second key while it is installed, recorded per key and restored per key, with legacy one-key records still readable (row 1174). **The cost, stated where a person will read it**: for as long as a Worker is installed, that agent account's lock screen stops demanding its password — AGENTS.md §8, the Worker's own comment, and the release note all say so, because the owner asked for a desktop that survives closing the window («关闭窗口不退出子账号桌面啊，否则我登录解锁干什么?»). `askForPassword` is still never written, and the test that guards it now matches the quoted literal so the legal delay key cannot trip it. **What is still open** is row 1176, and this release is the instrument for it: whether a pinned delay makes `SACScreenLockEnabled:` answer `returning:0` on a real disconnect. Read it from the shipped logs — the Worker's apply line names both keys it wrote, and `lock evidence: … passcodeDelay=` is the reading. On this Mac at 11:47 the *before* half is already recorded: `/Applications/AgentSpace.app` is 0.1.77 (550), the installed daemon carries none of 0.1.78's three new log strings, and `agentspace exec AgentUse` reads the account's screensaver domain as `{ idleTime = 0; }` with no delay key yet — so the update must be followed by allowing the Worker reinstall, or the desktop keeps locking (row 1180).

Published 0.1.77 (§378 rows 1162–1170, 2026-10-10): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.77), source [f105c25](https://github.com/misswell/AgentSpace/commit/f105c25ae48e457d853df2683cf32230c6b3d4cb), [Actions 38011513528](https://github.com/misswell/AgentSpace/actions/runs/38011513528) all jobs passed; published 01:09:58Z, DMG 6,815,913 bytes with sha256 `5de22796d65c7ec4d95ca28d8c92a9784ddf05ced2cac3abf71d10dbed67b406`, `notarytool` `The validate action worked!`, `spctl` → `source=Notarized Developer ID`, and the channel readback closed with `ok the update channel offers the gated bytes`. Runner layers 1–3 green (Swift 813, updater 19, MCP smoke); layer 4 remains unavailable, so row 1150 still stands. **This is the round that explains the owner's two reports**: `sessionInfo` decided "does this account have a GUI session" by looking for `com.apple.uisecd` / `ATTRS` in `launchctl print gui/<uid>`, and a live macOS 27 session prints neither (measured: 109,127 bytes headed `type = login`, both greps zero) — so sign-in had *never* completed on this Mac, and §377's "the login succeeded, only its explanation was missing" is retracted in place. The probe now reads launchd's own answer and keeps "refused" separate from "no session". **The fix lives in the root helper**: an in-app update replaces only `/Applications/AgentSpace.app`, so after 「检查更新」 the person must let the app reinstall the helper (一次管理员授权) — the sheet now says so up front instead of spinning for ten minutes. The published bytes are a second copy here, not just the runner's word: `gh release download v0.1.77` hashes to `5de22796…` at the full 6,815,913 bytes (the direct `github.com:443` route never completed — seven attempts, `curl` 28/52/56 — while the API asset endpoint served it fine), its mounted App reports **0.1.77 (550)** and passes deep-strict `codesign`, `spctl -a -t install` → `source=Notarized Developer ID` and `stapler validate`, and the embedded `agentspace-helper` in those bytes contains `sessionDomain` / `type = login` / `hasGraphicalSession`. `/Applications/AgentSpace.app` on this Mac is already **0.1.77 (550)** (written 09:07:14) with the same four strings in its own daemon. What remains unverified is the field readback: no `sessionInfo` line exists yet, so row 1168 (does root's `launchctl print gui/<uid>` answer for another account?) and the log-level fix are waiting on one click of 「登录 / 解锁 Agent」. The one part of that question that could be answered without a click has been: between 09:28:59 and 09:31:04 this machine's 0.1.77 helper reinstalled and restarted the agent Worker for uid 503 — `agentspace status AgentUse` reads `Ready`, `worker running (pid 27004)` at uid 503 — and placing a job in `gui/503` is the helper's own `launchctl bootstrap`, which uid 501 is refused for — and that session was not newly created, since agentuse's `loginwindow` is still pid 28160 from Oct 8 17:18:54. So root does reach that account's GUI domain; only its `print` remained unread — that last half closed the same morning, in the field, with `domain=graphical` answered seven times by the released daemon (§379 row 1171).

Published 0.1.76 (§377 row 1160, 2026-10-09): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.76), source [b75cb77](https://github.com/misswell/AgentSpace/commit/b75cb776ecc7388ab3a80955cf9fb1cd585ed778), [Actions 37884919754](https://github.com/misswell/AgentSpace/actions/runs/37884919754) all jobs passed; published 04:48:51Z, DMG 6,792,723 bytes with sha256 `9d1238151743b32c771636228b521dcad4d82c4272cb6145f773110384201b48`, `notarytool` `The validate action worked!` for App and DMG, `spctl` → `source=Notarized Developer ID`, and the channel readback closed with `ok the update channel offers the gated bytes`; re-downloaded on this machine the asset hashes to that same digest and its mounted App reports 0.1.76 (547), notarized and stapled (row 1161). Runner layers 1–3 green (Swift 809, updater 19, MCP smoke); layer 4 remains unavailable on a runner, so row 1150 still stands. The change is App-side: the sign-in deadline is now per wait state instead of per click, only `.desktopLocked` is open-ended, and giving up logs which state never cleared. **The owner's machine was still on 0.1.74 when this shipped** — the automatic check runs only at launch, so 「检查更新」 or a relaunch is what delivers rows 1154–1160.

Published 0.1.75 (§377, 2026-10-09): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.75), source [d0cdddf](https://github.com/misswell/AgentSpace/commit/d0cdddf5475abb189d8db7e1016510beb742e845), [Actions 37882542936](https://github.com/misswell/AgentSpace/actions/runs/37882542936) all jobs passed; published 04:18:08Z, DMG 6,815,056 bytes with sha256 `e8ad6bb185e8996641a4469bd3b068ee763a3980a07de0f9084286c9ce0e060d`, and the runner read `releases/latest` back answering v0.1.75 with that same digest. The sign-in sheet now names which of the four conditions it is waiting on (four new keys in both `.lproj` tables) and logs each change under category `login`; the lock-evidence line lost two inventions — `CGSSessionScreenLockedTime` renders as the absolute clock time it is, and its labels were renamed so the product's own redactor no longer eats `askForPassword=`. **Its deadline rule was too broad and is corrected in 0.1.76**; the correction is appended to `docs/releases/v0.1.75.md` rather than silently rewritten.

Published 0.1.74 (§376, 2026-10-09): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.74), source [da3b93a](https://github.com/misswell/AgentSpace/commit/da3b93a22f31a9fcf8a2f684db07c97e605f32df), [Actions 37879605530](https://github.com/misswell/AgentSpace/actions/runs/37879605530) all jobs passed; published 03:38:20Z, DMG 6,792,753 bytes with sha256 `6b61cd3f38be836cc336183e28249db4d35bb7281595198308a01bfce3243bac`, `releases/latest` read back as v0.1.74 carrying that digest (row 1153). While a Worker runs it holds the agent account's own `com.apple.screensaver`/`idleTime` at 0, recorded first and restored on stop, and the desktop viewer locks its own overlay and carries **Sign In or Unlock Agent**. This is the build the owner's Mac self-updated to — `/Applications/AgentSpace.app` reports 0.1.74 (545), verified in place (`codesign --verify --deep --strict`, `spctl -a` → `source=Notarized Developer ID`, `stapler validate`), and its Worker's log lines are the evidence behind §377 rows 1154–1158. The same bytes were later re-downloaded from the channel and hash to `6b61cd3f…` here (row 1153). Layer 4 is still red for every bundle (row 1150), so no live-UI claim backs these releases.

Published 0.1.73 (§375, 2026-10-09): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.73), source [dcc3b73](https://github.com/misswell/AgentSpace/commit/dcc3b733e6d3c012d72f18e093f1ff9215ddd900), [Actions 37868766509](https://github.com/misswell/AgentSpace/actions/runs/37868766509) all jobs passed. `releases/latest` answers v0.1.73. The patch clears a stale `WORKER_OUTDATED` alert after a successful Worker repair and stops the Desktop Viewer from presenting a locked session's wallpaper as a usable desktop. The downloaded DMG at `/Users/guofeng/Downloads/AgentSpace-0.1.73.dmg` is 6,716,216 bytes with sha256 `00e440c11ff66ce0a444ce906f8b2c35c96894730c7b628afcc107d98c4e9c00`; its inner App reports 0.1.73 (542), staple validation, deep strict signature and Gatekeeper validation pass. The runner gate covered layers 1–3 and recorded layer 4 as unavailable on hosted runners; local Swift and MCP tests passed, while the live GUI gate was not disturbed during the owner's active Screen Sharing session.

Published 0.1.72 (§372–§374, 2026-10-09): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.72), source [2a00102](https://github.com/misswell/AgentSpace/commit/2a00102a27f7585e75adf52419ce7709aaa9685a), [Actions 37867150025](https://github.com/misswell/AgentSpace/actions/runs/37867150025) all jobs passed. `releases/latest` answers v0.1.72. The release adds **Sign In or Unlock Agent** through Apple's Screen Sharing login and waits for the target desktop's `ready` state; the Worker remains online while a locked desktop is shown as `Locked`. The final local package and CI package passed their respective signed/notarized gates; the local AgentUse session GUI passed 14/14. Apple accepted App ZIP `f3764180-526f-473d-b233-7671b43aa2c8` and DMG `5192bdb2-af4b-4962-a234-9082c8371b9a`. The downloaded release DMG at `/Users/guofeng/Downloads/AgentSpace-0.1.72.dmg` is 6,708,542 bytes with sha256 `282335338f88a7e07e7946037c09767ddcf5437f1e3a6f93121a33566492fdcf`; inner version 0.1.72, staple, deep strict signature and Gatekeeper validation pass. A later status probe may show AgentUse locked again; that state is recoverable through the new unlock entry.

Published 0.1.71 (§371): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.71), source `e7334ad`, [Actions 36811809747](https://github.com/misswell/AgentSpace/actions/runs/36811809747) all jobs passed. `releases/latest` answers v0.1.71. Marketing-only round — no product change, so no update press is needed; installed users can skip this one. The release carries the promo animation as assets: `AgentSpace-Promo-1080p.mp4` (9,792,188 bytes, sha256 `f147a2ab…cc2eebb`) and `AgentSpace-Promo-Vertical-1080x1920.mp4` (9,789,798 bytes, sha256 `1ab1111c…1ff728f9`), both re-downloaded and digest-verified, plus `poster.png`. Source pipeline in `marketing/promo/`; no QR code anywhere by design.

0.1.71 implementation (§371): a reproducible motion-graphics pipeline (`promo.html` pure seek(t) timeline, `render.mjs` headless-Chrome frame capture over CDP, ffmpeg H.264), 38 s at 30 fps in 1080p and 9:16 vertical. Copy reads from the repo's own artifacts (real MCP tool names, real CLI verb, shipped AppIcon). Product diff is exactly the four version strings. Determinism, frame-size sweep and the no-QR claim are recorded in §371 rows 1122–1125.

Published 0.1.70 (§370): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.70), gated source `4d2414d` (runtime fix `8d53ed5`), [Actions 36676564052](https://github.com/misswell/AgentSpace/actions/runs/36676564052) all jobs passed. Four local layers verified; unlocked AgentUse session GUI 14/14. Apple App submission `95d79da3-4c51-45fd-9d03-d3ebb681f4dc` and DMG submission `31d1e2c2-b383-4426-bda4-268d11481ff2` read back Accepted. Latest serves v0.1.70; DMG 6,567,301 bytes, sha256 `3847b38f5fb90b2e8b41287db2be33f87f63767b5603075798cbbc49c2622e1f`. Download digest, both staples, inner version and deep strict signature verified. Check for Updates, then reopen desktop/application viewers; the quality-switch freeze fix is App-only.

0.1.70 implementation (§370): quality switches created a new FrameClient but SwiftUI reused a RemoteSurfaceNSView permanently bound to the stopped old client, leaving the new stream without render callbacks. RemoteSurfaceView now scopes its AppKit backing identity to the FrameClient, preserving the surface during ordinary same-client updates. Actual hosting-view regression went red on all six replacements and green after; the live AgentUse chain applies frames in all six modes. App-only; Check for Updates and reopen viewers once published. Layers 1–3 pass; after the owner unlocked the console, AgentUse session GUI passed 14/14 against the same candidate. All four local layers are verified; release is published and verified. The locked-session missing-content verdict affected installed 0.1.69 too.

Published 0.1.69 (§369): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.69), source `c4623ee` (runtime implementation `50c019a`), [Actions 36663398833](https://github.com/misswell/AgentSpace/actions/runs/36663398833) passed. Local four-layer gate passed; Apple App submission `06111391-bcb0-4817-b8cc-1fae0592b968` and DMG submission `5830b805-d351-4fa8-a336-e771c1425143` read back Accepted. Latest serves v0.1.69; DMG 6,565,164 bytes, sha256 `d6aea90fd0369c13fcd431ba23e4e6076b124d33a13fe6618464514f26e33442`. Download digest, both staples, inner version and deep strict signature verified. Check for Updates, then reopen application windows; hidden takeover is now Auto / 自动, and the old Auto setting is directly deleted.

0.1.69 implementation (§369): includes §368 shared desktop/application implementation and direct removal of the old Auto preference. The 0.1.68 tag failed two fixed-sleep asynchronous test assertions on the runner and produced no release; tests now await actual delivery with a bounded deadline, retain their packet assertions, and verify reset while new travel succeeds. The existing tag is preserved.
0.1.68 implementation (§368; tag blocked by CI, superseded by 0.1.69): Open Application now hosts the desktop's RemoteSurfaceView and RemoteViewerInput, with the same raw press phases, timed final-hover delivery, KeyboardForwarding monitor, frame-rate preference and InputRatePolicy. Both hosts share the per-account InputChannelRegistry socket. Removed Fusion's duplicate pointer/fallback/key router and surface, low FPS preference/caps; window identity/capture and coordinate mapping remain. Window cursor reports are translated from global to local points. Hidden takeover is now labeled Auto / 自动; the old pause-to-sync Auto and its saved setting are deleted without migration. App-only; Check for Updates and reopen application windows.

0.1.67 candidate (§367): the owner reported the dashboard stale until a manual refresh, 「但配置里写的5秒」 — and the Settings slider had been a dead control since the first GUI commit: nothing consumed `statusRefreshSeconds` (§30 recorded the no-poll state, §49 pinned only the slider's bounds). The main window now polls every account's snapshot on the slider's interval (default 3 s, §53 floor 2 s enforced in Core, re-read per tick), the tick stays lightweight (one status RPC per account; helper/version/disk stay event-driven), and a moved registry hands over to the full reload. Live red/green inside the agent session: 0.1.65 = 1 status RPC then silence; fixed = strict ~3.1 s and ~5.2 s cadences at the default and 5 s settings. App-only; 「检查更新」 alone. Swift 772/772, MCP 24/24.

Published 0.1.66 (§366): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.66), source commit `1d54798`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36656519285) passed. Clean-source Swift and updater/MCP gates passed; local session GUI passed. DMG 6,536,365 bytes, sha256 `e3654c60…`, App and DMG notarizations read back as Accepted; download digest, staples, inner version and deep strict signature verified. Cursor controls no longer queue behind the frame reader and the actual sprite layer respects hidden mode. Worker 0.1.63+ needs only Check for Updates.

0.1.66 implementation (§366): hidden takeover now gates the actual CALayer, not just proxy metadata. Cursor/FPS RPCs run on a separate control queue while the frame reader blocks; hidden mode disables embedded capture regardless of shape-channel readiness, including picker changes and Fusion restarts. Regression loops went red before the fixes and green after. App-only; Worker 0.1.63+ requires only Check for Updates.

Published 0.1.65 (§365): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.65), source commit `d3de308`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36556374976) passed. DMG 6,528,000 bytes, staples validate, inner App 0.1.65, Apple accepted both submissions. Fixes the embedded-cursor switch's delivery (`FrameClient` remembered-and-repushed); 「接管隐藏鼠标」 needs only 「检查更新」 when the worker is already 0.1.63+.
Published 0.1.64 (§364): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.64), source commit `0af55e5`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36553069408) passed. Staples validate, inner App 0.1.64, Apple accepted both submissions. 「接管隐藏鼠标」 now hides the internal (in-picture) cursor and never the person's own; **the pointer needs 「检查更新」 and, for anyone who has not installed the 0.1.63 worker, 「重新安装助手…」**.
Published 0.1.63 (§361–§362): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.63), source commit `69a7f57`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36550079611) passed. DMG **6,525,394** bytes, `sha256:fb98a7d3…`. Staples validate, inner App 0.1.63, Apple accepted both submissions (read back with `asc notarization list`). Carries the cursor-channel root-cause fix (§362: the shape-proof announcement ran on a parked main queue, so `cursorShapes` was never advertised), the merged title bar (§361) and the §363 rules round. **Retake: 「接管隐藏鼠标」 needs 「重新安装助手…」 — the fix is in the worker.**
Published 0.1.61 (§356): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.61), source commit `ce96acd`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36535449906) passed. DMG **6,522,510** bytes, `sha256:8e72ddf7231b460e`. Apple accepted both submissions (read back with `asc notarization list`); DMG and inner App staples validate, inner App version 0.1.61, deep strict signature verification passes. `releases/latest` answers `v0.1.61`. This round restores 「接管」 beside 「接管隐藏鼠标」; v0.1.60 was consumed by the parallel first-open round.
Published 0.1.60 (§357): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.60), source commit `0c94ef1`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36535311754) passed. DMG **6,522,721** bytes, `sha256:ea7c673b79eba4c7050f0caa6d35e9b8b0a35e17490ef0af3a8a9498d2f83ed9`. Apple accepted DMG `5c09c8d8-c662-41db-bb7b-731004faca57` (read back with `asc notarization list`); DMG and inner App staple validation, inner App version 0.1.60, deep strict signature verification pass. Carried the first-open fix (§354), the takeover-restore code and the §355 renumber; superseded as `latest` by 0.1.61 within the hour. Its first workflow attempt died at validation in 8 s — the tagged CLI still said 0.1.59 (§354's file list omitted `main.swift`) — and the tag was re-pointed before anything was built (§357 row 1071).
0.1.63 candidate (§361–§362): the viewer's status strip becomes the title
bar — one row instead of two. `.fullSizeContentView` + transparent titlebar
+ hidden title: the traffic lights sit on the strip's left (78 pt inset),
the strip's empty space drags, the reclaimed row goes to the viewport, and
the title string stays for Mission Control. §362's capability-announcement
fix rides the same release. **App + Worker both change: 「重新安装助手…」 is
required.** Swift 764/764.
0.1.65 candidate (§365): the owner's 0.1.64 retest («内部光标依然存在», app and worker both 0.1.64) closed the last unmeasured link. Measured first: a probe in the agent session proves ScreenCaptureKit honors a live `updateConfiguration(showsCursor:false)` — moving the session pointer changes ~120 px with the cursor on and **0 px** after the update. Then the delivery defect: `FrameClient.setEmbeddedCursor` dropped its one call into `streamID == nil` (the cursor channel proves ~17–40 ms after the input connection opens, inside the window where `frame.open`/SCStream creation has not returned) and never repeated it. The preference is now remembered and pushed the moment the stream exists, and again on reconnect; Fusion's call site rides the same path. App-only; Swift 764/764. Layer 4 stays in the degraded-environment state recorded at §364 row 1090.
0.1.64 candidate (§364): the owner settled the cursor semantics — 「接管隐藏鼠标」 hides the **internal** cursor (the one drawn inside the remote picture), never the person's own; hiding the local cursor is what produced the laggy feel they rejected. `MouseCaptureMode` now splits `hidesLocalCursor` (false for both takeover modes, unchanged for auto/clickToCapture) from `hidesInternalCursor` (takeoverHidden only); the desktop viewer's transparent rect, sprite gate and the proxy's per-packet gate (which had defaulted to true since §359 and defeated the mode gate) all follow them and re-apply on picker change; Fusion drives the painted cursor from the channel alone so hiding the internal cursor cannot re-enable it. App-only; the painted cursor's worker half shipped in 0.1.63. Swift 764/764 with 8 mode pins.
0.1.62 candidate (§359): the owner's live test — 「接管隐藏鼠标未实现。里面的鼠标依然显示了」 — was right, and the trace says it had never worked: the desktop viewer's `setEmbeddedCursor` rode a closure whose weak `frameClient` capture was taken 25 lines before the assignment (nil forever), and the worker's `showsCursor` setter rode `updateFrameRate`, whose unchanged-rate early return swallowed the `SCStream.updateConfiguration` that alone pushes `showsCursor` to a live stream — the picture painted its own cursor for the stream's whole life. The client is now created before the closures capture it, the setter forces the configuration push, and the cursor-sprite proxy no longer re-enables itself per packet (which would have defeated 接管's cursor-visible mode too). Both products rebuild; Swift 764/764, MCP 24/24, smoke, updater 19/19, four-layer gate green with session 14/14. Ships in the tree's 0.1.62 release together with the pause-overlay round (§358); the notes now say 重新安装助手 is required.
0.1.61 candidate (§356): the owner corrected §351 — 「保留【接管】，增加【接管隐藏鼠标】，不是替换名字」. The takeover mode is restored beside takeoverHidden instead of being folded into it: both capture on entry and follow continuously (`.desktop` policy, both hosts), and they differ only in cursor presentation — takeoverHidden hides the person's cursor and draws the worker's sprite (unchanged default), takeover keeps the person's own cursor as the pointer and never draws the sprite (`MouseCaptureMode.hidesCursor` gates the desktop viewer's transparent cursor rect, the sprite flag, and Fusion's hiding; the embedded-cursor XOR is untouched, so no mode can show two cursors). Old stored `"capture"` still resolves to takeoverHidden — nobody's stored choice moves. Picker: 接管隐藏鼠标／接管／自动／点击后接管. Swift 764/764, MCP 24/24, smoke, updater 19/19, session gate 14/14 in AgentUse against the /tmp 0.1.61 candidate.
0.1.62 candidate (§358): ⏸ stops lying. Pressing pause showed
「正在抓取 Agent 的桌面…」 with a spinner — the dark states had only two
spellings (live, or stream-gone) and the second rendered 「Capturing…」
whatever the reason. A paused window now shows 「画面已暂停 · 点击恢复」,
one click anywhere or the toolbar ▶ goes live again, and a paused window
consumes no keys (same rule as sleep). Swift 764/764. App-only.
Published 0.1.59 (§351–§353): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.59), source commit `c59ba28`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36529968998) passed. DMG **6,518,838** bytes, `sha256:c32e394a50c305457c9d6f6d586ed67928c7b2abe92f29252192e2d7b68ccef5`. Apple accepted App ZIP `9d4b1790-a9db-461a-9fe1-f8521beb01cb` and DMG `b6021d8b-6ee3-4f5c-b568-a49267960f6b` (read back with `asc notarization list`). Fresh download matches the published digest; DMG and inner App staple validation, inner App version (0.1.59) and deep strict signature verification pass. `releases/latest` answers `v0.1.59`. Three rounds, one tree: §351 the takeover-hidden mouse as the visible default, §352 three more integrate clients, §353 viewer-window sleep. **Console was locked during the round's own gate attempts — the session twin answered 14/14 after unlock (row 1062).** App + bundled CLI only: 「检查更新」 alone.
Published 0.1.58 (§350): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.58), source commit `413f267`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36517636402) passed. DMG **6,485,954** bytes, `sha256:6459f53b3089f52bce99f7a349d5a153aea8ebfe22e16359e14b78bbaf1110cb`. Apple accepted App ZIP `5b577110-c8bb-4e6f-b12c-37427d7106bc` and DMG `ce70ca6f-3098-43e5-8059-a3ebfe6c580b` (read back with `asc notarization list`). Fresh download matches the published digest; DMG and inner App staple validation, inner App version (0.1.58) and deep strict signature verification pass. `releases/latest` answers `v0.1.58`. App-only change — 「检查更新」 alone; the toolbar settings entry now opens Settings, and the session gate presses the gear as its opener (14/14).
Published 0.1.57 (§349): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.57), source commit `560c611`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36516379616) passed. DMG **6,481,621** bytes, `sha256:b49eaac4fdc5f0e040f2969824c7c530406455df7419326869e507db77d9152a`. Apple accepted App ZIP `301d5fff-586b-4d0c-9ac4-160b7c37dc7a` and DMG `d73f80e1-85fc-475e-925a-2ac558abdefc` (read back with `asc notarization list`). Fresh download matches the published digest; DMG and inner App staple validation, inner App version (0.1.57) and deep strict signature verification pass. `releases/latest` answers `v0.1.57`. **Worker change — press 「重新安装助手…」 once after updating.**
Published 0.1.56 (§348): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.56), source commit `37dbdf7`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36514190463) passed. DMG **6,479,380** bytes, `sha256:841a9ecc28d3e647397d61d3462de8ab3d5dbbb6946146619b7760a80ae71751`. Apple accepted App ZIP `e44e6894-2f5a-4c26-b99c-7febff409176` and DMG `19b0157f-250e-46da-a80e-277d72a0d275` (read back with `asc notarization list`). Fresh download matches the published digest; DMG and inner App staple validation, inner App version (0.1.56) and deep strict signature verification pass. `releases/latest` answers `v0.1.56`. **Worker change — press 「重新安装助手…」 once after updating.**
Published 0.1.55 (§347): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.55), source commit `afad235`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36441052985) passed. DMG **6,471,252** bytes, `sha256:923680c12fd51344c94b1a142224a1979645207d54bf93a70523b6c58982b58b`. Apple accepted App ZIP `be2b000a-cb85-4076-950c-803a5d2108fc` and DMG `2a5ba03b-315a-4f12-831f-814278c63b9e` (read back with `asc notarization list`). Fresh download matches the published digest; inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.55`. The round fixes the empty-privacy-lists dead end (§347): the worker now asks for accessibility and screen recording at startup, so the prompts and list entries wait in the account's session. **Worker change — press 「重新安装助手…」 once after updating.**
Published 0.1.54 (§346): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.54), source commit `6437885`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36436015191) passed. DMG **6,469,902** bytes, `sha256:145dfb05d3334af8fbd5961ed8f1a9f78b17b66b3e3dbb666b81339db42b7c65`. Apple accepted App ZIP `a2695aaa-dd2f-4204-9252-26b82315c1c4` and DMG `0995acf0-64d7-49cc-aa32-9ff9b7917e25` (read back with `asc notarization list`). Fresh download matches the published digest; inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.54`. The round closes the connect flow's dead ends: completion → 「开始授权…」, the account page's missing-grants banner, and registry records that advance when a live snapshot outruns them. This machine now has a live attached account (`misswell`), so layer 4's session gate can run against published bytes again — row 1016's deferral closes with the next §346 append.
Published 0.1.53 (§345): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.53), source commit `4cf7127`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36425697079) passed. DMG **6,450,163** bytes, `sha256:285968c738dee684b9b971200645d4725f94531f24b31df6cf478b8a7adf308b`. Apple accepted App ZIP `e00c7c67-a072-4398-bb76-0ef90c4dd38a` and DMG `9c0ebc7b-b430-4b80-8473-c022ce6471dd` (read back with `asc notarization list`). Fresh download `/tmp/agentspace-0.1.53-release.dmg` matches the published digest; inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.53`. The round makes the helper approval flow visible (open System Settings, Recheck, poll) and fixes the helper refusing the CLI's own signing identifier; layer 4 deferred until an account is attached on this fresh system (§345 row 1016). **The installed helper only accepts the CLI after the owner presses 「重新安装助手…」 once on 0.1.53.**
Published 0.1.52 (§344): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.52), source commit `2997f7c`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36406827615) passed. DMG **6,394,357** bytes, `sha256:e159d5bef9de33ab4ed7508a4e056368cb29ce2fc3d3110ec7757b2ce786ca73`. Apple accepted App ZIP `d1e7e553-426e-4186-b223-288b799993ad` and DMG `509278a3-8fa0-4469-b686-9742ad275841` (read back with `asc notarization list`; the local notarytool keychain profile has vanished again). Fresh download `/tmp/agentspace-0.1.52-release.dmg` matches the published digest; DMG and inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.52`.
Published 0.1.51 (§343): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.51), source commit `53c620e`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36399796491) passed. DMG **6,409,333** bytes, `sha256:dd6469d52c28f73cc8a78cc039c840fd0dba989f59df2a37400271f3311a6fce`. Apple accepted App ZIP `0d64943d-34c7-4901-861b-e3b8df8ca97e` and DMG `fa253a64-9ff9-4f19-954f-aab6b7911f4a` (read back with `notarytool history`). Fresh download `/tmp/agentspace-0.1.51-release.dmg` matches the published digest; DMG and inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.51`.
Published 0.1.50 (§342): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.50), source commit `be056b9`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36390675945) passed. DMG **6,406,572** bytes, `sha256:36a60be43f5ecf7205cf9de8c2c4bb271efa49cf16a1a9496ca494e0248db3f9`. Apple accepted App ZIP `e0adb659-4680-4c39-bb64-15a45b6bdd15` and DMG `46c0f197-7f23-477b-acaa-7ee46690023e` (read back with `notarytool history`). Fresh download `/tmp/agentspace-0.1.50-release.dmg` matches the published digest; DMG and inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.50`.
Published 0.1.49 (§341): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.49), source commit `0d9eea1`, [Actions run](https://github.com/misswell/AgentSpace/actions/runs/36369768158) passed. DMG **6,408,312** bytes, `sha256:fe9fb2b23f8c129ec9e1957eaad3ecd4999de8223cadb16c89c5f753c70727a7`. Apple accepted App ZIP `af888826-7dc9-405d-b9e7-11e73e507d5d` and DMG `ae275264-5d10-4d0b-9a5d-18bc695c59af` (read back with `notarytool info`). Fresh download `/tmp/agentspace-0.1.49-release.dmg` matches the published digest; DMG and inner App staple validation, inner App version and deep strict signature verification pass. `releases/latest` answers `v0.1.49`.
Published 0.1.48 (§340): [GitHub Release](https://github.com/misswell/AgentSpace/releases/tag/v0.1.48), commit `4db8b68`, DMG **6,405,657** bytes, `sha256:e2dec49d885231fcfde1e616a8fc87ef23c84555abefab8de53f4d45d12e73d8`. Apple notarization accepted the App ZIP (`b42da36c-c3fe-40c3-9d4a-bf4ece42d0c4`) and DMG (`e2d279ea-cac7-45f1-b463-bb7a25b00573`); downloaded DMG checksum matches and `xcrun stapler validate` passed. `releases/latest` answers `v0.1.48`.
0.1.59 candidate (§351): the takeover-hidden mouse becomes a visible, default
mode. The owner's field report — 「鼠标貌似没有效果，我让你做的鼠标形式你没做」
— was right twice: §348 answered the named request with a semantics argument
and shipped no visible mode, and Auto's real default (settle-then-hover)
forwards nothing while the pointer moves continuously, which reads exactly as
「鼠标没有效果」. Now `MouseCaptureMode.takeoverHidden` exists under its own
name, is the default (capture on entry, one cursor on both sides, moves/
clicks/drags/scrolls follow while the pointer moves), the picker reads
接管隐藏鼠标／自动／点击后接管, and old stored values keep their behavior
("capture" → takeoverHidden). Swift 759/759. App-only: 「检查更新」 alone.
0.1.59 candidate (§352): three more clients join `agentspace integrate` —
ZCode (`~/.zcode/cli/config.json`, nested `mcp.servers`, strict schema),
Kimi Code (`~/.kimi-code/mcp.json`, claude-shaped) and Xiaomi MiMo
(`~/.config/mimocode/mimocode.jsonc`, OpenCode-shaped; `$schema` preserved) —
all three measured from their installed apps' real config files on this Mac,
not from docs. Same one command, same merge-only-one-key contract, same
`.agentspace.bak` backup; the GUI 「Install MCP Into…」 menu lists six targets.
Field report recorded: the owner's first `agentspace integrate codex` hit
`command not found` — the CLI is bundle-only and nothing links it onto PATH;
an alias is the documented answer, a typed helper op for a PATH install is
deliberately deferred. Merges into the §351 tree: Swift **759/759, 1 skipped**
at first measure; MCP and smoke numbers at the release row. App + bundled CLI
only: 「检查更新」 alone.
0.1.59 candidate (§353): the Desktop Viewer learns to sleep. A window left
open while an agent works for hours kept its stream, shared region and
whole-Retina-layout capture alive at the 5 FPS idle floor; now the window
puts its stream to sleep after the chosen interval of **personal** idleness —
5／15／30（默认）／60 分钟／从不, picked in the details popover — shows
「画面已休眠 · 点击唤醒」, and one click goes live again. The idle clock is
the person's hand (gesture, drag, forwarded key), deliberately never the
desktop's busyness; an asleep window consumes no keys (the RPC fallback
cannot type into an unseen session). `WindowSleepPolicy` (Core, 5 tests);
Swift **764/764, 1 skipped** on the tree carrying §351+§352+§353 together.
0.1.60 candidate (§354): first open shows the picture instead of
「正在抓取 Agent 的桌面…」forever. `.onAppear` raced the 3-second status
refresh — `retinaDisplay` was still nil, `startPreview`'s guard returned
silently, and nothing re-asked; ▶ worked because the snapshot had long
arrived. Now the display report's first arrival and the worker coming online
both re-ask (`autoStartIfNeeded`), a person's ⏸ outranks the auto-start, and
an asleep window is never auto-woken. Swift 764/764. App-only.
0.1.58 candidate (§350): the toolbar settings entry actually opens Settings.
0.1.56's gear ran the macOS-13-era `showSettingsWindow:` selector and this
OS's Settings scene no longer connects it — the owner pressed it and nothing
happened, and no gate could see that because the session check opened
Settings with ⌘, itself. Now macOS 14+ uses `SettingsLink` (the scene's
first-class entry), and the session harness presses the gear as its opener
with a FAIL on fallback: 14/14 on the 0.1.58 candidate, and the stale-dist
run correctly answered FAIL on 0.1.56's dead gear — the check detects the
defect the owner felt. Console twin keeps its 13-check set this round
(§325 row 885 precedent, recorded). App-only: 「检查更新」 alone.
0.1.57 candidate (§349): Fusion proxies stop paying hidden per-event costs.
Walking both input paths packet by packet showed the proxy's capture and
render pipeline is identical to the desktop viewer's (dedicated SCWindow
stream, shared-memory damage, Metal/CAMetalLayer); the lag lived in the
worker's fast channel, which activated + AX-raised the agent's window and ran
a full window-list enumeration for every forwarded hover and scroll packet —
the RPC path it mirrors has always skipped that for hover, with a written
isolation reason. Now: hover carries zero bookkeeping, window resolution is
cached 0.25 s (presses always resolve fresh and always raise), scroll
activation is throttled, non-key proxies adapt within 15 FPS instead of a
hard 5, the stream rate follows the button in both press models, and a
proxy's local layout no longer reopens its stream. **The worker changed:
「重新安装助手…」 is part of this update.** Swift 754/754, MCP 24/24, smoke,
updater 19/19, and 13/13 session-UI checks against the tree-built 0.1.57
candidate.
0.1.56 candidate (§348): the Desktop Viewer's window stops driving the
stream's size. Layout no longer re-derives the capture request from the
window's pixels (`captureFollowsLayout: false`), so dragging the window's
edge — or entering and leaving fullscreen — is answered by the Metal layer
scaling the picture and never by the ≥16 px close-and-reopen that produced the
black flash; the stream opens at the quality mode's size and keeps it for its
life, and the dead Zoom menu (it never scaled the picture, only the buffer) is
removed. The worker gains the border arrows: the system draws resize cursors
from a private representation so the public shape read returns an empty image,
and that empty read now falls back to `CursorEdgeClassifier` — the pointed
window's border geometry names the arrow (left/right, up/down, both
diagonals), published through the unchanged cursor channel. The main window's
toolbar gains a Settings… gear on the right — the settings window was only
reachable through the app menu, and a window the page does not contain is the
one §344-compatible toolbar addition. **The worker
changed: 「重新安装助手…」 is part of this update.** Swift 750 tests (seven new
classifier tests), MCP 24/24, smoke, updater 19/19, and 13/13 session-UI
checks against a tree-built candidate bundle in AgentUse.
0.1.52 candidate (§344): the main window stops repeating itself. The toolbar's
Authorize shield menu and Agent gear menu are gone — every item they offered
already existed on the page (the permissions card and the maintenance card) —
and Stop Agent, the one command without a card home, moved into Maintenance
with a tooltip saying the worker stops and the session stays signed in. The
page header is gone (the navigation title and sidebar row carry the name; the
state is now Overview's first field), the display card merged into Overview,
the overview card no longer prints the same three permission chips as the card
directly below, and the three refresh buttons on one screen collapsed to the
toolbar's single Refresh (`AppModel.refreshSelectedResources` deleted — both
removed buttons ran the same full reload). Toolbar after: Open Desktop,
Open Apps, Launch in Agent…, Apps, Refresh. Swift 727/727, MCP 24/24, smoke,
updater 19/19, and 13/13 management-UI checks in AgentUse's session against the
/tmp 0.1.52 candidate.
0.1.51 candidate (§343): the human lease gates exactly one packet kind — `.pointerMove` — and nothing renewed it while a captured surface was being driven, so captured travel was refused from the sixth second on while presses kept working: the field's 「接管了，但不跟随，点击仍有效」 reported twice. The tracker now asks for a renewal (drag rate, captured surfaces only) before forwarding travel, and a raw press claims as it goes down. Fusion's post-release hover and Auto's settle-then-hover are unchanged by construction. Swift 727/727 (five new tests, red/green on the lapse).
0.1.50 candidate (§342): the performance HUD toggle no longer re-renders the
viewer that hosts the live stream, and the remote surface re-asserts the
window's mouse-moved delivery on entry, press, layout and cursor-rect passes —
macOS gates only mouse-moved delivery on that flag while presses and tracking
enter/exit still arrive, which is the one mechanism matching the afternoon
report of 「接管了但不跟随，点击仍有效」. The morning whole-window click freeze
and the afternoon no-follow report were neither reproduced in-house; recovery
for both remains quit and reopen. Swift 722/722 (twice), MCP smoke, updater
19/19, and 13/13 management-UI checks in AgentUse's session after one degraded
first read (the §339 row 986 pattern). Live mouse feel remains for owner
acceptance.
0.1.49 (§341): Desktop Viewer now offers Auto, Capture and Click to
Capture in that order. Auto synchronizes hover after 200 ms without movement;
Capture continuously follows the host pointer; Click to Capture keeps the
existing behavior. Both Desktop and Fusion use the policy, and the old Off
stored preference resolves to Click to Capture. The main-run-loop debounce and
cancellation probe passed. Swift 722/722, MCP 24/24, updater 19/19, smoke
and all four local gate layers passed, including 13/13 management UI checks
in AgentUse. Live mouse feel remains for owner acceptance.
0.1.48 performance candidate (§339): the App now delays stale cursor
correction, follows the host display's pointer rate, switches Desktop and
Fusion capture among idle 5, active 30 and gesture 60 FPS, renders BGRA with
a direct Metal pipeline, and offers an optional measured latency HUD. Swift
719/719, MCP 24/24 plus smoke, updater 19/19, and an offscreen Metal pixel
probe pass. The first AgentUse AX reads returned only an `AXApplication` shell
for both 0.1.48 and the previously green 0.1.47 bundle, although a screenshot
showed the window; a later retry on the same candidate passed **13/13**. The
owner-console gate would close the owner's running App, so it was not used. No latency
or CPU target is claimed met by this candidate (§339 rows 982–986).
0.1.47 was pushed as `21daef5` and tagged, but its release workflow
`36319335076` was cancelled after more than an hour blocked inside
`notarytool submit --wait`. Apple reports the App ZIP submission
`a210eb3f-69d6-403d-b6b9-91b061e8eceb` Accepted; no DMG was submitted
and no 0.1.47 release was published. Do not reuse that tag. The 0.1.48
candidate contains the top-bar change as well as the performance work.
The next source release uses submit-then-poll instead of `notarytool --wait`
so the accepted submission id is available before stapling (§339 row 987).
0.1.47 candidate (§338): Desktop Viewer removes its two-row footer and puts
reconnect, preview, zoom, quality, frame rate, mouse capture, snapshot, details
and close in one compact top strip. Stream, desktop, status, refusal and saved
snapshot details live in the information popover. The viewport now receives
the reclaimed height, and the existing aspect-ratio window sizing uses that
measured viewport. The App-only candidate compiled and passed Swift 715/715,
MCP 24/24 plus smoke, updater 19/19, and 13/13 GUI checks in AgentUse's own
session using a temporary bundle; actual Desktop Viewer interaction remains
unmeasured (§338 rows 979–981).
`v0.1.46` points to `c1929e5` (CI run `35987554350`); its notarized DMG is
**6,358,314** bytes,
`sha256:e42eb983d0063a1c5e9570427aa303a1942b6a228fd785953a892f2000302ef5`;
`releases/latest` answers `v0.1.46` (§337 row 978).
0.1.46 (§337): the Desktop Viewer's stream is now **one logical 2× Retina main
desktop**. While a `.retinaDesktop` frame stream is open the worker makes the
session's real 2× display (1512×982 pt / 3024×1964 px) its main display and
mirrors its other displays onto it, so the Dock and menu bar — which render
only on the main display (row 966) — arrive with the flip; the saved
arrangement returns at the last close, through the client connection's end, or
from the marker file when a replacement worker starts after a kill. The
arrangement only is saved and restored: `CGDisplayCopyAllDisplayModes` is
unusable on this Mac (0 modes for the 2× panel even un-mirrored), no mode is
ever changed, and the main-display reassignment settles after the
configuration call returns (`waitForMain`). Input rides the same layout:
`.desktop` packets are absolute main-display points, so the coordinate bound
moves with the applied layout (measured: (1600,900) refused at 1512×982,
accepted at 1920×1080). A raw press that reached the session is now answered
only by an up even when capture state changes mid-press — the menu
opens-then-collapses double click — with `streamStarted`/`travelStreamed`
split so the fix does not reintroduce the synthetic release drag (§337 rows
970–977).
`v0.1.45` points to the tagged tree (CI run `35970051653`); its notarized DMG is
**6,339,830** bytes, `sha256:cf92df630f6db259491e4b28a6f166ad11697120e4e64743694e1cd008c4ee04`;
`releases/latest` answers `v0.1.45` (§336 row 969).
0.1.45 (§336 row 968): the worker update now terminates a leftover worker process
running outside launchd before the swap — such a process holds the runtime lock,
so the files swapped but the old binary kept serving. The hardening was measured
the same afternoon: an orphan from the day's own experiments survived an
install+start until it was terminated and launchd re-adopted the worker.
`v0.1.44` points to `f9aa34f`; its notarized DMG is **6,324,312** bytes,
`sha256:239b3c844479194182888d1c8ed151de7cf21a552a95e8d1f93445b14b5ee27f`.
GitHub Actions run `35967174749` passed validate, gate and sign/notarize/publish;
`releases/latest` answers `v0.1.44` with that digest (§336 row 967).

0.1.44 (§336 rows 965–966): Desktop Viewer input no longer pins a
`CGDirectDisplayID` — the id is volatile (22 → 58 measured in one afternoon),
and a viewer holding a stale id had every click refused, which the owner felt
as 「鼠标连点，无法正常操作」. Pointer packets now carry a role target
(`.retinaDisplay`, wire kind 3) that the Worker resolves per packet through the
same source status publishes; a stale frame-open id re-resolves the same way.
0.1.43 (§336 rows 961–964): Desktop Viewer requires a real 2× display and uses
AgentUse's 1512×982-point / 3024×1964-pixel screen (display 22) for capture,
input and cursor mapping. It does not move existing windows from the 1× main
screen or change the host's display layout. A raw mouse click no longer inserts
a zero-distance drag before the release; this was reproduced by a failing
gesture test after the owner saw close/minimise buttons highlight without
acting. The selected-display screenshot reply now reports that display's own
backing pixels and scale. An App/Worker version match is required.

0.1.42: the visible Desktop Viewer now refreshes that account's
lightweight status every three seconds, so a recovered background session can
accept clicks again. Successful fast-channel input clears an old refusal in
the UI. A zoomed capture request is capped at the actual source pixel size,
and the footer distinguishes display points from backing pixels (§335).
AgentUse's current main display is **1920×1080 points and pixels (1×)**; its
other, built-in display is **1512×982 points / 3024×1964 pixels (2×)**.
The viewer remains on the current main display; no fake Retina pixels or
system-wide virtual display are created.

0.1.41: a standalone Fusion proxy now begins at the remote App
window's size within the host screen's visible bounds. Dragging the local edge
requests a real resize of the App window in the agent session; the worker keeps
its current position, returns the size the App accepted, and capture targets
the host display's backing pixels (§333 rows 950–952). App launch and window
discovery no longer create proxies; the user selects a window and presses
「打开窗口」 (§333 row 953). The App and Worker both
need 0.1.41. Live drag acceptance against an installed 0.1.41 Worker remains
unmeasured; local source, MCP, updater and isolated session UI checks pass.

Desktop Viewer 0.1.41: the whole desktop fills its viewport by
constraining the viewer's resize ratio while accounting for its controls
(§334 rows 954–955). AgentUse's display exposes only 1920×1080; a tested
virtual display appeared in the owner's display list, so the user chose this
no-crop, no-bars path instead of changing the system display layout. Live
viewer resizing is still to be accepted on the installed bundle.

0.1.40 fixes desktop clicks lost against an older Worker and the new channel's
blocked writer. An installed App checks Worker versions on foreground refresh
and uses the existing typed helper path to update a mismatch once per observed
version; a debug/dist copy cannot replace an installed Worker. The old input
RPC remains usable during a mismatch. Local gates: Swift 703/703, MCP 24/24
and smoke, updater 19/19, and 13/13 GUI checks in AgentUse's separate session
(§332). Live click-through of the installed 0.1.40 viewer and automatic
privileged Worker replacement are still unmeasured; the release notes state
the required macOS administrator prompt.

The previous public release `0.1.39` was the first cut entirely by GitHub
Actions; its code was otherwise 0.1.38's (§331 rows 942–943). `0.1.37` was
never published.

## 0.1.38 — Desktop input is no longer a request/reply conversation (2026-09-23)

This round answers the report that the desktop still "feels remote" next to
RustDesk or Parallels. The root cause was measured rather than guessed, and it
was **not** the input transport — it was that the default preview rate was
**5 FPS** while the agent's cursor is painted *into* the captured picture, so the
remote pointer could never be newer than a frame (up to 200 ms), and no
optimisation of the input path could have fixed it.

What changed:

- **A persistent binary input channel.** `Runtime/<id>/input.sock`, one
  connection per account shared by the desktop viewer and every Fusion proxy,
  fixed binary records instead of JSON, and no reply awaited for travel. A
  scratch worker from this tree wrote **500** pointer packets down one socket at
  **p50 0.221 ms / p95 0.255 ms**, against p95 0.597 ms for the RPC path it
  replaces (§330 row 908). The safety model did not move: peer uid, token,
  account, protocol version, and the session verdict re-asked *per packet*.
- **Pointer capture.** Entering the agent's desktop hands the pointer over
  (default `Auto`); leaving returns it. Fusion proxies keep press-to-capture
  because a person's own windows surround them.
- **The local cursor hides through a cursor rect**, never `NSCursor.hide()`. The
  difference matters: a missed reset shows the ordinary cursor, where a missed
  unhide would leave someone with no pointer anywhere on their Mac.
- **The cursor left the video.** The worker publishes position and shape over the
  input channel (public AppKit only — no CGS private API), the viewer draws the
  sprite locally and optimistically, and the capture stops painting its own
  cursor only after the worker *measures* it can read one.
- **30 FPS by default, 60 while a gesture is live**, changed in place through a
  new `frame.setFPS` (`SCStream.updateConfiguration`) rather than by reopening
  the stream.
- **The window matcher §328 row 901 left open is fixed**: scoring instead of an
  exact title-and-frame rule, permissive for pointer input and strict for close,
  minimize and resize.
- **Two defects were found by running it, not by reading it**: answering every
  packet of a 500-move run filled the worker's socket buffer until its own write
  blocked and the connection died (now sampled, first and *changed* refusals
  always sent — row 910), and connections on a serial queue meant a second window
  connected and then never heard a packet (now one blocking read per connection —
  row 911).

Nothing in the frame engine, the shared-memory layout or the wire's existing
methods was rewritten, and `protocolVersion` is still 1: old clients keep
working, and a worker from before this round answers `frame.setFPS` with
`METHOD_NOT_FOUND`, which both senders treat as "keep the rate you opened at"
rather than as a failure.

**This release needs two presses, and the second one is where most of it lives.**
`frame.setFPS`, the input socket, the cursor provider and the relaxed window
matcher are all in the **worker**, so 「检查更新」 brings the viewer's half and
「重新安装助手…」 brings the half that actually moves anything. The release notes
say so in their first line (§330 row 933).

Two notes for whoever picks this up next, both learned the hard way this round:

- **Releases are cut by GitHub Actions as of this round** (`.github/workflows/release.yml`,
  the owner's decision after 0.1.38 — see §331). It calls this tree's own
  `scripts/release.sh` and `scripts/notarize.sh`, gates on layers 1–3, and
  asserts the update channel's digest itself. **Layer 4 cannot run there** (it
  needs a console session with an Accessibility grant), so a UI-affecting round
  still owes a local `scripts/check-all.sh`. The first dry run proved the whole
  job end to end on a `macos-26` runner — both submissions **Accepted** — and the
  runner label is `macos-26` rather than `macos-15` for a product reason:
  `doctor` fails its macOS-version check below 26. Release notes now live at
  `docs/releases/<tag>.md` and the workflow refuses to publish without them.
- **The Developer ID private key is not in the login keychain.** The first
  notarization attempt came back `Invalid` because only *Apple Development* and
  *Apple Distribution* identities were installed; `asc certificates create` for a
  new Developer ID is refused unless the caller is the Account Holder. The key
  that worked lives at `~/Desktop/clipnest-signing/DeveloperID.p12`
  (`Developer ID Application: Guofeng Liu (U8U443D7ZL)`, serial `1A2A4844076D68ED`)
  and was imported into a throwaway `/tmp` keychain for this build. **Import it
  into the login keychain before the next release**, or the same hour will be
  spent again (§330 row 928).
- **What this round did not verify, and it is the half a person can see:** no
  desktop picture was ever looked at with this build. Title-bar drag, the eight
  resize hotspots, Fusion end-to-end, worker-restart and fast-user-switch cursor
  recovery all need an attached account with a live worker and a background Aqua
  session; this machine has neither. The input numbers are socket-write costs,
  not pixel latency. Layer 4 did pass — 13/13 on the console, unlocked for the
  first time in this round — but it checks the *viewer's* controls, not the
  pointer.

Desktop Mode now sends pointer down, each drag position, and pointer up in order;
it no longer waits for mouse-up and replays the path. In the agent session, the old
atomic drag RPC took a median 689.5 ms; the new phase RPCs measured a median 4.44 ms,
and a System Settings window moved before pointer-up (§328 rows 898–899). These
are request-to-reply measurements, not pixel latency. Fusion now holds its
mouse-down coordinate frame for the gesture, but live window input remains open:
the existing strict AX match refused the tested windows, so no Fusion phase was
posted (§328 rows 900–901).

The app update replaces only `/Applications/AgentSpace.app`. At first the
installed Worker was 0.1.35; this follow-up installed 0.1.36 through the app
after the version mismatch was surfaced. The actual Worker now reports Ready,
accepts input, and resized a TextEdit window before mouse-up (§329). The final
release gate passed all four layers: Swift 628/628, MCP smoke, and 13/13 GUI
checks inside AgentUse's session without touching the owner's desktop. The MCP
smoke script manages only its test Worker and waits 30 seconds for readiness
(§328 rows 902–903).

`0.1.35` previously shipped the final rate-limited hover fix and measured Unix-socket
input p95 at 3.98 ms for move and 2.83 ms for click (§327).

`0.1.34` added a desktop-readiness gate and input-path logs and fixed the AX
scroll route inside a background session. Its Release asset is present on the
REST update channel and matches the local notarized DMG (§327 row 896).

The earlier `0.1.33` release
(`v0.1.33`, annotated at `4e7b1c1` — the commit whose tree the bundle was built from,
`git rev-list --count` there = 422 = the stamp inside it; the GitHub Release asset
reports `sha256:a7f870228dfb49503205f0536f1fb207716873544ca153eb1b1031175a16edbc` over
`5709522` bytes, byte-for-byte what `check-all.sh` gated, and `releases/latest` — the
product's own update channel — answered the new tag on three samples with that same
digest in its asset list, no `make_latest` write needed this time). It ships the
**Fusion app picker** (§325): until now Fusion could only mirror what was already
*running*, so 「单独融合 Safari / Terminal / VSCode」 began with "start it some other
way first". The toolbar's 「融合应用…」 lists what is installed in that session
(measured: **224** regular apps out of **372** bundles; the rest are
`/System/Library/CoreServices` daemons with no window to fuse), with a search field,
icons rendered by the worker, and a per-row action that launches the app or — when it
is already up — shows the windows it has.
**This release needs two presses, and the second one is what makes it work:**
「检查更新」 brings the picker's surface, but the question it asks
(`apps.available`) is answered by the **worker**, and the installed worker is
`0.1.27` — until 「重新安装助手…」 the picker reports
`METHOD_NOT_FOUND: unknown method 'apps.available'` (§325 row 882, §326 row 891).
`0.1.32`, published two hours earlier, carries **no product change** at all — four
version strings and nothing else — and exists only to ship §324's verification
instrument. This round also records the first release whose layer 4 ran to green
**without touching anybody's desktop**: 13/13 in the agent account's session while the
owner's own app stayed open, which is the state §310 row 779 and §313 row 792 had to
skip that layer to avoid (§326 row 888).
The release before that, `0.1.31`
(`v0.1.31`, annotated at `b06418e` — the commit whose tree the bundle was built from,
`git rev-list --count` there = 413 = the stamp inside it; the GitHub Release asset
reports `sha256:68351f1022e5c7e147fbaec216ca9dfeaf3c4af835b49c842cf2b1e1b56043db` over
`5590655` bytes, byte-for-byte what `check-all.sh` gated and what `curl -L` of the
download URL returned, and `releases/latest` — the product's own update channel —
answered the new tag on three samples with no write). It ships the Retina round
(§323): the desktop stream read a display's **point** size as its **pixel** size, so a
HiDPI agent desktop was captured at half resolution in each axis and the viewer scaled
it back up — measured in the agent session on its 2x display, `3024×1964` now against
`1512×982` before, and on text the native buffer is indistinguishable from an
independent `screencapture` (0.010 % of pixels) where the old size differed on 2.967 %,
with 260x as many glyph-edge pixels in the wrong place. 「原生」 now means the source's
own pixels rather than an enlargement of them — the viewer takes the smaller of its own
device pixels and the display's, which is 2280×1283 → **1920×1080** (−29 % of bytes) for
the window §320 row 837 measured — the pixel ceiling is derived from the frame budget
instead of chosen (`maximumPixels = 16,776,688`), and the two pickers that disagreed
about one preference are one control on one key whose stored width is translated once.
The cost is measured rather than guessed, and the release notes say so: native pixels on
a 2x desktop are **792 kB/s at p50 21.6 ms** against **132 kB/s at 10.9 ms** for the
point size.
**This release needs two presses, and the second one is the point of it.** 「检查更新」
brings the viewer's quality modes, the bounded request and the CLI's honest scroll line;
the sharpness itself is in the **worker**, so it arrives only after
「重新安装助手…」 — the installed pair is app `0.1.31` / worker `0.1.27`, and every
capture number in §323 was produced with a worker built from this tree. One behaviour
changes for an existing preference on purpose: a stored `previewMaxWidth` becomes a
mode (`0`→native, `≤1280`→performance, larger→balanced), so the `1280` stored on this
machine is now **Performance** and the sharpest setting has to be chosen. Also in
0.1.31, from the same gate: an anchored `scroll` that reached no scroll area used to
answer `performed: 1` while moving nothing (§315's wheel fallback cannot reach an app
in a background session), and the worker now reports which channel each action took so
it can no longer read as success.

The previous release, `0.1.30` (`cf7aa1b`, `git rev-list --count` 408, digest
`sha256:243f4fc86db0d6d3cdcf3899dc19213a56a3b0a6ffdaf6af0991b71f408637e2` over
`5556169` bytes; layer 4's first run reported *zero main windows* on that artifact and
thirteen of thirteen on the second, over the same bytes — the build was ruled out before
the instrument was, §322 row 848), ships the
answers to two reports about one desktop — 「无法点击，点击没有反应」 and
「窗口无法关闭」 — and they turned out to be the same defect twice: a safety check that
spent the only escape it existed to keep. `Operations.swift`'s "does this action need
a target?" test asked nothing except "is it a `sleep`?", so `move`, `click` and
`drag` were refused with `NO_INPUT_TARGET` in a session with no window open — and
clicking a Dock tile is *how* a window gets open there. Pointer input is now refused
only where it really is blind: the window server hit-tests a pointer against the point
it names, so a click with no window still has a target, while a key has none
(`InputAction.needsResponder`; §322 rows 841–842 — measured as a `click 1352 1033`
into a session with zero windows, which launched 系统设置 as pid 65062 with window 2184).
`window.activate` made `AXRaise`'s status code fatal, but System Settings advertises
`AXRaise` in its own action names and answers **-25205** when it is performed, while
`set AXMain`/`set AXFocused` answer 0 and produce the *identical* on-screen order to a
successful `AXRaise` — so a raise is now judged by what the app reports afterwards
(`kAXMainWindow`, `CFEqual`) rather than by the status of a call (row 844). And the
Fusion proxy's red button used to ask the agent's permission before it would let
*itself* close; because `generation` is a per-process counter
(`WindowCatalog.swift:16` — CGWindow 2204 was generation **12** on the long-running
worker and **1** on a fresh one), a proxy left open across a worker restart carried an
identity that could never be accepted *and* could never be dismissed, since "no longer
exists or its generation changed" is the same answer for both. The mirror always
closes now, and closing the agent's window is a labelled title-bar action,
「关闭 Agent 窗口」 (row 845). No new wire field, no new error case,
`protocolVersion` still 1, 585 unit tests green.
**This release needs two presses, not one:** the undismissable window is the app's
problem, so 「检查更新」 fixes that half; rows 841–844 are in the **worker**, so the
pointer and the raise reach a desktop only after 「重新安装助手…」. The installed worker
answers `0.1.27`, not the `0.1.26` this page kept saying — re-measured here with
`strings` rather than recalled, which narrows §320 row 837's gaps without closing them
(row 847).

The previous release, `0.1.29`, ships the answer to
「鼠标位置与实际点击位置不一致，应该是横向拉伸后导致的」, and the measurement says the
direction is not a stretch: ScreenCaptureKit
refuses to distort, so it had scaled a 1920×1080 desktop *into* a buffer shaped by
the **viewer's own window** (1280×543) and padded the other 314 columns with
transparent black — and the only size either end of a stream is told is the
buffer's. A click at the picture's own left edge therefore resolved **235.5 pt**
into the desktop: zero error at the centre, worst at either side, which is exactly
the shape of what was reported. `CaptureSizing` (Core) is now the single place that
reconciles a request with its subject — a two-dimensional request fits instead of
fills, a one-dimensional one still means what it said — and a buffer holds exactly
its subject (`shared/Core/Sources/AgentSpaceCore/CaptureSizing.swift`,
`native/AgentSpaceWorker/Sources/AgentSpaceWorker/CaptureEngine.swift:73-77`,
§320 rows 832–836). No wire field, no new error case, `protocolVersion` still 1:
`start()` already returned the resolved size and both ends read it, so old clients
keep working and nothing reconnects in a loop. Two consequences are visible on
purpose: a hand inside the bars of a differently-shaped window now does *nothing*
rather than clicking 236 pt away, and that geometry's `mappingBytes` drops
5,564,544 → 4,196,184 (**−24.6 %**) — black padding no longer costs memory or H.264
bits. **The change is in the worker, so installing 0.1.29 did not move the mouse;
「重新安装助手…」 does** — and §320 row 837's gap stayed open through it, because what
that press installs is 0.1.29's worker, not 0.1.30's (§322 row 847).
The same chain retired a release-script
fallback that had turned one failed Developer ID signature into a release bundle
with no identity, no timestamp and no hardened runtime while every local step said
`ok`; notarization is what caught it (`Invalid`, 12 issues across 4 Mach-Os), and a
red test suite that could not name its failing case can now (§321 rows 838–839).
The previous release, `0.1.28`, ships one change,
and the change is in the CLI that travels inside the bundle. `agentspace scroll
<account> DX DY` named **no point**, so it took the legacy wheel post and moved
exactly as far as doing nothing — while Core, the worker's parser,
`docs/protocol.md`, the viewer and the Fusion router had all carried an anchor for
four releases; the CLI was the one producer hand-building its own dictionary. The
verb now reads `scroll <account> DX DY [X Y]` and encodes through Core's
`InputAction.wireValue`. Measured on one desktop, one box, one worker (pid 96035)
against a **0 px** idle floor: the installed `0.1.26` CLI's
`scroll 0 -5 450 300` answers `{"performed":1}` and moves **0 px**, this one moves
**106,510 px**; an anchor outside any scrollable area (`1500,900`) still moves 0,
which is what makes the number mean *this point scrolled*; and a half anchor
(`0 -5 450`) is refused where it used to answer success — the silent degradation
is how a dead verb stayed shipped for a whole release (`§319 rows 821–823`). The
same pass fixed two gate defects it tripped over: `swift build --product A
--product B` answers 0 having built **one** of them, and a notarization poll that
could not read a status waited forever on the empty string (`§319 rows 827–828`).
What `0.1.28` does **not** close, said plainly: `agentspace input --file` and
`agentspace_input` still accept a point-less scroll, because that is what the v1
wire says and tightening `InputAction.parse` would change a contract every
existing client walks (`§319 row 825`); and `@agentspace/mcp` is not on npm at all,
so the MCP half of this reaches only someone sitting in this checkout
(`§319 row 826`). The previous release, `0.1.27`,
shipped one small change with a loud symptom: updating the worker swapped the
privileged helper by unregistering it and registering again fifteen milliseconds
later, which launchd refuses for a couple of seconds while it finishes taking the
daemon down — so **the first press always failed with `HELPER_UNAVAILABLE` and the
second always worked**. `44dd9d3` had already measured that race (error 1 at
+13 ms, 0 at 2.7 s) and bought off the wait at one of the two swap sites, the
「重新安装助手…」 button; the worker-update site is now on the same
`AppModel.registerDaemon(attempts:)` path, with two source-invariant tests so a
third bare `.register()` cannot appear quietly (§317 rows 813–814). A human's
「取消」 (`-128`) is still never retried. The previous release, `0.1.26`,
shipped three things: the
viewer's hover, drag and scroll now share one Core gesture state machine, first
release to contain it (§314 rows 794–799); wheel scrolling in the worker drives
the Accessibility scroll bar, because a synthetic wheel event enters the
session's stream and is never dispatched to an app (§315 rows 800–804); and the
viewer's default capture width is the source's own pixel size instead of a 1600
resample of a 1920 desktop (§315 row 805). The scroll half of that is now
**measured working on the binaries a user actually gets** — after the owner
updated and pressed 「重新安装助手…」, a scroll naming a point moved a document
149,740 px against a 36–38 px idle floor (§317 row 811, retiring §316 row 808).
`0.1.26`'s remaining scroll gap — a call that names no point
(`§317 row 812`) — is what `0.1.28` above closes; `0.1.26` and `0.1.27` are still
current in every other respect.
The previous release, `0.1.25`, ships one change: the viewer was
destroying and rebuilding its hardware H.264 decoder on every keyframe, twice a
second per stream, and it now rebuilds only when the parameter sets differ
(§313 rows 788–790). The previous release, `0.1.24`, exists
because `0.1.23`'s live view was **black**: the flip §310 row 764 asked for composed its
matrix in the wrong order and drew the desktop *below* the drawable, so the
window showed nothing while every counter the frame engine publishes reported a
healthy stream (§311 rows 774–776). `0.1.23` had been published **with the
physical frame gates still open**, on the owner's instruction, and its notes said
so in their own section rather than implying a desktop that had been looked at.
The previous release, `0.1.22`, fixed the shared-memory name and left
the picture broken one step later: fixing the name only moved the error to
`shared frame notice does not match its mapping` (§309 row 749).
Two causes, both recorded in §309: a shared frame buffer has two sizes — the
logical layout both ends must agree on, and Darwin's page-rounded `st_size` the
kernel reports for the same object — and v0.1.22's viewer laid the region out
from the second one; separately, the worker could allocate a new buffer under a
live connection that never re-sends its descriptor, so the viewer kept reading
the old one. Now one `SharedFrameGeometry` computes every offset at both ends,
`mappedCapacity` is only a read bound, and one `frame.sock` connection carries one
immutable mapping — a resize ends the connection and the reconnect gets a new
descriptor. Neither cause is a Screen Recording, Accessibility, session, socket
permission or Metal problem, and the wire did not move (32-byte notice, 52-byte
header, `protocolVersion 1`).
**Both fixes are in the worker as well as the app**, and publishing never replaces
that worker by itself — the owner's 「重新安装助手…」 did at 18:30 on 2026-09-21,
which left the installed worker at `0.1.23` while `/Applications` held `0.1.24`.
That one-version gap cost nothing measured here: the two tags differ in the worker
by a version string and nothing else (§312 row 783), so §27's "same newest build"
pair was in place in substance. The pair is now matched for real: the owner updated
the App and pressed the button again at 15:20 on 2026-09-22, so `/Applications` is
`0.1.26 / build 383` and the active worker stamps `0.1.26` (§317 row 811).
`0.1.27` and `0.1.28` are published and **not** installed on this machine:
`/Applications/AgentSpace.app` still reports `0.1.26 / build 383` and its bundled
`Contents/Helpers/agentspace` stamps `0.1.26`, re-read here rather than recalled.
**That sentence is now out of date, and §322's re-read replaces it:** on 2026-09-23 the
installed app is `0.1.27` and the active worker is `0.1.27` (pid 26074), so the update
and 「重新安装助手…」 have both been pressed since; `0.1.28`, `0.1.29` and `0.1.30` are
the releases sitting ahead of it.
Neither release needs 「重新安装助手…」. `0.1.27`'s change is in the App, so
pressing the update is what makes the *next* helper swap a one-press one;
`0.1.28`'s is in the CLI, and that CLI ships **inside** the app bundle, so
「检查更新」 alone replaces the `scroll` verb that was answering 0 px. It also
needs nothing from the worker, and that is checkable rather than assumed: the
installed `0.1.26` worker's own parser already reads `x`/`y` off the wire
(`git show v0.1.26:shared/Core/Sources/AgentSpaceCore/InputActions.swift:175-178`),
which is *how* row 823 could hold the worker fixed at pid 96035 and move only the
CLI.
What that console lock cost was *screenshots*: on a locked console
`screencapture` refuses, System Events vends no windows, and
`scripts/check-all.sh` stops at its own fourth layer (rows 779, 783). The two
instruments that never needed it have now both run — `scripts/frame-benchmark.sh`
(§313 row 789) and the 60-minute `scripts/frame-soak.sh` (§313 row 791) — and
Gates B, F, G, H and I are the ones still open.

The layout fix then reached real pixels — a 0.1.23 app over the *old* 0.1.22
worker drew the AgentUse desktop with no mapping error, because root cause 1 lived
in Core and so in the app (§310 row 763). Having a picture to look at turned up
four more findings, all in §310: the Metal path had been drawing the desktop
**upside down** since the renderer was introduced, and the earlier rows that
recorded a desktop appearing were looking at it (row 764); a stream that switched
to H.264 stopped counting its own capture, so `captureFPS` read 0 on the path the
benchmark measures (row 765); a frame stream outlived its viewer and kept its
shared region mapped — `openStreams: 4` and 30 MB held for one window (row 766);
and the per-connection log line the gates read printed its numbers as `<private>`
(row 767). All three code fixes are in this tree with 545 unit/integration tests
green (row 770); `0.1.23` build 365 is notarized, stapled and installed in
`/Applications` (row 771). The physical gates are still pending, now for a second
reason — the owner's console is locked, so there is nothing to screenshot and the
accessibility tree vends no windows at all, which is why `scripts/check-all.sh`
stops at its own fourth layer (rows 769, 771).

That build then showed the owner a **black** window, and §311 is that story. The
vertical flip row 764 called for was right and its arithmetic was wrong:
`scale(1,-1).translatedBy(0,h)` prepends the translation, so it maps
`y → -(y+h)` and moves a 1280×720 frame to `y ∈ [-1440,-720]` — outside a drawable
that spans `[0,720]`, where `CIContext.render` draws nothing. The written matrix
and the intended one are compared by extent in a scratch program (row 774), so the
claim does not rest on the screenshot. What makes it a lesson rather than a typo is
that no instrument in the frame engine could have caught it: the worker published,
the client received and acknowledged, and `rendered` climbed — because `.uploaded`
means "the command buffer was committed", and on the H.264 path it is asserted
outright with the present result discarded (row 775). Gate A now passes on real
pixels: the fixed build over the same worker measures mean `0.1188` against the
installed `0.0355`, draws the menu bar at the top and the Dock at the bottom, and
changes when the agent's pointer moves (row 776). Resizing keeps real pixels at
every width (row 777) — but what that row read as row 766's leak surviving was a
close-then-reopen with a short overlap, not an orphan: its own stream IDs were both
fresh at every step, which is only possible if the previous pair was released, and
the release is the code path (`FrameServer.swift:106`). §312 row 782 retires that
conclusion and puts Gate E back to "not recorded", and row 781 retires the
`0.1.22`-worker labelling that made it sound unfixable.
The automated half of §26 is green for `0.1.24` (row 778) and `check-all` passes
three of four layers, the fourth having passed standalone on this same tree
twenty minutes before the console locked itself again (row 779). It is green for
`0.1.25` too (row 792), with that fourth layer **deferred rather than refused**:
`gui-verify.sh` opens by `pkill`ing every AgentSpace process this uid owns, which
at release time would have taken the owner's Desktop window — and the instance the
60-minute soak was measuring — down with it.

§313 is two findings from the same hour, and the difference between them is the
method. A report that the shipped viewer **froze** — its copy of the desktop stuck
at 08:28 while the header still read 就绪 — turned out to be a capture of a window
the WindowServer had stopped drawing: `-l` on an occluded window returns its last
cached image, the same window id hashed identically 15 seconds apart, the pixels at
that window's own bounds were the owner's browser, and the cached frame showed the
live-preview switch **off** next to a rendered desktop, which `DesktopViewerView`
cannot produce in a single render (row 787). No renderer code was changed on the
strength of it, and row 775's hole stays open rather than closed. The other finding
needed no screen at all: the log shows the viewer destroying and recreating its
hardware H.264 decoder **every 2.000 s per stream** — 750 such lines in 10 minutes —
because `decode` rebuilt the session for any packet carrying parameter sets, while
the worker attaches SPS/PPS to every keyframe by design with
`MaxKeyFrameInterval = fps * 2` (row 788). The fix rebuilds only when the sets
differ, and it was measured with the same instrument that found it: the two shipped
source files compiled into a headless tool that feeds the real encoder's packets to
the real decoder, where eight keyframes built eight hardware decoders before the
change and two after — the second one because the capture geometry moved (row 790). `scripts/frame-benchmark.sh` did run against the live
pair: 14.4 fps over 2 streams, capture→publish p50 13.8 ms / p95 27.9 ms, worker
2.4% of a core, 10 of 11 verdicts holding — the failure being
`app_and_worker_same_release`, which row 783 already shows is a label and not a
behaviour (row 789). The 60-minute soak then held the same two streams open in all
357 samples: 43,474 frames published at 12.09 fps, worker 2.1% of a core,
`appFDs 105 → 105`, app and worker RSS both *shrinking* by 3.6 MB and 5.8 MB, and
`mappingBytesTotal` flat at 9,668,992 bytes — the number row 766's leak would have
moved (row 791). Reading the log for that same hour puts the decoder defect on the
same scale: **2,011** hardware decompression sessions created and invalidated by the
running app in 60 minutes, ~39 a minute while the desktop changed and 1–8 once the
owner left it still. Which is also why row 791 calls that hour a baseline: it
measures the *unfixed* client. `0.1.25` is notarized, stapled, Gatekeeper-clean, its
dist app's CDHash identical to the DMG's inner copy, and layers 1–3 of `check-all`
pass on it — but it was never launched, and `gui-verify` was not run, because its
first act is to `pkill` every AgentSpace process this uid owns, which would have
killed both the owner's window and the soak's subject while `HIDIdleTime` read
0.044 s. Deferred, not passed (row 792). `0.1.25` was then published against
exactly that evidence, no more (row 793): the tag sits on the commit whose tree
the bundle was built from, and the release's stored `assets[].digest` — the value
the in-app updater compares a download against — equals the hash of the gated DMG.

## Product in one sentence

AgentSpace connects an AI agent to an existing standard macOS account and its
independent Aqua desktop. It never creates or deletes a macOS user.

The object chain is:

```text
Existing macOS account → attached AgentAccount → Aqua session → worker → desktop/runtime
```

AgentSpace is not a VM and never falls back to controlling the human user's
session.

## V3 implementation state

Phase 1 (attach existing account) is implemented in this tree:

- `AccountDiscovery` enumerates local passwd records and offers only standard
  users with uid >= 500, a `/Users/...` home, no admin-group membership, and
  excludes the current user and already attached usernames.
- `AccountAttachService` validates, prepares workspace/runtime, installs the
  root-owned worker, attempts to start it when an Aqua session exists, and
  saves the existing account as an `AgentAccount`. If macOS has not created the
  account's home directory yet, attach succeeds in `needsLogin` and the GUI's
  **Finish setup** action retries installation after the first GUI login.
- Attach rollback removes a created worktree, installed worker and root-owned
  runtime when a later step fails.
- Detach stops/removes the worker, removes its exact runtime through a typed
  helper operation, removes an AgentSpace-created worktree, and removes only
  the registry record. It never logs out, deletes, or edits the macOS user or
  its home.
- GUI account creation/deletion controls are now account selection,
  **Connect Account**, and **Disconnect Account**.
- The New Agent picker always exposes **Refresh accounts**, so an account added
  or removed in Users & Groups can be discovered without closing the wizard.
- The connected account intentionally receives only the background worker, not
  a second AgentSpace app. Its Accessibility and Screen Recording grants are
  given in that account's own System Settings after the worker is installed;
  the agent card now has buttons that open each privacy pane in that account's
  session, so the main account never opens the wrong System Settings window.
- That card, and the authorization guide it opens, also keep a **permanent
  Screen Sharing entry** (§385). It used to be drawn only while the worker was
  offline or the desktop locked, so it hid itself exactly when signing in had
  worked — and watching that session is how a pane gets approved at all while
  the grant governing the built-in viewer is still missing. The guide hosts the
  sign-in flow inline rather than as a second sheet, because the temporary
  Screen Sharing path lives only while the view that opened it is on screen.
  Three grants are still three toggles in three panes; what changed is that
  they happen in one visit with no user switching.
- Desktop Viewer has an explicit **Close** action (and ⌘W/ Escape cancellation)
  even when the worker is offline or a permission is missing.
- CLI primary verbs are `attach` and `detach`; legacy `create`/`delete`
  spellings remain aliases for compatibility but use V3 semantics.
- Legacy helper wire cases `createUser` and `deleteUser` still decode at
  protocol version 1, but validation and dispatch always refuse them. Their
  `sysadminctl`/directory-service mutation implementations are gone.

The runtime layout is now:

```text
/Library/Application Support/AgentSpace/
  Worker/versions/<version>/agentspace-worker   root:wheel 0755
  Worker/active/agentspace-worker               root:wheel 0755
  Runtime/<account-id>/                         0700 + inheritable ACL
  Spaces/index.json
  Logs/
  Worktrees/
```

Each account runtime grants full inherited access only to the controller user
and attached user. The worker verifies owner, mode and both ACL entries before
binding its socket. The V2 registry under `/Users/Shared/.AgentSpace` is read as
an upgrade source when the V3 registry does not yet exist; all later saves go to
the V3 root.

## Existing product capabilities retained

- Unix-socket JSON RPC with session-token authentication.
- Fail-closed session ownership checks; input is refused on the physical
  console and never redirected to the human session.
- ScreenCaptureKit desktop and window capture streamed over the binary frame
  engine (shared-memory damage plus adaptive H.264). The live view has no
  screenshot fallback: if the stream is gone the view says so instead of
  quietly showing an old picture. `screenshot` stays a separate one-shot
  capability for agents and for the manual snapshot button.
  Keyboard/mouse input, application control and guarded command execution.
- CLI and MCP account/status/desktop/app/exec surfaces. Old wire method names,
  `agentspace_*` MCP tools, registry keys and deep-link compatibility remain.
- English and Simplified Chinese localization with automated key parity.
- Signed, notarized and stapled release pipeline.
- Three reported permissions: Accessibility and Screen Recording gate the
  desktop, optional Full Disk Access gates this account's own protected folders.
  Each is detectable without prompting, has its own in-app authorization button,
  and is reported by GUI, `agentspace status` and `agentspace doctor`.

## Online update

Settings' last tab, *Update* (`SoftwareUpdateView`), over
`apps/AgentSpace/Services/SoftwareUpdate.swift` and two new SwiftPM products:
`AgentSpaceUpdaterSupport` (every decision, as testable functions) and
`agentspace-updater` (the only step that cannot run inside the app being
replaced). `docs/UPDATE_CHANNEL.md` states the whole contract; validation §302
records what was measured.

The shape a reviewer needs:

- Release metadata comes from GitHub only — the version, the archive URL, and
  GitHub's own `sha256:` digest for the asset.
- Nine checks run before anything is replaced, ending at the designated
  requirement (so a release cannot silently cost the user their TCC grants) and
  `spctl`. A failure at any of them leaves the running app untouched.
- Only `/Applications/AgentSpace.app` may self-replace. A copy running from
  `dist/` or a translocated path says so and stops.
- The updater cannot be handed a bundle that is not AgentSpace: after the swap
  it re-reads what landed and puts the backup back if it is not the app.
- An update changes the bundle, never the root helper or the installed worker.
  Those move only when the user presses 「重新安装助手…」.
- `scripts/updater-e2e.sh` gates the install step offline; a test instance
  launched with `AGENTSPACE_ROOT` set makes no network call at all.

## Still missing

V3 does not make the later roadmap appear by renaming Phase 1:

1. **Agent runtime manager / profiles** — compose startup apps, workspace and a
   command such as Claude Code into one Start action. The low-level launch and
   exec RPCs already exist.
2. **Binary frame-engine real-machine acceptance** — Desktop and Fusion now
   share one persistent, authenticated `frame.sock` client. Local display and
   window capture use ScreenCaptureKit; sparse damage travels through a
   two-slot anonymous shared-memory region with exact-sequence ACKs, while
   sustained high damage may switch to low-latency H.264. The hot path no
   longer polls JPEG/base64 over JSON or writes frames to disk. Resize and zoom
   reopen a debounced stream at the requested pixel size, and a Metal renderer
   keeps one texture with an in-memory BGRA fallback. §305's frame-engine round
   closed the failure and measurement halves of that sentence: a capture that
   stops by itself now ends the connection instead of freezing the last frame,
   an idle stream is distinguished from a lost one by a 2-second heartbeat with
   an 8-second stale deadline, the H.264 encoder is created only when a frame
   actually needs it, a viewer that stops reading is dropped after a one-second
   send deadline rather than blocking the worker, and `frame.stats` reports
   measured counts, rates and percentiles for each open stream.
   `scripts/frame-benchmark.sh` and `scripts/frame-soak.sh` turn that into
   numbers. What is still owed is the physical half — the measurement below, on
   a machine whose app *and* installed worker both speak for this build; code
   and unit evidence are recorded in §304 and §306.
   **That machine exists and then moved twice more**: §307 row 728 had this Mac on
   app 0.1.21 + worker 0.1.21 with `preview AgentUse --stats` answering real
   fields; §308 row 747 had app 0.1.22 over a 0.1.21 worker, which reproduces the
   shm-name failure on screen. The owner's 「重新安装助手…」 then put a **0.1.22
   worker** under the app, and the Desktop's line changed to
   `shared frame notice does not match its mapping` — §309 row 749, and §309's
   whole subject. So the benchmark's blocker is no longer "the worker cannot name
   its buffer"; it is "the two ends must read one buffer the same way", which is
   what 0.1.23 changes. §13's static numbers, §27's old-vs-new table and the
   soak's drift numbers come after an app *and* worker at 0.1.23, and §309 row 762
   is where they get recorded rather than promised.
   **A capture-buffer shape defect was found and fixed here (§320 rows 832–837).**
   The viewer asks for a box shaped like *its window*, ScreenCaptureKit scales the
   picture into that box without distorting it and pads the rest with transparent
   black, and the only size either end is told is the buffer's — so the picture
   arrived floating between 157-pixel pillars and every click the viewer resolved
   was off by up to **236 points of a 1920-wide desktop**, zero at the centre and
   worst at the sides. `CaptureSizing` (Core) now reconciles request with subject
   once, where both are known, and the fix is wire-free because `start()` already
   reports the resolved size. Measured live on the shipped worker before the change
   (`mappingBytes 5,564,544` = 1280×543 for a 1920×1080 display) and measured again
   with a scratch ScreenCaptureKit probe in the agent session, which returns 314
   fully-black columns for the box the shipped sizing asks for and **0** for the
   fitted one. Still owed on a real machine, for the same reason §315 row 804 and
   §316 row 808 are: this is the worker, and the installed worker is `0.1.26`, so
   the end-to-end click needs 「重新安装助手…」 before it can be called verified.
   `0.1.29` is published and its bundled worker carries the fix (`nm` shows
   `CaptureSizing.resolved` in the shipped Mach-O, §321 row 839), so the two-press
   path — update the app, then reinstall the helper — is the whole of what is left.
   On the fixed worker, at the window size §320 measured, the expected readings are
   `mappingBytes 4,196,184`, zero fully-black columns, and a click at the picture's
   left edge opening the **Apple** menu.
   **One of those expectations moved with §323**, and the movement is the point:
   with the viewer's request now bounded by the source's own pixels, a 1280-wide
   window over this 1920×1080 desktop no longer asks for anything the desktop does
   not have, so the buffer is the fitted box *or* the desktop, whichever is smaller,
   and `mappingBytes` is at most `16,593,024` (1920×1080) rather than an enlargement
   of it. The shape of the check is unchanged — zero pillars, and a click at the
   picture's left edge opening the Apple menu — and rows 849–855 have already
   produced the corresponding numbers on this machine with a worker built from the
   tree, which is what makes the press the only thing left rather than the only
   evidence.
3. **Real-machine acceptance** — install the new worker into the already
   connected standard account,
   enter its Aqua session, grant Accessibility and Screen Recording, prove the
   worker online, and complete the Desktop and Fusion TextEdit gates while the
   main desktop is unaffected. Two Fusion checks are owed by validation §296:
   input against two overlapping windows of one app, and a text selection or
   slider driven through a proxy. Six more are owed by §298, all of them the
   physical half of a claim its code half already passed:
   - **A — Desktop isolation:** the agent's desktop opens and operates while the
     human's own windows never move.
   - **B — single-window Fusion:** one proxy shows exactly one agent window,
     never the whole display.
   - **C — two windows of one app:** two proxies drive their own windows, so
     input cannot land on a sibling.
   - **D — drag and scroll:** a TextEdit selection plus a trackpad scroll in the
     same run (rows 629–630).
   - **E — worker restart:** proxies rebuild, and a human-held button keeps
     automation at `INPUT_BUSY_BY_HUMAN` for the whole press (row 624).
   - **F — fast user switch:** the moment the agent's session is the console,
     capture and input fail closed instead of following the person.
4. **Wheel scrolling inside an agent session** — §314 row 798 found scroll dead;
   §315 found why, and the reason is not in this product's event code. A
   listen-only `CGEventTap` inside the agent session reads every posted scroll
   event back with its fields intact — `.line`, `.pixel`, `IsContinuous`, a
   `Began → Changed → Ended` phase chain — so the events *do* enter that
   session's stream, while the system cursor is verified at the same point by
   `CGWarpMouseCursorPosition` and eight shapes still move zero pixels against a
   `cmd+Down` control of 59,576. The window server accepts them and never
   dispatches them to an app. The channel that does work is Accessibility: the
   scroll area reports `AXSize` 656×390 over `AXContentSize` 656×5200, and
   writing its `AXVerticalScrollBar` value moved that document **35,908 pixels**
   where every event shape moved none. `InputSynthesizer`'s `.scroll` now drives
   the scroll bar first when the caller supplied a point, with the step derived
   from those two attributes (`ScrollMechanics`, 6 tests) rather than a guessed
   pixel count, and keeps the wheel post for a session that is the console.
   **The shipped path now works, measured through the product's own binaries**:
   after the owner updated the App and pressed 「重新安装助手…」, the active worker
   stamps `0.1.26`, and a scroll that names a point moved the document
   **149,740 px** where the idle floor is 36–38 px (`§317 row 811`, which retires
   row 808's PENDING). **One of the two things owed is now paid**: a scroll call
   that named no point used to be uncovered entirely, because `agentspace scroll
   <space> DX DY` put only `dx`/`dy` on the wire and so still took the legacy
   wheel post — measured on those same shipped binaries at **38 px**, i.e. the
   floor (`§317 row 812`). `0.1.28` gives the verb an anchor
   (`scroll <account> DX DY [X Y]`) and routes the CLI through Core's
   `InputAction.wireValue` instead of a hand-built dictionary; on the same
   desktop with the same worker (pid 96035) the installed CLI's
   `scroll 0 -5 450 300` moves **0 px** and this one moves **106,510 px** against
   a **0 px** idle floor, an anchor at `1500,900` — outside any scrollable area —
   still moves 0, and a half anchor is refused where it used to answer
   `performed: 1` (`§319 rows 821–823`). What is *still* owed here: a delta
   counted in *lines* against a fraction of a *document* is an approximation —
   the feel needs a human hand on a trackpad, not another frame diff — and
   `agentspace input --file` still accepts a point-less scroll because that is
   what the v1 wire says (`§319 row 825`). The same session's report that the
   reinstall needed two presses is `§317 row 813`: the worker-update swap site
   registered a daemon fifteen milliseconds after taking it away, which is the
   race `44dd9d3` measured and paid for at only one of its two call sites.
   `0.1.27` routes both through `AppModel.registerDaemon(attempts:)` and pins it
   with two source-invariant tests (`§317 row 814`); no third bare `.register()`
   can appear quietly. What is *not* claimed is a live one-press swap on this
   machine — the helper is already current there, so proving it means waiting for
   the next real swap rather than spending a second admin prompt on the owner's
   screen.
5. **Multi-account soak** — two attached accounts working concurrently while
   the human continues normal work.
6. **Fusion V2 surfaces** — transient windows and restricted transfer-directory
   drag and drop remain intentionally deferred. Explicit clipboard bridging is
   **no longer deferred**: since 0.1.96 ⌘V and ⌘C carry the person's text and
   files into an agent's desktop and back, on demand — see
   「The clipboard bridge」 below.

## V4 Fusion implementation state

The first Fusion vertical slice is now implemented in this tree:

- `preview.frame` re-checks the live session on every pull and tears capture
  down on console, indeterminate or no-WindowServer transitions.
- `RemoteWindow` uses `pid + windowID + generation`; `window.list` exposes only
  visible layer-0 regular-app windows discovered through public APIs.
- `window.stream.*` remains available for compatibility, while the GUI captures
  one desktop-independent `SCWindow` through the binary frame engine at the
  panel's pixel size. `window.input` accepts
  window-relative fractions and maps them against the worker's current global
  window frame, after raising *that* window so input cannot land on a sibling.
- **Open Apps** creates one native proxy `NSWindow` per remote window. Proxy
  position and size remain local; minimizing stops capture, restoring restarts
  it, and closing maps to a unique AX window or refuses an ambiguous match. A
  proxy whose stream stops answering — most often a restarted worker — rebuilds
  itself instead of freezing on the last frame.
- **Fuse App…** is the other direction: a picker over what is **installed** in
  that session, with a search field, icons and one button per row
  (`FusionAppPickerView`, `apps.available`, `ApplicationCatalog` in Core, §325).
  Before it, Fusion could only mirror what was already running — the product's
  own 「单独融合 Safari / Terminal / VSCode」 began with "start it some other way
  first". The list is the *regular* apps (measured: 224 of 372; the rest are
  `/System/Library/CoreServices` daemons with no window to fuse), a row already
  running offers 「显示窗口」 rather than a second copy, and 最近使用 is five
  entries per Space in `UserDefaults`. 收藏 is not implemented, and the picker
  has no gate check yet — adding a 14th check to layer 4 means both instruments
  (§324), and the console one needs a console session to develop (§325 row 885).
- Pressing and travelling in a proxy is one `drag` action; pressing and releasing
  in place is a click. Direct proxy interaction owns a renewable five-second
  human input lease, but only deliberate interaction claims it — a cursor
  crossing the window does not pause the agent. Normal automation input returns
  `INPUT_BUSY_BY_HUMAN` during that interval. The lease is now taken when the
  button goes *down*, through the additive `window.human.claim`, and renewed
  while it is held; the passing cursor sends no request at all, and a hover that
  does arrive is forwarded only inside someone's live lease and without
  activating or raising anything (§298 rows 620–624).
- A gesture's button, click count and modifiers ride the same vocabulary
  `agentspace input` uses: the fraction→point mapping moved into Core as
  `RemoteWindowInput` and delegates to `InputAction.parse`, which also caught
  that a proxy drag was about to be rejected for naming its press `x` instead of
  `fromX` (§298 row 628). Trackpad deltas are accumulated into whole lines
  instead of rounding to zero, and the proxy's scroll now carries them at all.
- Pointer travel is state, not a gesture: `PointerTravelCoalescer` keeps one
  request in flight and only the newest position behind it, drained by the frame
  timer, so a wave across a proxy cannot queue a hundred stale positions ahead
  of the click that ends it.
- An abandoned stream stops itself. `PreviewController` arms a real idle ticker
  when the source starts and reaps the stream on its own queue — no second pull
  required, one stop per stream, no residue after a failed start (§298 rows
  618–619).
- The window-list poll is a link with states (`connected`, `reconnecting`,
  `suspended`, `console`, `permissionRequired`) and a 1→2→5 s ladder in
  `FusionLinkPolicy`. `SESSION_IS_CONSOLE` and `NO_WINDOW_SERVER` are reported
  as what they are and are never a reconnect storm; a refused poll suspends
  every live proxy instead of leaving each one pulling, and `FusionSession`
  stopped discarding its failures.
- A window that is not moving costs one short line: `window.stream.frame` takes
  an optional `seenSequence` and answers `unchanged` + `sequence` when the
  capture has not advanced, while the pull itself still renews the idle clock.
- Settings now separates Accounts, Permissions, Performance and Advanced.
- The fixed `FrameHeader`, `frame.open|close|configure|requestFull|stats`
  additions, authenticated binary socket, SCM_RIGHTS mapping handoff, anonymous
  two-slot shared memory, exact ACK back-pressure, dirty-region coalescing,
  adaptive H.264 path and reconnect generation checks are implemented and
  tested. Production peer authorization fails closed when the root-authored
  controller identity is absent. The physical cross-session and fast-user-
  switch acceptance remains pending until the new worker is installed (§304).

The code gates can verify protocol, lifecycle and mapping. The defining
TextEdit cross-session acceptance still requires the attached account's real
Aqua session and TCC grants, and must not be represented as passed until that
manual run is recorded in `docs/validation.md`.

## The clipboard bridge — ⌘V and ⌘C across the two desktops

The owner asked for 「要支持复制粘贴进子窗口，文字和文件都要支持」. It is
implemented: ⌘V in a Desktop Viewer or Fusion window carries the person's plain
text **and files** into the agent's desktop, and ⌘C carries what the agent copied
back out onto the person's board. The two facts that decided the shape are macOS
facts, not taste — the person's `NSPasteboard.general` and the agent's are two
different boards (measured, §397 row 1322), and the agent account cannot read the
person's home at all.

**It is on demand, never a mirror.** The person's board is read once, at the
instant they press ⌘V, and written only after a ⌘C for which the agent's board
actually changed — an unchanged board leaves their clipboard alone. Nothing polls
and nothing buffers.

**Files cross by value, not by path.** A file cannot be handed over as a path the
agent account cannot open, so the bytes are staged in
`<runtime>/clipboard/{inbox,pasted,outbox}/` — the account's own runtime directory,
which already carries the two-user inherited ACL for sockets, tokens and
screenshots (`RuntimePaths.applyACL`). `inbox/` is the bytes for one request and
is spent once carried; `pasted/` is what the agent's board points at, so a paste
ten minutes later still finds the file; `outbox/` is the worker's copy of agent
files, which the GUI copies out again into the app's own
`~/Library/Caches/com.agentspace.AgentSpace/Clipboard/` so the person's paste
survives the agent's next copy. The limits are 1 MiB of text (the same number
`clipboard.read`/`clipboard.write` enforce), 32 items and 128 MiB per transfer,
with a folder counting as one item and travelling whole; a side keeps 8 batches or
512 MiB, whichever comes first, and a batch nobody has touched for seven days is
swept. The newest batch is never removed, because it is the one a paste is about
to use.

**What is not carried.** Images and rich text. The keystroke still reaches the
agent, so the agent's own clipboard answers exactly as it did before this feature
existed, and the person is told once — as information, not as an error, because a
paste that worked must not be shown in a failure's colour. The same rule covers a
text selection over 1 MiB, more than 32 items, and an out-of-date Worker: every
path sends the keystroke. The one bug this feature must not introduce is a ⌘V that
silently does nothing.

**Two new additive methods.** `clipboard.push` and `clipboard.pull` are wire
additions at `protocolVersion = 1` — no rename, no protocol bump, and
`docs/protocol.md` documents the params, results and limits. `status` gains a
`clipboard` block whose constants let a client decide before offering the bridge;
a pre-0.1.96 worker simply has no such key, and absent ≠ false. On such a worker
both methods answer `METHOD_NOT_FOUND`, which `WorkerCompatibility.postV1Methods`
maps to the existing typed 「reinstall the worker」 recovery, and the GUI then
forwards ⌘V untouched — the pre-feature behaviour, not an error. The refused
attempt is remembered per account (`ClipboardBridgeClient.isUnsupported`) so the
cost is one round trip and one informational line per account, never per window and
never per keystroke.

**Not exposed to agents.** There is no MCP tool for this, and that is a boundary
rather than an omission: the bridge fires on a human keystroke in a window, and a
person's clipboard is not an agent's to read on request. `clipboard_read`/
`clipboard_write` remain the agent-side, text-only, agent-account API they were in
0.1.82 (see [`MCP_SYSTEM_FEATURES.md`](MCP_SYSTEM_FEATURES.md)), and `key cmd+v`
pastes what the agent put on its own board.

The account page gained one row for it — 「Clipboard paste」, reading
「text and files」 / 「text only」 / 「not supported by this Worker」 / 「unknown
(Worker not running)」 — because "the feature is broken" and "the Worker is old"
must be distinguishable without pressing the key first. A sleeping account reads
「unknown」 rather than 「not supported」: nobody was asked, so it is not a no. The
row was also added to layer 4's handle list (`agentClipboardBridgeValue`), so the
gate can see it.

Two sequencing facts are properties of the feature rather than of either window, so
they live in one place (`ClipboardBridgeHost`), shared by the Desktop Viewer and
every Fusion proxy: a ⌘V pushes *before* the keystroke is forwarded, because the
agent's paste reads its own board at the instant the key lands; and a ⌘C forwards
the keystroke first and then pulls, where the worker waits for `changeCount` to
move. The first ⌘C of an account reads that count once beforehand — one round trip,
on the person's own keystroke and not on window open — so a copy can be judged a
change against a number rather than a guess. The count itself is kept per account
and not per window, because the board it describes belongs to the account: a second
window's copy must not look like a fresh change to the first.

Where the evidence stands is §397: the transfer was measured on the wire in both
directions against a real worker in a real agent session, and the composite gesture
(a real ⌘V in a real window) is the owner's to accept, as with every input path.

## Measuring the frame engine

`scripts/frame-benchmark.sh` samples a live stream for a window (default 60 s):
CPU and resident size of both processes, descriptor counts, every `frame.stats`
field, and the byte totals of the directories a frame path could plausibly write
into. `scripts/frame-soak.sh` is the same sampler at hour scale, with drift
verdicts. Both write JSON under `artifacts/` and end in one verdict per property
— §13's quiet desktop, the lazy encoder, back-pressure, the shared-memory budget,
whether the CPU copy is the hotspot.

They need a real stream: no app running, no frame stream open, or a worker too
old to answer `frame.stats` each exits 3 with the reason, because "not measured"
must not be readable as "passed". `--mode static` is §13's claim as a gate, and
`--seconds`/`--minutes` are the short runs that check the arithmetic without
spending an hour.

## Required verification

Use the repository gates, not a remembered test count:

```bash
env PATH=/usr/bin:/bin:/usr/sbin:/sbin swift test
(cd packages/agentspace-mcp && npm test)
scripts/mcp-smoke.sh
scripts/updater-e2e.sh
scripts/check-all.sh
scripts/session-gui-verify.sh   # layer 4's checks, in the agent session (no screen, no consent)
```

For official `dist/`, always run `scripts/release.sh` and then
`scripts/notarize.sh`; `check-all.sh` intentionally rejects an unstapled app.

`scripts/gui-verify.sh` refuses to run when the console is not presenting
windows — locked screen, fast-user-switched away, or session state it cannot
read — because all of its checks read an accessibility tree that a locked
session leaves empty. That refusal is validation §297: it is an environment
verdict, not a build verdict, and it is a different result from failing every
check. It exits **3** for it (1 is now *only* "the checks ran and failed"), so
the two are distinguishable by a caller, not just by a reader.

It refuses for a second reason now, and that one is about the person at the
machine: with any AgentSpace copy running in this session it stops *before*
touching anything, prints what it would have done (close every copy this uid
owns, then drive its own in front of whoever is there for one to two minutes),
and names the override — `AGENTSPACE_GUI_VERIFY_ALLOW_CLOSE=1`. The refusal is
§323 row 863, and its cause was measured rather than imagined: during 0.1.31's
release this gate ran six times in one afternoon while the owner was working,
closing their window each time, and they asked for that to stop. A machine with
no AgentSpace running needs no override, so a release on a quiet machine is
unaffected; on a busy one the gate now costs a sentence instead of somebody's
session.

**The durable fix is no longer owed: layer 4 now has a second instrument, and it
cannot reach the owner's session at all** (§324). `scripts/session-gui-verify.sh`
runs the same checks, in the same order and under the same names, inside an
**agent account's own session** — it hands `tests/SessionUI`'s
`agentspace-gui-check` to that session through the worker's shipped `exec`, and
the app under test opens on that account's desktop. Nothing appears on the
human's screen, no copy of theirs is closed, and their processes cannot be
signalled by it: it runs as the agent user, whose `pkill` of the owner's pid
answers `Operation not permitted` (row 868). Measured on this machine against
the stapled 0.1.31 bundle: 13 passed, 0 failed, three times, ~35–42 s, with the
owner's app the same pid and the same start time before and after. The console
gate's premise is enforced rather than assumed — the checker refuses (exit 3,
launching nothing) if it is ever started in the console session, and it refuses
when the agent session is on the console, where its windows would be somebody's
screen.

`scripts/check-all.sh` catches the console gate's 3 and runs the session gate
instead, printing `gui-verify verified nothing (exit 3, above) — running its
session-side twin` first: a release no longer stops because somebody is at the
Mac, and the transcript always says which instrument produced the layer-4
verdict. That **retires the "deferred rather than refused" releases** — §310 row
779 and §313 row 792 skipped this layer precisely because the owner's window and
a running soak had to be left alone. What it needs is an attached account with a
live worker; with neither it refuses with a sentence rather than pretending to
have checked anything.

The unlocked run is established: 8/8, with the wizard reaching `step 2`, on the
published 0.1.18 bundle (§301 row 654). Getting there exposed three defects
in the gate itself. It addressed the app by *process name*, so an installed copy
in `/Applications` let it score 0.1.12 while claiming to test the build under
test, and it resolved controls against `window 1`, whose order the window server
chooses (§299 rows 639-640). And its EXIT hand-back relaunched the owner's own
copy with `open`, which passes the caller's environment — so their window read
the gate's throwaway registry and reported their attached Agent as deleted
(§300 row 646, which overturns §48 row 150). Every `open` in the script now runs
with `AGENTSPACE_ROOT` and `AGENTSPACE_GUI_APP` removed, and the hand-back is
followed by a sweep that names any surviving copy still carrying them.

A fourth defect class showed up while 0.1.21 was being gated: two runs of
`scripts/gui-verify.sh` on the *same notarized bytes* failed two *different*
checks. Both were single looks taken right after an asynchronous re-layout (the
Settings window building its tabs, the wizard re-flowing its footer once an
account is chosen), and the same artifact answered correctly the next time it
was asked. The rule that came out of it: **a `gui-verify` failure that moves on
a re-run was the verifier, not the build** — so those lookups now poll for the
control and still assert the exact value (§307 rows 721-722).

One reading still disagrees: the gate has settled at two windows on some runs
while ten cold launches measured outside it gave one window every time (§299 row
642). §300 row 651 names the candidate mechanisms — a second copy of the shared
bundle id on the desktop, and `keystroke` being focus-targeted — without yet
reproducing them; the check prints its sample trace rather than a bare number.
The same class produced a second reading while §302 was checked: a *temporary*
bundle in `/tmp` that shares the installed copy's bundle id settled at **zero**
main windows on two runs, while `dist/AgentSpace.app` on the identical script
gave one. Only the Settings-window checks were scored there, so the update-pane
result stands and the four main-window checks in that run are unproven rather
than failed (§302 rows 663-664).

The gate now also asserts the two product behaviours §300 fixed: the empty
dashboard names the registry file it read when `AGENTSPACE_ROOT` is set, and the
New Agent wizard waits for Directory Service instead of claiming no standard
users exist. Both shipped in 0.1.18 (§301); they are not in 0.1.17 or earlier.

§302 adds five checks for the update pane: the tab is reachable, the check
control is present and enabled, and the control that could replace the running
app is **not on screen at all** until a release has been verified. They pass
against a bundle built from this tree and fail against 0.1.18's `dist/`, which
is the correct verdict for an artifact that has no such tab — so `check-all.sh`
now assumes `dist/` was built from the tree it is gating, which is what
`scripts/release.sh` produces.

A fifth defect class closed §300 row 651's open question. While 0.1.27 was being
gated, layer 4 failed four in-gate runs on the *same notarized bytes* that passed
13/13 standalone: twice `no name field` in the wizard, twice eight Settings
controls reporting empty. Both phases opened their window by *typing* a shortcut (`⌘N`,
`⌘,`), and a keystroke is delivered to whatever the console session last focused —
on a shared machine that is WeChat or Chrome, not the pid the script holds. The
Settings opener was worse than merely mis-targeted: it was a one-shot heredoc with
`>/dev/null 2>&1`, so the error that said the app never fronted was discarded and
nine absent controls got reported as nine empty attributes. Both now *ask* the menu
bar — walk the app's `menu bar items` and click the item whose
`AXMenuItemCmdChar` is `n` (or `,`) — which is localization-proof too, since this
machine's UI is Chinese and a menu title would not match. Each phase prints which
channel it used (`settings opener: clicked, windows=2`, `wizard: step 2`) instead
of a bare failure. The lesson generalizes past this script: when a layer-4 verdict
moves between runs, suspect a focus or timing assumption in the verifier before
suspecting the build, and never let a diagnostic channel discard its own error
(§318 rows 816–818, `df6b193` touches `scripts/gui-verify.sh` only).

## Compatibility rules

- Registry top-level key remains `"spaces"`; existing records decode without
  migration. New `homeDirectory` and `runtimeRoot` are optional.
- Protocol version remains 1 for compatible additions. Wire methods are not
  renamed.
- Pre-V2 CLI verbs and every `agentspace_*` MCP tool remain available.
- `agentspace://agent/<uuid>` is generated; the legacy `space` host resolves.
- English source text is the localization key and every key exists in both
  localization tables.

## Safety rules that must not regress

- No user creation or deletion. No `sysadminctl` mutation path.
- No fallback into the current user's desktop.
- No metric reads a macOS-protected folder: the disk walk skips
  `FilePrivacy.protectedSubpaths` unless Full Disk Access is granted, so a
  number never costs the user a privacy dialog in an unattended session.
- No generic shell or arbitrary-path privileged helper operation.
- Helper paths are derived from validated account IDs and fixed roots.
- Runtime access is verified before the worker binds.
- Work only in this checkout on `master`; do not create another worktree.

## Important paths

- Core: `shared/Core/Sources/AgentSpaceCore`
- GUI: `apps/AgentSpace`
- Worker: `native/AgentSpaceWorker`
- Privileged helper: `native/AgentSpacePrivilegedHelper`
- CLI: `native/AgentSpaceCLI`
- MCP: `packages/agentspace-mcp`
- Security model: `docs/security.md`
- Wire protocol: `docs/protocol.md`
- Update channel: `docs/UPDATE_CHANNEL.md`
- Validation evidence: `docs/validation.md`
