import SwiftUI
import AgentSpaceCore

/// `agentspace doctor`, rendered — plan §38.
///
/// The checks themselves come from `AgentSpaceCore.Doctor`, the same type the CLI
/// uses. The GUI also shows a read-only inventory of lo0 IPv4 addresses.
struct DoctorView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The exported bundle is the same redacted text the CLI's
    /// `agentspace diagnostics` produces — one collector, two surfaces (§49).
    @State private var exportedPath: String?
    @State private var loopbackAddresses: [IPv4Address]?

    private func runChecks() {
        loopbackAddresses = LoopbackAliasCleaner.loopbackIPv4Addresses()
        model.runDoctor()
    }

    private func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "agentspace-diagnostics.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Diagnostics.collect().write(to: url, atomically: true, encoding: .utf8)
            exportedPath = url.path
        } catch {
            exportedPath = nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Diagnostics").font(.headline)
                Spacer()
                Button {
                    runChecks()
                } label: {
                    Label("Re-run", systemImage: "arrow.clockwise")
                }
                Button {
                    exportDiagnostics()
                } label: {
                    Label("Export…", systemImage: "square.and.arrow.up")
                }
                .disabled(exportedPath != nil)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)

            Divider()

            if let report = model.doctorReport {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Loopback IPv4 addresses (lo0)").font(.callout.weight(.medium))
                            if let addresses = loopbackAddresses {
                                if addresses.isEmpty {
                                    Text("No IPv4 addresses found on lo0.")
                                } else {
                                    Text(addresses.map(\.description).joined(separator: ", "))
                                        .textSelection(.enabled)
                                }
                            } else {
                                Text("Could not read lo0 addresses.")
                            }
                            Text("The scan cannot determine who added an address. No addresses are changed.")
                                .foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .padding(12)
                        Divider()
                        ForEach(Array(report.checks.enumerated()), id: \.offset) { _, check in
                            CheckRow(check: check)
                            Divider()
                        }
                    }
                }
                Divider()
                HStack {
                    Text(summary(report))
                        .font(.callout)
                        .foregroundStyle(report.ok ? .secondary : .primary)
                    Spacer()
                    Button("Copy Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.render(), forType: .string)
                    }
                }
                .padding(14)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Running checks…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 620, height: 520)
        .onAppear { runChecks() }
    }

    private func summary(_ report: Doctor.Report) -> String {
        if report.ok && report.warned == 0 { return NSLocalizedString("All checks passed.", comment: "") }
        if report.ok {
            return String(format: NSLocalizedString("%ld checks, %ld warning(s). AgentSpace can run.", comment: ""),
                          report.checks.count, report.warned)
        }
        return String(format: NSLocalizedString("%ld checks, %ld failure(s), %ld warning(s).", comment: ""),
                      report.checks.count, report.failed, report.warned)
    }
}

private struct CheckRow: View {
    var check: Doctor.Check
    @EnvironmentObject private var model: AppModel

