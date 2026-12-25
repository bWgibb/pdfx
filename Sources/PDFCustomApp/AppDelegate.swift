import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var appModel: AppModel? {
        didSet {
            if !pendingURLs.isEmpty, let appModel {
                let urls = pendingURLs
                pendingURLs.removeAll()
                appModel.open(urls: urls)
            }
        }
    }
    #if APP_TESTS
    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["LAUNCH_PROBE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                let c = self?.appModel?.controller
                print("FONTS", ["IBMPlexSans", "IBMPlexSans-Bold", "IBMPlexSerif-Regular", "IBMPlexSerif-Bold"].filter { NSFont(name: $0, size: 12) != nil }.count)
                print("COLD", c?.document?.pageCount ?? -1, c?.pdfView?.window?.isVisible == true, c?.pdfView?.visiblePages.count ?? 0, self?.pendingURLs.isEmpty == false, self?.appModel?.tabs.count ?? 0)
                exit(0)
            }
        }
    }
    #endif
    private var pendingURLs = [URL]()
    var hasPendingFiles: Bool { !pendingURLs.isEmpty }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let appModel { appModel.open(urls: urls) }
        else { pendingURLs.append(contentsOf: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        appModel?.confirmQuit() == false ? .terminateCancel : .terminateNow
    }
}
