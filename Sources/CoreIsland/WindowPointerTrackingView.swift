import AppKit
import SwiftUI

struct WindowPointerTrackingView: NSViewRepresentable {
    let cursor: NSCursor
    let onBegan: (NSPoint) -> Void
    let onChanged: (NSPoint) -> Void
    let onEnded: (NSPoint) -> Void
    let onClicked: () -> Void

    func makeNSView(context: Context) -> PointerView {
        PointerView(
            cursor: cursor,
            onBegan: onBegan,
            onChanged: onChanged,
            onEnded: onEnded,
            onClicked: onClicked
        )
    }

    func updateNSView(_ view: PointerView, context: Context) {
        view.cursor = cursor
        view.onBegan = onBegan
        view.onChanged = onChanged
        view.onEnded = onEnded
        view.onClicked = onClicked
        view.window?.invalidateCursorRects(for: view)
    }

    final class PointerView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        private var dragStart: NSPoint?
        private var hasDragged = false

        var cursor: NSCursor
        var onBegan: (NSPoint) -> Void
        var onChanged: (NSPoint) -> Void
        var onEnded: (NSPoint) -> Void
        var onClicked: () -> Void

        init(
            cursor: NSCursor,
            onBegan: @escaping (NSPoint) -> Void,
            onChanged: @escaping (NSPoint) -> Void,
            onEnded: @escaping (NSPoint) -> Void,
            onClicked: @escaping () -> Void
        ) {
            self.cursor = cursor
            self.onBegan = onBegan
            self.onChanged = onChanged
            self.onEnded = onEnded
            self.onClicked = onClicked
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        override func mouseDown(with event: NSEvent) {
            cursor.set()
            let point = NSEvent.mouseLocation
            dragStart = point
            hasDragged = false
            onBegan(point)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragStart else { return }
            let point = NSEvent.mouseLocation
            hasDragged = hasDragged || hypot(point.x - dragStart.x, point.y - dragStart.y) >= 4
            if hasDragged { onChanged(point) }
        }

        override func mouseUp(with event: NSEvent) {
            guard dragStart != nil else { return }
            cursor.set()
            let wasClick = !hasDragged
            dragStart = nil
            hasDragged = false
            onEnded(NSEvent.mouseLocation)
            if wasClick { onClicked() }
        }
    }
}