    private var symbol: String {
        switch check.status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        case .skip: return "minus.circle"
        }
    }

    private var color: Color {
        switch check.status {
        case .pass: return .green
        case .warn: return .orange
        case .fail: return .red
        case .skip: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.name).font(.callout.weight(.medium))
                // A passing check's detail is noise; a failing one's is the point.
                if check.status != .pass {
                    Text(Redaction.scrubString(check.detail))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let fix = check.fix {
                        Label(fix, systemImage: "arrow.turn.down.right")
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // A check can name the one in-app action that fixes it, so
                    // the fix is a button here rather than advice to run
                    // something in a terminal.
                    if check.actionHint == "reinstallHelper" {
                        HStack(spacing: 8) {
                            Button {
                                model.reinstallHelper()
                            } label: {
                                if model.isInstallingHelper {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text(NSLocalizedString("Reinstalling…", comment: ""))
                                    }
                                } else {
                                    Text(NSLocalizedString("Reinstall Helper…", comment: ""))
                                }
                            }
                            .disabled(model.isInstallingHelper)
                            .help(Text("macOS keeps the old helper running after an app update; this swaps it for the one in this app. macOS will ask for your password."))
                            .accessibilityIdentifier("reinstallHelperButton")
                        }
                        .padding(.top, 2)
                        HelperFailureBanner()
                            .padding(.top, 6)
                    } else if check.actionHint == "openLoginItems" {
                        // A helper macOS is holding for approval cannot be
                        // fixed by reinstalling it — register() answers
                        // "Operation not permitted" until the person allows
                        // the background item. The doctor names the pane and
                        // then takes the user there, with a re-run next to it
                        // so the check turns green without leaving the sheet.
                        HStack(spacing: 8) {
                            Button {
                                model.openLoginItemsSettings()
                            } label: {
                                Text(NSLocalizedString("Open System Settings", comment: ""))
                            }
                            .accessibilityIdentifier("openLoginItemsButton")
                            Button {
                                model.runDoctor()
                            } label: {
                                Text(NSLocalizedString("Recheck", comment: ""))
                            }
                            .accessibilityIdentifier("recheckHelperButton")
                        }
                        .padding(.top, 2)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

/// What a create or delete is doing, step by step.
///
/// A spinner would be wrong here. Creating a Space makes a macOS account, a
/// runtime directory and a launchd job, and if one of those fails the user needs to
/// know *which* — and, when a cleanup also failed, that something was left behind
/// that they will have to remove themselves. The step list is the record of what
/// the machine actually did.
struct ProvisioningView: View {
    @EnvironmentObject private var model: AppModel
    let provisioning: AppModel.Provisioning
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(provisioning.operation).font(.headline)
                Spacer()
                if provisioning.finished {
                    Button("Done") { dismiss() }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(provisioning.steps.enumerated()), id: \.offset) { _, step in
                        Text(step)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(step.hasPrefix("✗") ? .red : (step.hasPrefix("↩") ? .orange : .primary))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !provisioning.finished {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Working…").foregroundStyle(.secondary)
                        }
                    }
                    if provisioning.finished, let error = provisioning.error {
                        // The failure is rendered here, in the sheet the user is
                        // already looking at, because nothing can alert over an
                        // open sheet (§269) — and "Finished" with a silent error
                        // underneath the sign-in steps is the lie §272 records.
                        RefusalBanner(
                            title: NSLocalizedString("This did not finish", comment: ""),
                            code: error.code,
                            message: error.message,
                            fix: error.fix)
                        if let actionTitle = error.actionTitle, let action = error.action {
                            Button(actionTitle) {
                                // A window presents one sheet at a time (§269).
                                // This overlay and the wizard both sit on the main
                                // window, so an action that opens Doctor has to
                                // give them up first — otherwise the press is
                                // swallowed and the button is dead.
                                dismiss()
                                model.showingNewSpace = false
                                DispatchQueue.main.async { action() }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }

            if provisioning.finished, provisioning.nextStep == .finishSetup {
                Divider()
                LoginInstructions()
                    .padding(14)
            } else if provisioning.finished, provisioning.nextStep == .authorize {
                Divider()
                AttachSuccessInstructions(provisioning: provisioning, dismiss: dismiss)
                    .padding(14)
            }
        }
        .frame(width: 560, height: 460)
    }
}

/// The bridge a successful connect owes the person: the account is attached
/// and its worker is running, and exactly one step remains — the privacy
/// grants, which macOS will only accept from the account's own session. The
/// old ending dropped the user back into a wizard with nothing left to do,
/// where the only button left was one that re-ran an attach that had already
/// succeeded.
struct AttachSuccessInstructions: View {
    @EnvironmentObject private var model: AppModel
    let provisioning: AppModel.Provisioning
    let dismiss: () -> Void

    private var spaceName: String? {
        guard let id = provisioning.attachedSpaceID else { return nil }
        return model.snapshots.first { $0.id == id }?.space.name
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(NSLocalizedString("Connected", comment: ""), systemImage: "checkmark.circle.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)
            if let spaceName {
                Text(String(format: NSLocalizedString("The worker is installed and running in %@'s own session.", comment: ""), spaceName))
                    .font(.callout)
            } else {
                Text(NSLocalizedString("The worker is installed and running in the account's own session.", comment: ""))
                    .font(.callout)
            }
            Text(NSLocalizedString("One step remains, and only you can make it: macOS requires the worker's privacy grants to be approved in the account's own session. AgentSpace opens the right System Settings pane there; you approve, then switch back.", comment: ""))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    // §269: a window presents one sheet at a time. The wizard
                    // goes down first; the guide presents after the sheet is
                    // gone — a request raised in the same breath would be
                    // swallowed by the sheet that is still coming down.
                    dismiss()
                    model.showingNewSpace = false
                    if let id = provisioning.attachedSpaceID {
                        model.selection = id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                            model.permissionGuideRequest = id
                        }
                    }
                } label: {
                    Text(NSLocalizedString("Start authorization…", comment: ""))
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("attachSuccessAuthorize")
                Button(NSLocalizedString("Later", comment: "")) {
                    dismiss()
                    model.showingNewSpace = false
                }
                .accessibilityIdentifier("attachSuccessLater")
            }
            .padding(.top, 2)
        }
    }
}

/// The one step that needs a human: enter the existing account's desktop and
/// grant the worker the macOS privacy permissions it needs.
struct LoginInstructions: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Next, once — finish setup in the connected account")
                .font(.callout.weight(.semibold))
            instruction(1, NSLocalizedString("Open Fast User Switching (Control Centre) and sign in to the connected account with its existing password. This first login creates its macOS home directory.", comment: ""))
            instruction(2, NSLocalizedString("Switch back to your own account and click Finish setup on the agent card. AgentSpace can install the worker only after that first login.", comment: ""))
            instruction(3, NSLocalizedString("Sign in to the connected account again if needed, then grant Accessibility and Screen Recording to agentspace-worker in System Settings.", comment: ""))
            instruction(4, NSLocalizedString("Switch back to your own account. The agent keeps its desktop.", comment: ""))
            Text(NSLocalizedString("The connected account does not contain a second AgentSpace app. That is intentional: only the background agentspace-worker runs there; use that account's built-in System Settings for its permissions.", comment: ""))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(NSLocalizedString("The privacy prompts cannot appear before the worker starts. Until the first login and Finish setup are complete, the agent remains in Needs Login; AgentSpace never starts it in your account instead.", comment: ""))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}
