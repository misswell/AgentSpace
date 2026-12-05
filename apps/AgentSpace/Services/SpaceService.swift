import AppKit
import Foundation
import AgentSpaceCore

/// Everything the GUI knows about one Space right now.
///
/// Kept separate from `AgentSpace` (the persisted record) because the record is
/// what the registry stores and this is what the worker last said. Conflating
/// them is how a GUI ends up showing a stale `ready` for a Space whose worker
/// died ten minutes ago.
struct SpaceSnapshot: Identifiable, Equatable {
    var space: AgentAccount
    var workerOnline: Bool = false
    var workerPID: Int?
    /// Which backend answered. `nil` means a Worker from before the mode field
    /// existed, and must retain the old GUI-only interpretation.
    var backend: WorkerMode?
    var sessionVerdict: String?
    var desktopReady: Bool?
    var desktopLocked = false
    /// The worker's own reasons the desktop is not drivable (`locked`, `dock`,
    /// `display`, …). `display` is the one the viewer acts on: a session with no
    /// display has nothing to show and nothing to capture (§416).
    var desktopGaps: [String] = []
    var hasDisplay: Bool { !desktopGaps.contains("display") }
    var acceptsInput: Bool = false
    var screenRecording: Bool = false
    var accessibility: Bool = false
    /// Full Disk Access, as the worker reports it. Optional because a worker from
    /// before this grant was tracked answers without the field, and "the old
    /// worker never looked" must not render as "denied".
    var fileAccess: Bool? = nil
    /// Can this worker move the person's clipboard into the agent's, files
    /// included? Optional for the same reason as `fileAccess`, and here the
    /// distinction carries the whole feature: a viewer built for bridging must
    /// forward ⌘V untouched against a worker that answers without this, because
    /// asking it for `clipboard.push` would only produce `METHOD_NOT_FOUND`
    /// after the person had already pressed the key. Absent means "cannot", and
    /// the paste degrades to the agent's own clipboard instead of an error.
    var clipboardBridge: Bool? = nil
    /// Files as well as text, when the worker says so. Older bridges (none ship
    /// yet, but the field is the contract) would refuse a folder copy.
    var clipboardFiles: Bool? = nil
    var display: DisplayGeometry?
    /// The real 2× (or sharper) display available to the Desktop Viewer.
    var retinaDisplay: ViewerDisplay?
    var resources: ResourceUsage?
    /// Set when the last refresh failed, so the detail view can explain why
    /// rather than just looking empty.
    var problem: AgentSpaceError?
    /// The privileged helper's answer to "does this account have a desktop
    /// session", filled in on the offline path only. `nil` when it could not
    /// answer, and then the process lookup in `effectiveState` stands (§411).
    var graphicalSession: Bool? = nil
    var lastRefreshed: Date?

    var id: UUID { space.id }

    var displayState: SpaceState { desktopLocked ? .needsLogin : effectiveState }
    var statusDisplayName: String {
        if backend == .headless {
            return NSLocalizedString("Headless running", comment: "")
        }
        return desktopLocked ? NSLocalizedString("Locked", comment: "") : effectiveState.displayName
    }

    /// The state to *show*, which is not always the state that was stored. A
    /// Space recorded as ready whose worker is gone is offline, and saying so is
    /// the difference between "nothing is happening" and "nothing can happen".
    ///
    /// The derivation itself lives in `SpaceState.effective` so the GUI, the CLI
    /// and the tests cannot disagree. The session lookup runs only on the
    /// offline path — the one case where it changes the answer — so a healthy
    /// refresh pays for none of it (§53: idle ≈ 0% CPU).
    ///
    /// The helper is asked first because a logout leaves every cheaper signal
    /// wrong: measured 2026-12-04 (§411), an account whose logout `loginwindow`
    /// had completed still owned 25 system daemons eleven minutes later, so
    /// "this uid owns a process" went on reading Sleeping. When the helper
    /// cannot answer, the process lookup is kept rather than guessed at.
    var effectiveState: SpaceState {
        SpaceState.effective(
            stored: space.state,
            workerOnline: workerOnline,
            sessionVerdict: sessionVerdict,
            permissionProblem: backend == .headless ? nil : problem?.code,
            hasGraphicalSession: workerOnline
                ? nil
                : graphicalSession ?? SystemSessions.hasLiveProcesses(uid: space.uid),
            backend: backend)
    }

