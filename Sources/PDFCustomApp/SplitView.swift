import AppKit
import PDFKit
import SwiftUI

/// The two viewers of a split with a draggable divider between them.
struct SplitPanes: View {
    @EnvironmentObject private var appModel: AppModel
    let split: DocumentSplit
    /// The left side's share of the width, kept across launches.
    @AppStorage("splitFraction") private var fraction = 0.5
    @State private var dragWidth: CGFloat?
    static let handleWidth: CGFloat = 7
    static let minimumPane: CGFloat = 240

    var body: some View {
        GeometryReader { geometry in
            let usable = max(0, geometry.size.width - Self.handleWidth)
            let minimum = min(Self.minimumPane, usable / 2)
            let leftWidth = dragWidth ?? min(max((usable * fraction).rounded(), minimum), usable - minimum)
            HStack(spacing: 0) {
                pane(split.left)
                    .frame(width: leftWidth)
                SidebarDivider(width: leftWidth, limits: minimum...(usable - minimum), reset: (usable / 2).rounded()) { width, finished in
                    if finished {
                        fraction = usable > 0 ? width / usable : 0.5
                        dragWidth = nil
                        appModel.controller.focusViewer()
                    } else {
                        dragWidth = width
                    }
                }
                .frame(width: Self.handleWidth)
                .frame(maxHeight: .infinity)
                .help("Drag to resize the two sides. Double-click for equal halves.")
                pane(split.right)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func pane(_ pane: Pane) -> some View {
        PDFViewerRepresentable(controller: pane.tab, slot: pane.slot)
            .id(PaneID(tab: ObjectIdentifier(pane.tab), slot: pane.slot))
            .overlay(alignment: .top) {
                // Marks the side the toolbar, sidebar and keys act on.
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .opacity(split.active == pane ? 1 : 0)
                    .allowsHitTesting(false)
            }
    }
}

private struct PaneID: Hashable {
    let tab: ObjectIdentifier
    let slot: Int
}

/// Makes one side of a split follow the other's scrolling, zoom and page turns. Each change
/// is applied as a difference, so two sides on different pages or at different zooms keep
/// their offset: page 3 beside page 40 stays 37 pages apart.
@MainActor final class PaneLink: NSObject {
    private weak var first: CustomPDFView?
    private weak var second: CustomPDFView?
    private struct State: Equatable {
        var page: Int
        var scale: CGFloat
        var origin: CGPoint
    }
    private var states = [ObjectIdentifier: State]()
    private var applying = false

    var isBound: Bool { first != nil && second != nil }

    func bind(_ a: CustomPDFView, _ b: CustomPDFView) {
        if a === first && b === second { return }
        unbind()
        first = a
        second = b
        let center = NotificationCenter.default
        for view in [a, b] {
            center.addObserver(self, selector: #selector(viewChanged(_:)), name: .PDFViewScaleChanged, object: view)
            center.addObserver(self, selector: #selector(viewChanged(_:)), name: .PDFViewPageChanged, object: view)
            if let clip = view.pdfScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(viewChanged(_:)), name: NSView.boundsDidChangeNotification, object: clip)
            }
            states[ObjectIdentifier(view)] = state(of: view)
        }
    }

    func unbind() {
        NotificationCenter.default.removeObserver(self)
        first = nil
        second = nil
        states = [:]
    }

    private func state(of view: CustomPDFView) -> State? {
        guard let document = view.document, let page = view.currentPage,
              let clip = view.pdfScrollView?.contentView else { return nil }
        return State(page: document.index(for: page), scale: view.scaleFactor, origin: clip.bounds.origin)
    }

    @objc private func viewChanged(_ note: Notification) {
        guard !applying, let first, let second else { return }
        let object = note.object as AnyObject?
        if object === first || object === first.pdfScrollView?.contentView {
            follow(first, with: second)
        } else if object === second || object === second.pdfScrollView?.contentView {
            follow(second, with: first)
        }
    }

    private func follow(_ source: CustomPDFView, with target: CustomPDFView) {
        guard let now = state(of: source) else { return }
        let key = ObjectIdentifier(source)
        guard let before = states[key] else { states[key] = now; return }
        states[key] = now
        guard now != before else { return }
        applying = true
        defer {
            applying = false
            states[ObjectIdentifier(target)] = state(of: target)
        }
        let continuous = source.displayMode == .singlePageContinuous || source.displayMode == .twoUpContinuous
        if !continuous && now.page != before.page {
            guard let document = target.document, let current = target.currentPage, document.pageCount > 0 else { return }
            let index = min(max(document.index(for: current) + now.page - before.page, 0), document.pageCount - 1)
            if let page = document.page(at: index), page !== current {
                target.cancelInitialPositioning()
                target.jump(to: page)
                target.withController { $0.refreshCurrentPageIndex() }
            }
        } else if abs(now.scale / max(before.scale, 0.0001) - 1) > 0.0001 {
            target.cancelInitialPositioning()
            target.withController { $0.leaveFitMode() }
            let scale = target.scaleFactor * now.scale / before.scale
            target.scaleFactor = min(max(scale, target.minScaleFactor), target.maxScaleFactor)
        } else if let scroll = target.pdfScrollView {
            let clip = scroll.contentView
            var rect = clip.bounds
            rect.origin.x += now.origin.x - before.origin.x
            rect.origin.y += now.origin.y - before.origin.y
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            scroll.reflectScrolledClipView(clip)
            target.withController { $0.refreshCurrentPageIndex() }
        }
    }
}
