import PDFCustomCore
import Testing

@Test
func defaultModeIsTextSelection() {
    let state = ToolModeState()
    #expect(state.activeMode == .selectText)
    #expect(state.priorMode == .selectText)
    #expect(state.isTemporaryPanActive == false)
}

@Test
func spacebarTemporarilyActivatesPanAndRestoresPriorMode() {
    var state = ToolModeState(activeMode: .rectangle)

    state.handle(.spacebarDown)
    #expect(state.activeMode == .pan)
    #expect(state.priorMode == .rectangle)
    #expect(state.isTemporaryPanActive)

    state.handle(.spacebarUp)
    #expect(state.activeMode == .rectangle)
    #expect(state.isTemporaryPanActive == false)
}

@Test
func escapeAlwaysReturnsToTextSelection() {
    var state = ToolModeState(activeMode: .freehand)
    state.handle(.spacebarDown)
    state.handle(.escape)

    #expect(state.activeMode == .selectText)
    #expect(state.priorMode == .selectText)
    #expect(state.isTemporaryPanActive == false)
}
