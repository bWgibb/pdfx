import Foundation

/// A link such as `pdfx://open/work/Plans/plan.pdf?size=15862&modified=1752772650`.
/// It names a PDF by a folder both this Mac and the link server know, and the path inside it.
/// `size` and `modified` describe the server's copy, when it has one. `id` is the web page that
/// sent the link, which closes its tab once pdfx reports that the PDF is open.
public struct PDFLink: Equatable, Sendable {
    public let folder: String
    public let path: [String]
    public let size: Int64?
    public let modified: Date?
    public let id: UUID?

    public static func isLink(_ url: URL) -> Bool { url.scheme?.lowercased() == "pdfx" }

    /// Any web page can open a link, so one that uses ".." to leave its folder or names
    /// another kind of file is refused. Symlinks in the folder are followed, as Google Drive uses them for shortcuts.
    public init?(_ url: URL) {
        guard Self.isLink(url), url.host()?.lowercased() == "open",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let names = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            .dropFirst().map { String($0).removingPercentEncoding }
        let safe = names.compactMap { $0 }.filter { !["", ".", ".."].contains($0) && !$0.contains("/") && !$0.contains("\0") }
        guard safe.count == names.count, safe.count >= 2, safe.last!.lowercased().hasSuffix(".pdf") else { return nil }
        func number(_ name: String) -> Int64? {
            parts.queryItems?.first { $0.name == name }?.value.flatMap { Int64($0) }
        }
        folder = safe[0]
        path = Array(safe.dropFirst())
        id = parts.queryItems?.first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
        size = number("size")
        modified = number("modified").map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }

    public var name: String { path.last! }

    /// Whether this Mac's file is behind the server's: an edit made there that syncing has not brought here yet.
    public func isNewer(thanSize localSize: Int64, modified localDate: Date) -> Bool {
        guard let size, let modified else { return false }
        return size != localSize && modified.timeIntervalSince(localDate) > 2
    }

    /// The name of a downloaded copy. It shows in the tab, so a copy is never taken for the original.
    public func copyName(_ number: Int) -> String {
        let label = number == 1 ? "server copy" : "server copy \(number)"
        return "\(name.dropLast(4)) (\(label)).pdf"
    }
}

/// Where links lead, from the app's Info.plist. Only a build with its own Local/Info.plist has these keys; others open no links.
public struct PDFLinkSettings: Sendable {
    public let server: URL
    /// What messages call the server.
    public let serverName: String
    /// Link folder names and their places in the home folder.
    public let folders: [String: String]

    public init(server: URL, name: String? = nil, folders: [String: String]) {
        self.server = server
        serverName = name ?? server.host() ?? "the link server"
        self.folders = folders
    }

    public init?(info: [String: Any]?) {
        guard let address = info?["PDFXLinkServer"] as? String, let server = URL(string: address) else { return nil }
        self.init(server: server, name: info?["PDFXLinkServerName"] as? String, folders: info?["PDFXLinkFolders"] as? [String: String] ?? [:])
    }

    public func localFile(for link: PDFLink, home: URL) -> URL? {
        guard let place = folders[link.folder] else { return nil }
        return ([place] + link.path).reduce(home) { $0.appending(path: $1) }
    }

    /// Where to report that a link's PDF is open.
    public func report(for link: PDFLink) -> URL? {
        link.id.map { server.appending(path: "opened").appending(path: $0.uuidString) }
    }

    public func download(for link: PDFLink) -> URL {
        ([link.folder] + link.path).reduce(server) { $0.appending(path: $1) }
            .appending(queryItems: [URLQueryItem(name: "raw", value: nil)])
    }
}