    var sessionPhase: AgentSessionPhase {
        AgentSessionState.phase(
            workerOnline: workerOnline,
            backend: backend,
            sessionVerdict: sessionVerdict,
            desktopReady: desktopReady,
            desktopLocked: desktopLocked,
            graphicalSession: graphicalSession,
            hasProblem: problem != nil && problem?.code != .workerOffline)
    }

    var isRefusalExpected: Bool {
        effectiveState == .console || effectiveState == .needsPermission || effectiveState == .offline
    }
}

extension SpaceSnapshot {
    /// Keep the existing-desktop check available on both permission surfaces.
    /// Never offer to control the physical console.
    var offersSignInDoor: Bool { effectiveState != .console }

    /// Offline or locked, signing in is the action that unblocks everything the
    /// card offers, so the door is that card's prominent button. Otherwise it is
    /// a way to keep eyes on the other session while approving.
    var signInDoorIsUrgent: Bool {
        (backend == .headless && graphicalSession != true)
            || !workerOnline
            || desktopLocked
    }
}

/// The GUI's bridge to the core, and the only place the app touches the worker.
///
/// Two rules are visible in this file on purpose:
///
/// 1. Every call goes through `WorkerClient` — the same transport the CLI and the
///    MCP server use (plan §49). There is no GUI-only path to the worker, so the
///    GUI cannot acquire behaviour the other front ends lack.
/// 2. Nothing here retries, substitutes or invents a result. A failure comes back
///    as a failure and is displayed with its `fix` text.
final class SpaceService {
    /// Where the registry, runtime and worktrees live. Exposed so the create and
    /// delete flows use the same resolved root as everything else, rather than a
    /// second lookup that could disagree.
    let root: String?
    private let queue = DispatchQueue(label: BundleIdentifiers.app + ".service", qos: .userInitiated)

    init(root: String? = AgentSpaceEnvironment.rootOverride) {
        self.root = root
    }

    func loadRegistry() -> SpaceRegistry {
        SpaceRegistry.load(root: root)
    }

    func save(_ registry: SpaceRegistry) throws {
        try registry.save(root: root)
    }

    func paths(for space: AgentAccount) -> RuntimePaths {
        AgentSpaceEnvironment.paths(for: space)
    }

