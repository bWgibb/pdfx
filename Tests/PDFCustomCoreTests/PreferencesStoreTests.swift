import Foundation
import PDFCustomCore
import Testing

final class MemoryPreferencesStore: KeyValuePreferencesStore {
    var values: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        values[key]
    }

    func setData(_ data: Data?, forKey key: String) {
        values[key] = data
    }
}

@Test
func preferencesStoreFallsBackToDefaultsWhenEmpty() {
    let store = PreferencesStore(store: MemoryPreferencesStore())
    let preferences = store.load()

    #expect(preferences.defaultZoomMode == .fitPage)
    #expect(preferences.showSidebarOnOpen)
    #expect(preferences.annotationStyle.lineWidth == 2)
}

@Test
func preferencesStoreRoundTripsViewerPreferences() throws {
    let memory = MemoryPreferencesStore()
    let store = PreferencesStore(store: memory)
    let expected = ViewerPreferences(
        defaultZoomMode: .actualSize,
        showSidebarOnOpen: false,
        restoreLastTool: true,
        annotationStyle: AnnotationStyle(color: .red, opacity: 0.5, lineWidth: 4, author: "Tester")
    )

    try store.save(expected)
    let actual = store.load()

    #expect(actual == expected)
}

@Test
func storedFitWidthMovesToFitPageOnce() throws {
    let memory = MemoryPreferencesStore()
    let store = PreferencesStore(store: memory)
    // Preferences saved by 0.9.4 have no fitPageDefault key.
    func saveAsOldVersion(_ mode: DefaultZoomMode) throws {
        var old = ViewerPreferences(defaultZoomMode: mode)
        old.fadeDuration = 5
        try store.save(old)
        var json = try JSONSerialization.jsonObject(with: memory.values["PDFCustomApp.ViewerPreferences"]!) as! [String: Any]
        #expect(json.removeValue(forKey: "fitPageDefault") as? Bool == true)
        memory.values["PDFCustomApp.ViewerPreferences"] = try JSONSerialization.data(withJSONObject: json)
    }
    try saveAsOldVersion(.fitWidth)
    var preferences = store.load()
    #expect(preferences.defaultZoomMode == .fitPage)
    #expect(preferences.fadeDuration == 5)

    // A later choice of Fit Width sticks.
    preferences.defaultZoomMode = .fitWidth
    try store.save(preferences)
    #expect(store.load().defaultZoomMode == .fitWidth)

    // Actual Size saved by 0.9.4 is kept.
    try saveAsOldVersion(.actualSize)
    #expect(store.load().defaultZoomMode == .actualSize)
}

@Test
func fadePenDefaultsAndPersistence() throws {
    let store = PreferencesStore(store: MemoryPreferencesStore())
    var value = store.load()
    #expect(value.annotationStyle.color == .red)
    #expect(value.fadeDuration == 2)
    value.fadeDuration = 45
    #expect(value.fadeDuration == 30)
    value.fadeDuration = 3.5
    value.annotationStyle.color = .blue
    value.annotationStyle.lineWidth = 6
    try store.save(value)
    #expect(store.load() == value)
}
