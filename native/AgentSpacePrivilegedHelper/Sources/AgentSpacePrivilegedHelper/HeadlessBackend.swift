import Foundation
import AgentSpaceCore

/// Installs and controls the per-agent system LaunchDaemon used when the
/// account has no Aqua session. The daemon runs the same signed Worker binary as
/// a standard user; the only privileged action here is moving a root-owned plist
/// into `/Library/LaunchDaemons` and addressing AgentSpace's exact job.
enum HeadlessBackend {
    struct Installation {
        let label: String
        let plistPath: String
        let commands: HelperCommand.HeadlessWorkerCommands
    }

    static func install(
        spaceID: UUID,
        username: String,
        homeDirectory: String,
        workerPath: String,
        runtimeRoot: String
    ) throws -> Installation {
        let installation = descriptor(spaceID: spaceID)
        let plistPath = installation.plistPath
        try refuseSymlink(at: plistPath)
        let plist = HelperCommand.headlessWorkerLaunchDaemon(
            spaceID: spaceID,
            username: username,
            homeDirectory: homeDirectory,
            workerPath: workerPath,
            runtimeRoot: runtimeRoot)
        try plist.write(to: URL(fileURLWithPath: plistPath), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0],
            ofItemAtPath: plistPath)
        return installation
    }

    static func descriptor(spaceID: UUID) -> Installation {
        let plistPath = HelperCommand.canonicalWorkerLaunchDaemonPath(spaceID: spaceID)
        return Installation(
            label: HelperCommand.workerLabel(spaceID: spaceID),
            plistPath: plistPath,
            commands: HelperCommand.headlessWorkerCommands(spaceID: spaceID, plistPath: plistPath))
    }

    /// Register the boot job, or reuse the healthy process already serving it.
    /// `kickstart -k` starts a stopped job. It does not alter any other launchd
    /// service.
    static func start(_ installation: Installation) throws {
        try requireRootOwnedPlist(installation.plistPath)
        try requireSuccess(
            CommandRunner.run(installation.commands.enable, timeout: 30),
            action: "enable the headless Worker")

        let printed = CommandRunner.run(installation.commands.print, timeout: 30)
        if printed.ok, LaunchdDomain.jobHasRunningProcess(printed.standardOutput) {
            return
        }
        if !printed.ok {
            let bootstrapped = CommandRunner.run(installation.commands.bootstrap, timeout: 60)
            guard bootstrapped.ok || bootstrapped.exitCode == LaunchdDomain.alreadyLoadedExitCode else {
                throw failure(action: "load the headless Worker", result: bootstrapped)
            }
        }
        try requireSuccess(
            CommandRunner.run(installation.commands.kickstart, timeout: 60),
            action: "start the headless Worker")
    }

    /// Stop this exact job without removing the system-domain registration.
    /// A SIGTERM reaches the Worker's handler, which exits successfully. The
    /// restart-on-abnormal-exit policy therefore leaves this intentional stop
    /// stopped, while the enabled RunAtLoad job can return at the next boot.
    static func stop(_ installation: Installation) throws {
        try requireRootOwnedPlist(installation.plistPath)
        let printed = CommandRunner.run(installation.commands.print, timeout: 30)
        guard printed.ok else { return }
        guard LaunchdDomain.jobHasRunningProcess(printed.standardOutput) else { return }
        let killed = CommandRunner.run(installation.commands.kill, timeout: 30)
        // A service that exited between print and kill is already stopped.
        if !killed.ok {
            let after = CommandRunner.run(installation.commands.print, timeout: 30)
            guard !after.ok || !LaunchdDomain.jobHasRunningProcess(after.standardOutput) else {
                throw failure(action: "stop the headless Worker", result: killed)
            }
            return
        }
        try waitUntilStopped(installation)
    }

    /// Disable the exact job, stop it, and remove its root-owned plist. No
    /// `bootout system` is issued. The disabled label is inert until the next
    /// boot, when the absent plist guarantees it cannot return.
    static func uninstall(_ installation: Installation) throws -> Bool {
        try refuseSymlink(at: installation.plistPath)
        let existed = FileManager.default.fileExists(atPath: installation.plistPath)
        let printed = CommandRunner.run(installation.commands.print, timeout: 30)
        if printed.ok, LaunchdDomain.jobHasRunningProcess(printed.standardOutput) {
            let killed = CommandRunner.run(installation.commands.kill, timeout: 30)
            if !killed.ok {
                let after = CommandRunner.run(installation.commands.print, timeout: 30)
                guard !after.ok || !LaunchdDomain.jobHasRunningProcess(after.standardOutput) else {
                    throw failure(action: "stop the headless Worker", result: killed)
                }
            } else {
                try waitUntilStopped(installation)
            }
        }
        let disabled = CommandRunner.run(installation.commands.disable, timeout: 30)
        guard disabled.ok || !printed.ok else {
            throw failure(action: "disable the headless Worker", result: disabled)
        }
        guard existed else { return false }
        try FileManager.default.removeItem(atPath: installation.plistPath)
        return true
    }

    private static func requireSuccess(_ result: CommandRunner.Result, action: String) throws {
        guard result.ok else { throw failure(action: action, result: result) }
    }

    private static func waitUntilStopped(_ installation: Installation) throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let printed = CommandRunner.run(installation.commands.print, timeout: 30)
            if !printed.ok || !LaunchdDomain.jobHasRunningProcess(printed.standardOutput) {
                return
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw NSError(
            domain: "AgentSpace.Helper.HeadlessBackend",
            code: 70,
            userInfo: [NSLocalizedDescriptionKey:
                "could not stop the headless Worker: it still holds the runtime after SIGTERM"])
    }

    private static func failure(action: String, result: CommandRunner.Result) -> NSError {
        NSError(domain: "AgentSpace.Helper.HeadlessBackend", code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey:
                    "could not \(action): \(result.standardError.isEmpty ? "exit \(result.exitCode)" : result.standardError)"])
    }

    private static func refuseSymlink(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        guard info.st_mode & S_IFMT != S_IFLNK else {
            throw NSError(domain: "AgentSpace.Helper.HeadlessBackend", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                            "refusing a symbolic link at \(path)"])
        }
    }

    private static func requireRootOwnedPlist(_ path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == 0,
              info.st_mode & 0o022 == 0 else {
            throw NSError(domain: "AgentSpace.Helper.HeadlessBackend", code: 1,
                          userInfo: [NSLocalizedDescriptionKey:
                            "refusing a missing, non-file, writable or non-root-owned headless Worker plist at \(path)"])
        }
    }
}
