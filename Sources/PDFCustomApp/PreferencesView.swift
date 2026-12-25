import PDFCustomCore
import SwiftUI

struct PreferencesView: View {
    @EnvironmentObject private var appModel: AppModel

    var body: some View {
        Form {
            Picker("Default zoom", selection: Binding(
                get: { appModel.preferences.defaultZoomMode },
                set: { value in
                    appModel.updatePreferences { $0.defaultZoomMode = value }
                }
            )) {
                ForEach(DefaultZoomMode.allCases, id: \.rawValue) { mode in
                    Text(label(for: mode)).tag(mode)
                }
            }

            Toggle("Show sidebar on open", isOn: Binding(
                get: { appModel.preferences.showSidebarOnOpen },
                set: { value in
                    appModel.updatePreferences { $0.showSidebarOnOpen = value }
                }
            ))

            if !SessionStore.sandboxed {
                Toggle("Reopen last tabs at launch", isOn: Binding(
                    get: { appModel.preferences.reopenTabs },
                    set: { value in appModel.updatePreferences { $0.reopenTabs = value } }
                ))
            }

            Toggle("Restore last tool", isOn: Binding(
                get: { appModel.preferences.restoreLastTool },
                set: { value in
                    appModel.updatePreferences { $0.restoreLastTool = value }
                }
            ))
        }
        .padding(22)
        .frame(width: 380)
    }

    private func label(for mode: DefaultZoomMode) -> String {
        switch mode {
        case .fitWidth: "Fit Width"
        case .fitPage: "Fit Page"
        case .actualSize: "Actual Size"
        }
    }
}
