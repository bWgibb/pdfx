import Foundation

public enum DefaultZoomMode: String, CaseIterable, Codable, Sendable {
    case fitWidth
    case fitPage
    case actualSize
}

public struct ViewerPreferences: Codable, Equatable, Sendable {
    public var defaultZoomMode: DefaultZoomMode
    public var showSidebarOnOpen: Bool
    public var restoreLastTool: Bool
    public var shortcutManager: ShortcutManager
    public var annotationStyle: AnnotationStyle
    public var noteFace: String?
    public var noteSize: CGFloat?
    private var fadeSeconds: Double?
    /// Set once the stored zoom has moved to Fit Page (0.9.5). Fit Width was the old default
    /// and was saved whenever any setting changed, so a stored Fit Width was rarely a choice.
    private var fitPageDefault: Bool?
    private var reopen: Bool?
    /// Opens the tabs from last time at launch, on by default.
    public var reopenTabs: Bool {
        get { reopen ?? true }
        set { reopen = newValue }
    }
    public var fadeDuration: Double {
        get { min(30, max(0.5, fadeSeconds ?? 2)) }
        set { fadeSeconds = min(30, max(0.5, newValue)) }
    }

    public init(
        defaultZoomMode: DefaultZoomMode = .fitPage,
        showSidebarOnOpen: Bool = true,
        restoreLastTool: Bool = false,
        shortcutManager: ShortcutManager = ShortcutManager(),
        annotationStyle: AnnotationStyle = AnnotationStyle()
    ) {
        self.defaultZoomMode = defaultZoomMode
        self.showSidebarOnOpen = showSidebarOnOpen
        self.restoreLastTool = restoreLastTool
        self.shortcutManager = shortcutManager
        self.annotationStyle = annotationStyle
        self.fitPageDefault = true
    }

    /// Moves preferences saved before 0.9.5 from Fit Width to Fit Page, once.
    public mutating func adoptFitPageDefault() {
        guard fitPageDefault != true else { return }
        if defaultZoomMode == .fitWidth { defaultZoomMode = .fitPage }
        fitPageDefault = true
    }
}

public protocol KeyValuePreferencesStore {
    func data(forKey key: String) -> Data?
    func setData(_ data: Data?, forKey key: String)
}

extension UserDefaults: KeyValuePreferencesStore {
    public func setData(_ data: Data?, forKey key: String) {
        set(data, forKey: key)
    }
}

public final class PreferencesStore {
    private let key: String
    private let store: KeyValuePreferencesStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(key: String = "PDFCustomApp.ViewerPreferences", store: KeyValuePreferencesStore = UserDefaults.standard) {
        self.key = key
        self.store = store
    }

    public func load() -> ViewerPreferences {
        guard let data = store.data(forKey: key),
              var preferences = try? decoder.decode(ViewerPreferences.self, from: data) else {
            return ViewerPreferences()
        }
        preferences.adoptFitPageDefault()
        return preferences
    }

    public func save(_ preferences: ViewerPreferences) throws {
        let data = try encoder.encode(preferences)
        store.setData(data, forKey: key)
    }
}
