#!/usr/bin/env python3
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]


def read(relative_path: str) -> str:
    path = ROOT / relative_path
    if not path.exists():
        fail(f"Missing required file: {relative_path}")
    return path.read_text()


def require(text: str, needle: str, label: str) -> None:
    if needle not in text:
        fail(f"Missing implementation evidence for {label}: {needle}")


def fail(message: str) -> None:
    print(f"[fail] {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> None:
    custom_view = read("Sources/PDFCustomApp/CustomPDFView.swift")
    document_controller = read("Sources/PDFCustomApp/PDFDocumentController.swift")
    annotations = read("Sources/PDFCustomApp/AnnotationToolController.swift")
    window = read("Sources/PDFCustomApp/DocumentWindow.swift")
    toolbar = read("Sources/PDFCustomApp/ToolbarView.swift")
    sidebar = read("Sources/PDFCustomApp/SidebarView.swift")
    app_model = read("Sources/PDFCustomApp/AppModel.swift")
    app_delegate = read("Sources/PDFCustomApp/AppDelegate.swift")
    verifier = read("Sources/PDFCustomVerifier/main.swift")
    tests = "\n".join(path.read_text() for path in (ROOT / "Tests").rglob("*.swift"))

    require(custom_view, "override func keyDown", "keyboard interception")
    require(custom_view, "override func mouseDragged", "drag interception")
    require(custom_view, "override func scrollWheel", "trackpad scrolling pass-through")
    require(custom_view, "override func magnify", "pinch zoom")
    require(custom_view, "handleSpacebarDown", "temporary spacebar pan")
    require(custom_view, "toolState.activeMode == .pan", "explicit pan mode")
    require(custom_view, "func markup(at point: CGPoint, on page: PDFPage", "annotation hit-testing")
    require(custom_view, "registerBoundsChange", "undoable annotation movement")

    require(document_controller, "viewport?.continuous == true ? .singlePageContinuous : .singlePage", "single-page default")
    require(app_model, "allowsMultipleSelection = true", "multi-file open")
    require(window, "TabBar()", "document tabs")
    require(document_controller, "func toggleFade()", "fade toggle")
    require(document_controller, ".singlePageContinuous", "optional continuous scroll")
    require(document_controller, "displayDirection = .vertical", "vertical display")
    require(read("Sources/PDFCustomApp/Search.swift"), "beginFindString", "PDF search")
    document_controller += read("Sources/PDFCustomApp/DocumentIO.swift")
    document_controller += read("Sources/PDFCustomApp/FlattenedPDFExporter.swift")
    require(document_controller, "write(to:", "save/save-as")
    require(document_controller, "exportFlattenedWithPanel", "flattened export")
    require(document_controller, "confirmSaveBeforeDestructiveAction", "unsaved-change warning")
    require(document_controller, "noteNewRecentDocumentURL", "native recent files")
    require(document_controller, "registerUndoForAddedAnnotation", "undo for added annotations")
    require(document_controller, "registerUndoForRemovedAnnotation", "undo for deleted annotations")
    require(document_controller, "registerStyleChange", "undo for style edits")

    require(annotations, "forType: .highlight", "highlight annotation")
    require(annotations, "forType: .freeText", "text note annotation")
    require(annotations, "forType: .square", "rectangle annotation")
    require(annotations, "forType: .line", "line annotation")
    require(annotations, ".closedArrow", "arrow annotation")
    require(annotations, "forType: .ink", "freehand annotation")
    require(annotations, "deleteSelectedAnnotation", "delete annotation")

    require(window, ".onDrop", "drag-and-drop open")
    require(window, "openDocumentWithPanel", "empty-state open")
    require(toolbar, "TextField(\"Page\"", "go-to-page field")
    require(toolbar, "SearchPanelView", "search UI")
    require(sidebar, ".thumbnail(of:", "thumbnail sidebar")
    require(sidebar, "outlineRoot", "outline sidebar")
    require(app_model, "NSOpenPanel", "File > Open")
    require(app_delegate, "applicationShouldTerminate", "termination warning")
    require(verifier, "V1FeatureManifest.selfCheckReport", "self-check executable")

    require(tests, "spacebarTemporarilyActivatesPanAndRestoresPriorMode", "spacebar pan test")
    require(tests, "defaultShortcutsCoverRequiredV1Actions", "shortcut test")
    require(tests, "preferencesStoreRoundTripsViewerPreferences", "preferences persistence test")
    require(tests, "v1FeatureManifestCoversTheCommittedMVPRequirements", "feature manifest test")

    print("[ok] source audit passed")


if __name__ == "__main__":
    main()
