import SwiftUI

@main
struct PDFCustomApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appModel = AppModel()

    init() { TextMarkup.registerBundledFonts() }

    var body: some Scene {
        Window("pdfx", id: "reader") {
            DocumentWindow(controller: appModel.controller)
                .id(appModel.displayID)
                .environmentObject(appModel)
                .onAppear {
                    // Last time's tabs go in first, so a file being opened finds its own tab.
                    if appModel.session.enabled { appModel.restoreSession(openingFile: appDelegate.hasPendingFiles) }
                    appDelegate.appModel = appModel
                    #if APP_TESTS
                    Task { await AppTests.run(appModel, delegate: appDelegate) }
                    #endif
                }
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1150, height: 800)
        .commands {
            AppCommands(appModel: appModel)
        }

        Settings {
            PreferencesView().environmentObject(appModel)
        }
    }
}
