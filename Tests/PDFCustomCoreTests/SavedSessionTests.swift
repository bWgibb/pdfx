import Foundation
import Testing
import PDFCustomCore

@Suite struct SavedSessionTests {
    @Test func sessionsRoundTripAndDropBrokenSplits() throws {
        let tabs = (0..<3).map { SavedSession.Tab(path: "/tmp/\($0).pdf", view: .init(page: $0, fit: .page), sidebar: true) }
        let session = SavedSession(tabs: tabs, active: 2, splits: [
            .init(left: 0, right: 1, linked: true), .init(left: 1, right: 2, linked: false), .init(left: 2, right: 9, linked: false)])
        let copy = try JSONDecoder().decode(SavedSession.self, from: JSONEncoder().encode(session))
        #expect(copy == session)
        #expect(copy.usableSplits == [session.splits[0]])
    }

    @Test func placesKeepTheNewestPages() {
        var places = ReadingPlaces()
        for i in 0..<(ReadingPlaces.limit + 5) { places.note(i, for: "/tmp/\(i).pdf") }
        places.note(7, for: "/tmp/100.pdf")
        #expect(places.page(for: "/tmp/100.pdf") == 7)
        #expect(places.page(for: "/tmp/0.pdf") == nil)
        #expect(places.page(for: "/tmp/304.pdf") == 304)
    }

    @Test func oldPreferencesReopenTabs() throws {
        var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ViewerPreferences())) as! [String: Any]
        saved["reopen"] = nil
        var loaded = try JSONDecoder().decode(ViewerPreferences.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(loaded.reopenTabs)
        loaded.reopenTabs = false
        #expect(try !JSONDecoder().decode(ViewerPreferences.self, from: JSONEncoder().encode(loaded)).reopenTabs)
    }
}
