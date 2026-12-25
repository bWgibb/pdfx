import Foundation
import PDFCustomCore

/// Finds the file a pdfx:// link names: this Mac's own synced file, or else a copy from the link server.
struct LinkedFile: Sendable {
    struct Failure: LocalizedError { let errorDescription: String? }

    var settings = PDFLinkSettings(info: Bundle.main.infoDictionary)
    var home = FileManager.default.homeDirectoryForCurrentUser
    /// Copies stay here because they may hold markups. Nothing in this folder is overwritten.
    var copies = URL.applicationSupportDirectory.appending(path: "pdfx/Server Copies")

    func file(for url: URL) async throws -> URL {
        guard let settings, let link = PDFLink(url) else {
            throw Failure(errorDescription: "pdfx can’t open this link. It doesn’t name a PDF that pdfx knows how to find.")
        }
        if let local = settings.localFile(for: link, home: home), isCurrent(local, for: link) { return local }
        return try await download(link, from: settings.download(for: link), server: settings.serverName)
    }

    /// Tells the page that sent the link that its PDF is open, so it can close its tab.
    func reportOpen(_ url: URL) {
        guard let link = PDFLink(url), let address = settings?.report(for: link) else { return }
        var request = URLRequest(url: address, timeoutInterval: 10)
        request.httpMethod = "POST"
        URLSession.shared.dataTask(with: request).resume()
    }

    private func isCurrent(_ file: URL, for link: PDFLink) -> Bool {
        // Opening the file also shows whether macOS lets pdfx read this folder.
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        try? handle.close()
        guard let values = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = values[.size] as? Int64, let modified = values[.modificationDate] as? Date else { return true }
        return !link.isNewer(thanSize: size, modified: modified)
    }

    private func download(_ link: PDFLink, from address: URL, server: String) async throws -> URL {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: URLRequest(url: address, timeoutInterval: 30))
        } catch {
            throw Failure(errorDescription: "Couldn’t get “\(link.name)”. It isn’t in a synced folder on this Mac, and \(server) didn’t answer. Check your network or VPN connection.")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.prefix(1024).range(of: Data("%PDF".utf8)) != nil else {
            throw Failure(errorDescription: "Couldn’t find “\(link.name)” in a synced folder on this Mac or on \(server). It may have been moved or deleted.")
        }
        let folder = link.path.dropLast().reduce(copies.appending(path: link.folder)) { $0.appending(path: $1) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var number = 1
        while true {
            let copy = folder.appending(path: link.copyName(number))
            if !FileManager.default.fileExists(atPath: copy.path) {
                try data.write(to: copy, options: .withoutOverwriting)
                return copy
            }
            if (try? Data(contentsOf: copy)) == data { return copy }
            number += 1
        }
    }
}