    /// Full status for one Space: worker liveness, session verdict, permissions,
    /// geometry and (on request) resources.
    /// Measure just the Space's home directory, on request.
    ///
    /// Separate from `snapshot` because it walks every file in the home and can
    /// take hundreds of milliseconds — the ordinary 2–5 s status poll must not pay
    /// for it (§53). The disk figure is the only thing this returns.
    func measureDisk(for space: AgentAccount, timeout: Double = 30) -> Result<ResourceUsage, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        guard connection.paths.socketPathFits else {
            return .failure(AgentSpaceError(
                code: .internalError,
                message: "the runtime path for '\(space.name)' is \(connection.paths.socketPath.utf8.count) bytes, over the \(RuntimePaths.maxSocketPathBytes)-byte unix socket limit"))
        }
        let response: RPCResponse
        do {
            response = try connection.client.call(
                method: Method.status,
                params: .object(["resources": .string("disk")]),
                token: connection.token)
        } catch {
            return .failure(AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)",
                recoverable: true))
        }
        if let error = response.error { return .failure(error) }
        guard let resources = response.result?["resources"] else {
            return .success(ResourceUsage())
        }
        // Absent means the worker predates the field (§407): the card then
        // shows only the RSS figure rather than a made-up zero.
        return .success(Self.usage(from: resources))
    }

    /// Decode the worker's `resources` object into the model.
    ///
    /// Field-by-field locals rather than one big initializer expression: the
    /// expression form outgrew the type checker's budget once the footprint
    /// field arrived (§407). Semantics carried over unchanged — `diskBytes`
    /// absent or null means not measured, and `memoryFootprintBytes` absent
    /// means the worker predates the field, both of which must decode as
    /// "did not look" rather than zero.
    private static func usage(from resources: JSONValue) -> ResourceUsage {
        let cpu = resources["cpuPercent"]?.doubleValue ?? 0
        let memory = resources["memoryBytes"]?.intValue ?? 0
        let processes = resources["processCount"]?.intValue ?? 0
        let footprint = resources["memoryFootprintBytes"]?.intValue
        let disk = resources["diskBytes"]?.intValue
        let truncated = resources["diskTruncated"]?.boolValue ?? false
        let excludesProtected = resources["diskExcludesProtected"]?.boolValue ?? false
        return ResourceUsage(
            cpuPercent: cpu,
            memoryBytes: UInt64(memory),
            processCount: processes,
            diskBytes: UInt64(disk ?? 0),
            diskMeasured: disk != nil,
            diskTruncated: truncated,
            diskExcludesProtected: excludesProtected,
            memoryFootprintBytes: footprint.flatMap { $0 >= 0 ? UInt64($0) : nil })
    }

    func snapshot(for space: AgentAccount, includeResources: Bool = false, timeout: Double = 4) -> SpaceSnapshot {
        var snapshot = SpaceSnapshot(space: space)
        let connection = SpaceConnection(space: space)
        guard connection.paths.socketPathFits else {
            snapshot.problem = AgentSpaceError(
                code: .internalError,
                message: "the runtime path for '\(space.name)' is \(connection.paths.socketPath.utf8.count) bytes, over the \(RuntimePaths.maxSocketPathBytes)-byte unix socket limit")
            return snapshot
        }

        let params: JSONValue = includeResources
            // "full" is CPU, memory and process count. Disk is a separate request
            // ("disk") because it walks the whole home; see `measureDisk`.
            ? .object(["resources": .string("full")])
            : .object([:])

        let response: RPCResponse
        do {
            response = try connection.client.call(method: Method.status, params: params, token: connection.token)
        } catch {
            snapshot.problem = AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)")
            // `reload()` builds snapshots on the main actor and deliberately asks
            // the helper nothing — an uninstalled one would cost a connection
            // wait on every window open. The status loop asks from its own task a
            // tick later; this snapshot keeps the process lookup's answer.
            if !Thread.isMainThread {
                snapshot.graphicalSession = Self.desktopSession(of: space)
            }
            return snapshot
        }

        if let error = response.error {
            snapshot.problem = error
            // A refusal still means the worker is alive and talking, which is
            // worth recording: the Space is not offline, it is declining.
            snapshot.workerOnline = error.code != .workerOffline
            return snapshot
        }
        if let result = response.result {
            snapshot.workerOnline = true
            snapshot.workerPID = result["workerPid"]?.intValue
            snapshot.backend = result["backend"]?.stringValue.flatMap(WorkerMode.init(rawValue:))
            snapshot.sessionVerdict = result["session"]?["verdict"]?.stringValue
            snapshot.desktopReady = result["desktop"]?["ready"]?.boolValue
            snapshot.desktopGaps = result["desktop"]?["missing"]?.arrayValue?.compactMap(\.stringValue) ?? []
            snapshot.desktopLocked = snapshot.desktopGaps.contains("locked")
            snapshot.acceptsInput = result["acceptsInput"]?.boolValue ?? false
            snapshot.screenRecording = result["screenRecording"]?.boolValue ?? false
            snapshot.accessibility = result["accessibility"]?.boolValue ?? false
            snapshot.fileAccess = result["fileAccess"]?.boolValue
            snapshot.clipboardBridge = result["clipboard"]?["bridge"]?.boolValue
            snapshot.clipboardFiles = result["clipboard"]?["files"]?.boolValue
            if snapshot.backend != .headless, let display = result["display"] {
                snapshot.display = DisplayGeometry(
                    width: display["width"]?.intValue ?? 0,
                    height: display["height"]?.intValue ?? 0,
                    pixelWidth: display["pixelWidth"]?.intValue ?? 0,
                    pixelHeight: display["pixelHeight"]?.intValue ?? 0,
                    scale: display["scale"]?.intValue ?? 1)
            }
            if snapshot.backend != .headless, let retina = result["retinaDisplay"],
               let id = retina["id"]?.intValue, id >= 0, id <= Int(UInt32.max),
               let originX = retina["originX"]?.doubleValue,
               let originY = retina["originY"]?.doubleValue,
               originX.isFinite, originY.isFinite {
                let viewerDisplay = ViewerDisplay(
                    id: UInt32(id), originX: originX, originY: originY,
                    geometry: DisplayGeometry(
                        width: retina["width"]?.intValue ?? 0,
                        height: retina["height"]?.intValue ?? 0,
                        pixelWidth: retina["pixelWidth"]?.intValue ?? 0,
                        pixelHeight: retina["pixelHeight"]?.intValue ?? 0,
                        scale: retina["scale"]?.intValue ?? 1))
                if viewerDisplay.isRetina,
                   viewerDisplay.geometry.width > 0, viewerDisplay.geometry.height > 0 {
                    snapshot.retinaDisplay = viewerDisplay
                }
            }
            if let resources = result["resources"] {
                snapshot.resources = Self.usage(from: resources)
            }
            snapshot.lastRefreshed = Date()
            // A GUI login can finish while the system-domain headless Worker
            // already owns the socket. Ask the helper so the account page can
            // offer the existing Aqua session and swap through the normal typed
            // start path instead of asking the person to sign in again.
            if snapshot.backend == .headless, !Thread.isMainThread {
                snapshot.graphicalSession = Self.desktopSession(of: space)
            }
        }
        return snapshot
    }

    /// The helper's answers, kept briefly so an idle app does not run a
    /// `launchctl print` on every tick.
    private static let desktopSessionAnswers = DesktopSessionAnswers()

    /// Whether the privileged helper says `space` has a desktop session — the
    /// one answer that survives a logout (`LaunchdDomain`), asked at most once
    /// per `DesktopSessionAnswers.lifetime` per account, because each answer is
    /// a `launchctl print` in the root helper and the status loop ticks every
    /// three seconds.
    ///
    /// `nil` means the helper could not answer: absent, stale, or refused by
    /// launchd in a way that is not a statement about the account. The caller
    /// then keeps the process lookup's answer instead of this one.
    static func desktopSession(of space: AgentAccount) -> Bool? {
        desktopSessionAnswers.answer(for: space.id) {
            let request = HelperRequest(operation: .sessionInfo, spaceID: space.id,
                username: space.username, mainUser: NSUserName(),
                runtimeRoot: space.runtimeRoot ?? RuntimePaths.root, uid: space.uid)
            switch AccountLogin.probe(try? HelperClient.call(request, timeout: 5), for: space) {
            case .graphicalSession: return true
            case .noSession: return false
            case .unusable: return nil
            }
        }
    }

    /// A screenshot of the Space's own desktop.
    ///
    /// Returns the worker's typed error untouched on failure. In particular this
    /// never falls back to capturing *this* session's screen, which would hand the
    /// user a picture of their own desktop and call it the agent's.
    // MARK: - Stop worker

    /// **Stop Agent** — stop the worker, keep the GUI session. The worker
    /// exits 0, and the LaunchAgent's `KeepAlive.SuccessfulExit = false` means
    /// launchd leaves a clean exit stopped: this is a real stop, not a
    /// crash-restart loop. The session (WindowServer, frames) stays up, so the
    /// next start is instant.
    func stopWorker(for space: AgentAccount) -> Result<Bool, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: Method.shutdown,
                params: .obj(["reason": .string("stop-agent")]),
                token: connection.token,
                timeout: 5)
            if let error = response.error { return .failure(error) }
            return .success(true)
        } catch {
            // A worker that is already gone is not a failed stop.
            return .success(true)
        }
    }

    // MARK: - Legacy live preview compatibility (§52)

    /// Kept for pre-frame-engine clients. Current Desktop/Fusion UI uses
    /// `frame.open` + frame.sock and never calls this JPEG/Base64 path.
    func previewStart(for space: AgentAccount, maxFPS: Int = 5) -> Result<Int, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: Method.previewStart, params: .obj(["maxFPS": .int(maxFPS)]), token: connection.token)
            if let error = response.error { return .failure(error) }
            return .success(response.result?["fps"]?.intValue ?? maxFPS)
        } catch {
            return .failure(AgentSpaceError(code: .workerOffline, message: "\(error)"))
        }
    }

    /// Pull the newest frame as an image, ready for the viewer.
    func previewFrame(for space: AgentAccount) -> Result<NSImage, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: Method.previewFrame, params: .obj([:]), token: connection.token)
            if let error = response.error { return .failure(error) }
            guard let base64 = response.result?["inline"]?.stringValue,
                  let data = Data(base64Encoded: base64),
                  let image = NSImage(data: data) else {
                return .failure(AgentSpaceError(
                    code: .internalError,
                    message: "the worker answered a preview request with no decodable frame"))
            }
            return .success(image)
        } catch {
            return .failure(AgentSpaceError(code: .workerOffline, message: "\(error)"))
        }
    }

    /// Close the stream. Safe to call when it never started: the worker's stop
    /// is idempotent by contract.
    func previewStop(for space: AgentAccount) -> Result<Bool, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: Method.previewStop, params: .obj([:]), token: connection.token)
            if let error = response.error { return .failure(error) }
            return .success(true)
        } catch {
            return .failure(AgentSpaceError(code: .workerOffline, message: "\(error)"))
        }
    }

    // MARK: - Fusion windows

    func windows(for space: AgentAccount) -> Result<[RemoteWindow], AgentSpaceError> {
        switch fusionCall(space: space, method: Method.windowList, params: .obj([:])) {
        case .failure(let error): return .failure(error)
        case .success(let value):
            do {
                return .success(try (value.arrayValue ?? []).map(RemoteWindow.init(jsonValue:)))
            } catch let error as AgentSpaceError {
                return .failure(error)
            } catch {
                return .failure(AgentSpaceError(code: .internalError, message: "could not decode the remote window list: \(error)"))
            }
        }
    }

    func windowStreamStart(
        for space: AgentAccount, window: RemoteWindow, maxFPS: Int = 15
    ) -> Result<Int, AgentSpaceError> {
        var params = identityParams(window)
        params["maxFPS"] = .int(maxFPS)
        switch fusionCall(space: space, method: Method.windowStreamStart, params: .object(params)) {
        case .failure(let error): return .failure(error)
        case .success(let value): return .success(value["fps"]?.intValue ?? maxFPS)
        }
    }

    /// Pull the newest frame of a proxy's stream.
    ///
    /// `seenSequence` names the frame the proxy already drew. When the worker
    /// answers that nothing newer has been captured, `image` comes back nil and
    /// the caller keeps showing what it has — which is the same picture, minus a
    /// JPEG encode, a base64 round trip and an image decode per idle frame.
    func windowFrame(
        for space: AgentAccount, window: RemoteWindow, seenSequence: Int
    ) -> Result<FusionFrame, AgentSpaceError> {
        var params = identityParams(window)
        if seenSequence > 0 { params["seenSequence"] = .int(seenSequence) }
        switch fusionCall(
            space: space, method: Method.windowStreamFrame, params: .object(params)) {
        case .failure(let error): return .failure(error)
        case .success(let value):
            let sequence = value["sequence"]?.intValue ?? 0
            if value["unchanged"]?.boolValue == true {
                return .success(FusionFrame(image: nil, sequence: sequence))
            }
            guard let encoded = value["inline"]?.stringValue,
                  let data = Data(base64Encoded: encoded),
                  let image = NSImage(data: data) else {
                return .failure(AgentSpaceError(code: .internalError, message: "the worker returned no decodable Fusion frame"))
            }
            return .success(FusionFrame(image: image, sequence: sequence))
        }
    }

    func windowStreamStop(for space: AgentAccount, window: RemoteWindow) {
        _ = fusionCall(
            space: space, method: Method.windowStreamStop,
            params: .object(identityParams(window)))
    }

    func windowInput(
        for space: AgentAccount, window: RemoteWindow, action: JSONValue
    ) -> Result<Bool, AgentSpaceError> {
        var params = identityParams(window)
        params["action"] = action
        switch fusionCall(space: space, method: Method.windowInput, params: .object(params)) {
        case .failure(let error): return .failure(error)
        case .success: return .success(true)
        }
    }

    func windowActivate(for space: AgentAccount, window: RemoteWindow) -> Result<Bool, AgentSpaceError> {
        switch fusionCall(
            space: space, method: Method.windowActivate,
            params: .object(identityParams(window))) {
        case .failure(let error): return .failure(error)
        case .success: return .success(true)
        }
    }

    /// Takes the worker's human lease without performing input, so automation
    /// pauses the moment a button goes down rather than when the gesture is
    /// posted. Returns how long the lease now runs.
    @discardableResult
    func windowClaimHuman(for space: AgentAccount, window: RemoteWindow) -> Result<TimeInterval, AgentSpaceError> {
        switch fusionCall(
            space: space, method: Method.windowHumanClaim,
            params: .object(identityParams(window))) {
        case .failure(let error): return .failure(error)
        case .success(let value):
            return .success(TimeInterval(value["remainingSeconds"]?.doubleValue ?? 0))
        }
    }

    func windowClose(for space: AgentAccount, window: RemoteWindow) -> Result<Bool, AgentSpaceError> {
        switch fusionCall(space: space, method: Method.windowClose, params: .object(identityParams(window))) {
        case .failure(let error): return .failure(error)
        case .success: return .success(true)
        }
    }

    /// Resize the actual app window while keeping its position in the agent's desktop.
    /// The worker reads the current position, so a window moved since the last
    /// Fusion poll is not sent back to its old coordinates.
    func windowSetSize(for space: AgentAccount, window: RemoteWindow, width: Double, height: Double) -> Result<CGRectValue, AgentSpaceError> {
        var params = identityParams(window)
        params["frame"] = .obj(["width": .double(width), "height": .double(height)])
        switch fusionCall(space: space, method: Method.windowSetFrame, params: .object(params)) {
        case .failure(let error): return .failure(error)
        case .success(let value):
            guard let frame = value["frame"],
                  let x = frame["x"]?.doubleValue, let y = frame["y"]?.doubleValue,
                  let width = frame["width"]?.doubleValue, let height = frame["height"]?.doubleValue else {
                return .failure(AgentSpaceError(code: .internalError, message: "the worker returned no remote window frame"))
            }
            return .success(CGRectValue(x: x, y: y, width: width, height: height))
        }
    }

    private func identityParams(_ window: RemoteWindow) -> [String: JSONValue] {
        [
            "windowId": .int(Int(window.id)),
            "pid": .int(Int(window.pid)),
            "generation": .int(Int(window.generation)),
        ]
    }

    private func fusionCall(
        space: AgentAccount, method: String, params: JSONValue
    ) -> Result<JSONValue, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(method: method, params: params, token: connection.token)
            if let error = response.error { return .failure(error) }
            guard let result = response.result else {
                return .failure(AgentSpaceError(code: .internalError, message: "the worker answered \(method) without a result"))
            }
            return .success(result)
        } catch {
            return .failure(AgentSpaceError(code: .workerOffline, message: "no worker is answering for '\(space.name)': \(error)"))
        }
    }

    func screenshot(for space: AgentAccount, maxWidth: Int?, inline: Bool) -> Result<ScreenshotResult, AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        var params: [String: JSONValue] = [:]
        if let maxWidth { params["maxWidth"] = .int(maxWidth) }
        if inline { params["inline"] = .bool(true) }

        do {
            let response = try connection.client.call(
                method: Method.screenshot, params: .object(params), token: connection.token)
            if let error = response.error { return .failure(error) }
            guard let result = response.result else {
                return .failure(AgentSpaceError(
                    code: .internalError, message: "the worker answered with neither a result nor an error"))
            }
            guard let path = result["path"]?.stringValue else {
                return .failure(AgentSpaceError(
                    code: .internalError,
                    message: "the worker answered a screenshot request with no path"))
            }
            return .success(ScreenshotResult(
                path: path,
                width: result["width"]?.intValue ?? 0,
                height: result["height"]?.intValue ?? 0,
                pixelWidth: result["pixelWidth"]?.intValue ?? 0,
                pixelHeight: result["pixelHeight"]?.intValue ?? 0,
                scale: result["scale"]?.intValue ?? 1,
                base64: result["pngBase64"]?.stringValue))
        } catch {
            return .failure(AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)"))
        }
    }

    /// Send a batch of input actions. `nil` means it was delivered.
    ///
    /// Deliberately takes a batch rather than one action: the plan's §14 wants
    /// agents to amortise the round trip, and the viewer uses the same entry point
    /// so it cannot drift from what an agent does.
    func input(for space: AgentAccount, actions: [InputAction], timeout: Double = 10) -> AgentSpaceError? {
        guard !actions.isEmpty else { return nil }
        let connection = SpaceConnection(space: space)
        let encoded = actions.map { $0.wireValue }

        do {
            let response = try connection.client.call(
                method: Method.input,
                params: .object(["actions": .array(encoded)]),
                token: connection.token,
                timeout: timeout)
            return response.error
        } catch {
            return AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)")
        }
    }

    // MARK: - App control (plan(v2) §10 groundwork)
    //
    // Thin wrappers over wire methods the CLI and MCP already speak. The
    // runtime manager will build on these; nothing here decides policy.

    /// Launch an app inside the agent's desktop session.
    func launch(_ space: AgentAccount, app: String, timeout: Double = 30) -> AgentSpaceError? {
        call(space, AgentSpaceCore.Method.launch, ["app": .string(app)], timeout: timeout)
    }

    /// Bring an already-running app to the front of the agent's desktop.
    func activate(_ space: AgentAccount, app: String, timeout: Double = 10) -> AgentSpaceError? {
        call(space, AgentSpaceCore.Method.activate, ["app": .string(app)], timeout: timeout)
    }

    /// Ask an app in the agent's desktop to quit.
    func quit(_ space: AgentAccount, app: String, force: Bool = false, timeout: Double = 10) -> AgentSpaceError? {
        call(space, force ? AgentSpaceCore.Method.forceQuit : AgentSpaceCore.Method.quit, ["app": .string(app)], timeout: timeout)
    }

    /// Open a privacy pane in the attached account's own Aqua session. Calling
    /// `NSWorkspace` here would open the controller's System Settings instead;
    /// the worker owns the correct session and is therefore the only safe
    /// launcher for this setup action.
    func openSystemSettings(
        for space: AgentAccount,
        pane: SystemSettingsPane,
        timeout: Double = 10
    ) -> AgentSpaceError? {
        let error = call(
            space,
            Method.openSystemSettings,
            ["pane": .string(pane.rawValue)],
            timeout: timeout)
        return WorkerCompatibility.recovery(for: error, method: Method.openSystemSettings)
    }

    private func call(_ space: AgentAccount, _ method: String, _ params: JSONValue, timeout: Double) -> AgentSpaceError? {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: method, params: params, token: connection.token, timeout: timeout)
            return response.error
        } catch {
            return AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)")
        }
    }

    /// The apps running inside the Space.
    func apps(for space: AgentAccount) -> Result<[AppEntry], AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(method: Method.apps, token: connection.token)
            if let error = response.error { return .failure(error) }
            let result = response.result ?? .object([:])
            let entries = (result["apps"]?.arrayValue ?? []).compactMap { item -> AppEntry? in
                guard let pid = item["pid"]?.intValue else { return nil }
                return AppEntry(
                    pid: pid,
                    name: item["name"]?.stringValue ?? "pid \(pid)",
                    bundleID: item["bundleId"]?.stringValue,
                    policy: item["policy"]?.stringValue ?? "regular",
                    active: item["active"]?.boolValue ?? false)
            }
            return .success(entries)
        } catch {
            return .failure(AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)"))
        }
    }

    /// Every application installed in the Space's session — what the Fusion app
    /// picker lists before anything has been launched.
    ///
    /// Deliberately *not* filtered here: the reply carries the whole list, and
    /// the search field filters locally, so typing in it costs no round trip
    /// (and a search cannot make the list blink through a loading state).
    func availableApps(for space: AgentAccount, timeout: Double = 30) -> Result<[InstalledApplication], AgentSpaceError> {
        let connection = SpaceConnection(space: space)
        do {
            let response = try connection.client.call(
                method: Method.appsAvailable, params: .object([:]), token: connection.token, timeout: timeout)
            if let error = response.error { return .failure(error) }
            let result = response.result ?? .object([:])
            let apps = (result["apps"]?.arrayValue ?? []).compactMap { item -> InstalledApplication? in
                guard let name = item["name"]?.stringValue,
                      let path = item["path"]?.stringValue else { return nil }
                return InstalledApplication(
                    name: name,
                    bundleIdentifier: item["bundleId"]?.stringValue,
                    path: path,
                    version: item["version"]?.stringValue,
                    pid: item["pid"]?.intValue,
                    icon: item["icon"]?.stringValue)
            }
            // The worker already sorted them; re-sorting here would be a second
            // opinion about the order a person sees.
            return .success(apps)
        } catch {
            return .failure(AgentSpaceError(
                code: .workerOffline,
                message: "no worker is answering for '\(space.name)': \(error)"))
        }
    }
}

struct ScreenshotResult: Equatable {
    var path: String
    var width: Int
    var height: Int
    var pixelWidth: Int
    var pixelHeight: Int
    var scale: Int
    var base64: String?
}

struct AppEntry: Identifiable, Equatable {
    var pid: Int
    var name: String
    var bundleID: String?
    var policy: String
    var active: Bool
    var id: Int { pid }

    var isAccessory: Bool { policy == "accessory" }
}

// MARK: - JSONValue convenience

extension JSONValue {
    /// Core exposes `stringValue`/`intValue`/… publicly; the only thing missing
    /// for reading status fields is dictionary lookup.
    subscript(key: String) -> JSONValue? {
        if case .object(let dict) = self { return dict[key] }
        return nil
    }
}
