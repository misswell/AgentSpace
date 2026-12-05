import SwiftUI
import AgentSpaceCore

/// Shared by the account sheet, locked viewer and inline permission guide.
struct AgentSignInPanel: View {
    enum Context { case login, authorization }

    @StateObject private var controller: AccountLoginController
    @ObservedObject private var model: AppModel
    @State private var repairAttempted = false
    private let account: AgentAccount
    private let context: Context
    private let onClose: () -> Void

    init(account: AgentAccount, model: AppModel,
         context: Context = .login,
         onClose: @escaping () -> Void) {
        self.account = account
        self.context = context
        self.onClose = onClose
        _model = ObservedObject(wrappedValue: model)
        _controller = StateObject(wrappedValue: AccountLoginController(account: account, model: model))
    }

    var body: some View {
        let snapshot = model.snapshots.first { $0.id == account.id }
        VStack(alignment: .leading, spacing: 12) {
            Text(String(format: NSLocalizedString("Open %@ from your main account without Fast User Switching.", comment: ""),
                        account.username))
                .font(.callout)
            Text("AgentSpace uses a high-performance virtual display. macOS still owns login and password entry.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            if snapshot?.backend == .headless {
                Label("Background commands are available now.", systemImage: "terminal")
            }
            if controller.screenSharingPhase == .starting {
                ProgressView("Preparing the agent desktop…")
            } else if controller.isRepairingHelper {
                ProgressView("Reinstalling…")
            } else if case .waiting(let reason) = controller.screenSharingPhase {
                instructions
                ProgressView(waitingLabel(reason))
                    .fixedSize(horizontal: false, vertical: true)
            } else if controller.screenSharingPhase == .finishing {
                ProgressView("Preparing the agent worker…")
            } else if controller.screenSharingPhase == .sharingDisabled {
                Text("Enable Screen Sharing in System Settings → General → Sharing. Choose Only these users and add the agent account, then try again.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if controller.screenSharingPhase == .connected {
                Label("The agent desktop is connected.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Close the temporary Screen Sharing window, then click Done. You can use Open Desktop and the permission buttons in AgentSpace.")
                    .fixedSize(horizontal: false, vertical: true)
            } else if case .failed(let message) = controller.screenSharingPhase {
                Text(message).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if controller.isBusy {
                ProgressView("Preparing the agent desktop…")
            } else if controller.result == .connected {
                Label("The agent desktop is connected.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else if let result = controller.result ?? (snapshot?.desktopLocked == true ? .locked :
                        (snapshot?.graphicalSession == false ? .needsLogin : nil)) {
                Text(verbatim: result.code).font(.caption.monospaced())
                Text(result.message).fixedSize(horizontal: false, vertical: true)
            }
            if repairAttempted, controller.needsHelperRepair {
                HelperFailureBanner().environmentObject(model)
            }
            HStack {
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
                Spacer()
                if controller.needsHelperRepair {
                    Button {
                        repairAttempted = true
                        controller.repairHelper()
                    } label: {
                        Text("Reinstall Helper…")
                    }
                    .disabled(controller.isRepairingHelper || model.isInstallingHelper)
                    .accessibilityIdentifier("signInReinstallHelperButton")
                } else {
                    if snapshot?.workerOnline == false {
                        Button("Start Agent") {
                            onClose()
                            model.startWorker(account)
                        }
                        .disabled(controller.isBusy || model.updatingWorker != nil)
                    }
                    if controller.screenSharingPhase == .connected {
                        Button("Open Desktop") {
                            onClose()
                            DesktopViewerWindowManager.shared.open(for: account, model: model)
                        }
                    }
                    if controller.canStartScreenSharing {
                        Button("Open Agent Desktop") {
                            controller.startScreenSharing()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(controller.isBusy)
                        .accessibilityIdentifier("openAgentSystemSignIn")
                    }
                    Button("Use Existing Desktop") { controller.start() }
                        .disabled(controller.isBusy)
                        .accessibilityIdentifier("connectExistingAgentDesktop")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentDesktopPanel")
        .onDisappear { controller.stop(preserveConnection: true) }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(format: NSLocalizedString("In the system window, enter %@ and that account's password.", comment: ""),
                        account.username))
            Text("If macOS asks, choose Log In to your own desktop. Keep High Performance and one virtual display selected. Finish any first-login setup in that window.")
            Text("If the agent desktop is locked, unlock that account in the system window. Unlocking your main account does not unlock the agent desktop.")
            Text("AgentSpace will detect the desktop and start the worker automatically.")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func waitingLabel(_ reason: AccountLogin.Wait?) -> String {
        switch reason {
        case .some(.probeFailed):
            return NSLocalizedString("AgentSpace could not confirm the agent account's desktop session. Retrying…", comment: "")
        case .some(.noSession):
            return NSLocalizedString("Waiting for macOS to sign in to the agent account…", comment: "")
        case .some(.workerOffline):
            return NSLocalizedString("Signed in. Starting the agent Worker…", comment: "")
        case .some(.desktopLocked):
            return NSLocalizedString("Signed in. The agent desktop is still locked — unlock it in the system window.", comment: "")
        case .some(.desktopNotReady):
            return NSLocalizedString("Signed in. Waiting for the agent desktop to finish starting…", comment: "")
        case nil:
            return NSLocalizedString("Waiting for the agent desktop…", comment: "")
        }
    }

}
