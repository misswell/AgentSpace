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
            Text("AgentSpace only opens an existing desktop. It will never sign in another user or use your desktop.")
                .font(.callout)
            if snapshot?.backend == .headless {
                Label("Background commands are available now.", systemImage: "terminal")
            }
            if controller.isBusy {
                ProgressView("Preparing the agent desktop…")
            } else if controller.isRepairingHelper {
                ProgressView("Reinstalling…")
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
                    Button("Use Existing Desktop") { controller.start() }
                        .disabled(controller.isBusy)
                        .accessibilityIdentifier("connectExistingAgentDesktop")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("existingDesktopOnlyPanel")
        .onChange(of: controller.result) { result in
            if context == .login && result == .connected { onClose() }
        }
        .onDisappear { controller.stop() }
    }
}
