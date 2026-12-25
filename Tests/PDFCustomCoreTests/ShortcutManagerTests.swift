import Foundation
import PDFCustomCore
import Testing

@Test
func defaultShortcutsCoverRequiredV1Actions() {
    let manager = ShortcutManager()

    #expect(manager.action(for: "j", modifiers: []) == .nextPage)
    #expect(manager.action(for: "k", modifiers: []) == .previousPage)
    #expect(manager.action(for: "=", modifiers: [.command]) == .zoomIn)
    #expect(manager.action(for: "-", modifiers: [.command]) == .zoomOut)
    #expect(manager.action(for: "0", modifiers: [.command]) == .fitWidth)
    #expect(manager.action(for: "1", modifiers: [.command]) == .actualSize)
    #expect(manager.action(for: "f", modifiers: [.command]) == .search)
}

@Test
func shortcutBindingsCanBeCustomized() {
    var manager = ShortcutManager()
    manager.setBinding(ShortcutBinding(key: "n", modifiers: [.command]), for: .nextPage)

    #expect(manager.action(for: "n", modifiers: [.command]) == .nextPage)
    #expect(manager.action(for: "j", modifiers: []) == nil)
}

@Test
func fitPageShortcutRespectsExistingPreferences() throws {
    var manager = ShortcutManager()
    #expect(manager.action(for: "z", modifiers: []) == .fitPage)
    #expect(manager.action(for: "z", modifiers: [.command]) == nil)
    manager.setBinding(ShortcutBinding(key: "q"), for: .fitPage)
    #expect(manager.action(for: "z", modifiers: []) == nil)
    #expect(manager.action(for: "q", modifiers: []) == .fitPage)
    let old = ShortcutManager(bindings: [.nextPage: ShortcutBinding(key: "j")])
    let decoded = try JSONDecoder().decode(ShortcutManager.self, from: JSONEncoder().encode(old))
    #expect(decoded.action(for: "z", modifiers: []) == .fitPage)
}
