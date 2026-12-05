import AgentSpaceCore
import SwiftUI

struct SystemCompatibilityView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            if let latest = model.systemCompatibilityReport {
                Section {
                    LabeledContent("Agent", value: latest.account)
                    LabeledContent("Last checked") {
                        Text(latest.time, format: .dateTime.month().day().hour().minute().second())
                    }
                    changeRow("Console user", latest.report.consoleUser)
                    changeRow("VPN connections", latest.report.vpn)
                    changeRow("Network interfaces", latest.report.interfaces)
                    changeRow("Default routes", latest.report.defaultRoutes)
                    changeRow("DNS", latest.report.dns)
                }
                if !latest.report.stoppedVPNProviders.isEmpty {
                    Section("VPN connections that stopped") {
                        ForEach(latest.report.stoppedVPNProviders, id: \.self) { provider in
                            Text(provider == "org.openvpn.client.app" ? "OpenVPN Connect" : provider)
                        }
                        Text("Reconnect the affected VPN in its app. To investigate the stop reason, check that app’s log or macOS Console.")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Open an existing agent desktop to compare the host session and network before and after the request.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func changeRow(_ title: LocalizedStringKey, _ change: SystemCompatibilityMonitor.Change) -> some View {
        LabeledContent(title) {
            switch change {
            case .unchanged: Text("Unchanged")
            case .changed: Text("Changed")
            case .unavailable: Text("Could not read")
            }
        }
    }
}
