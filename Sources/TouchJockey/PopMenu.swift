import AppKit
import SwiftUI

/// The app's own pop-up menu at the pointer, in Touch Jockey's look (dark, bright border, the app's font)
/// rather than the system's. Items can open a submenu to the side. Used for the library's buttons,
/// the deck Tag button and right-click on a track.
///
/// It draws in borderless panels that never take focus, so the window behind stays key; the keyboard
/// works through a local monitor: up and down move, right opens a submenu, left closes it, Return
/// picks, Esc closes. Picking an item closes the menu, unless the item `stays`: then the menu and
/// its open submenus stay up and redraw, so several can be ticked in a row.
enum PopMenu {
    struct Item {
        var title: String
        var checked = false
        /// Nil (and no submenu) makes it a greyed-out hint.
        var action: (() -> Void)? = nil
        /// Opens to the side on hover or click.
        var submenu: [Item]? = nil
        /// Picking it runs the action and leaves the menu open, for ticking several in a row.
        var stays = false
        /// Read each time the menu draws, instead of `checked`, so a tick shows as soon as it's picked.
        var isChecked: (() -> Bool)? = nil
        static let separator = Item(title: "-")

        var isSeparator: Bool { title == "-" && action == nil && submenu == nil }
        var isEnabled: Bool { action != nil || submenu != nil }
        var isOn: Bool { isChecked?() ?? checked }
        /// Whether it can show a checkmark, now or after a pick.
        var canCheck: Bool { checked || isChecked != nil }
    }

    /// Opens at the pointer, replacing any menu already open.
    static func show(_ items: [Item], color: Color = TJ.lav) {
        PopMenuController.shared.open(items, color: color, at: NSEvent.mouseLocation)
    }
}

extension View {
    /// Right-click (or Control-click) on this view, instead of a system `.contextMenu`.
    func onRightClick(_ action: @escaping () -> Void) -> some View {
        overlay(RightClickCatcher(action: action))
    }
}

// MARK: - Controller

/// One open menu or submenu.
final class PopMenuLevel: ObservableObject {
    let items: [PopMenu.Item]
    let color: Color
    @Published var highlight: Int?
    /// Rows in the panel's SwiftUI space (top-left origin), to place submenus beside them.
    var rowFrames: [Int: CGRect] = [:]
    var panel: NSPanel?

    init(items: [PopMenu.Item], color: Color) { self.items = items; self.color = color }

    /// The next row up or down that can be picked.
    func step(_ dir: Int) -> Int? {
        let n = items.count
        guard n > 0 else { return nil }
        var i = highlight ?? (dir > 0 ? -1 : n)
        for _ in 0..<n {
            i += dir
            if i < 0 || i >= n { return highlight }
            if items[i].isEnabled { return i }
        }
        return highlight
    }
}

final class PopMenuController {
    static let shared = PopMenuController()
    private var levels: [PopMenuLevel] = []
    private var monitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    var isOpen: Bool { !levels.isEmpty }

    func open(_ items: [PopMenu.Item], color: Color, at point: NSPoint) {
        closeAll()
        let level = PopMenuLevel(items: items, color: color)
        levels = [level]
        place(level, topLeft: point, flipX: { w in point.x - w })
        installMonitors()
    }

    func closeAll() {
        for l in levels { l.panel?.orderOut(nil); l.panel = nil }
        levels = []
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
    }

    /// Closes the submenus below `depth` (0 keeps only the root).
    private func close(below depth: Int) {
        while levels.count > depth + 1 {
            let l = levels.removeLast()
            l.panel?.orderOut(nil); l.panel = nil
        }
    }

    private func depth(of level: PopMenuLevel) -> Int? { levels.firstIndex { $0 === level } }

    // MARK: Pointer

    func hover(_ level: PopMenuLevel, _ i: Int, inside: Bool) {
        guard let d = depth(of: level) else { return }
        let item = level.items[i]
        if inside {
            guard item.isEnabled else { return }
            // Moving onto another row of this menu closes the submenu that belonged to the last one.
            if level.highlight != i { close(below: d) }
            level.highlight = i
            if item.submenu != nil, levels.count == d + 1 { openSubmenu(of: level, row: i) }
            // Back on the row that owns the open submenu: the submenu's own highlight goes.
            else if levels.count > d + 1 { levels[d + 1].highlight = nil }
        } else if level.highlight == i, levels.count == d + 1 {
            // Leaving a row clears it, unless its submenu is open (the row stays lit as its owner).
            level.highlight = nil
        }
    }

    func activate(_ level: PopMenuLevel, _ i: Int) {
        guard let d = depth(of: level) else { return }
        let item = level.items[i]
        if item.submenu != nil {
            if levels.count == d + 1 { level.highlight = i; openSubmenu(of: level, row: i) }
            return
        }
        guard let action = item.action else { return }
        if item.stays {
            action()
            // Every open level draws again, so checkmarks that depend on the change (a submenu's
            // owner row, say) update too.
            for l in levels { l.objectWillChange.send() }
            return
        }
        closeAll()
        // After the panels are gone, so a sheet the action opens comes up cleanly.
        DispatchQueue.main.async { action() }
    }

    private func openSubmenu(of parent: PopMenuLevel, row i: Int) {
        guard let items = parent.items[i].submenu, let pf = parent.panel?.frame else { return }
        let child = PopMenuLevel(items: items, color: parent.color)
        levels.append(child)
        // Line the submenu's first row up with the row that opened it, overlapping the edge a little.
        let rowTop = pf.maxY - (parent.rowFrames[i]?.minY ?? 0)
        let pad = PopMenuView.inset
        place(child, topLeft: NSPoint(x: pf.maxX - 3, y: rowTop + pad), flipX: { w in pf.minX - w + 3 })
    }

    /// Shows a level's panel with its top-left at `topLeft`, kept on screen.
    private func place(_ level: PopMenuLevel, topLeft: NSPoint, flipX: (CGFloat) -> CGFloat) {
        let host = FirstMouseHostingView(rootView: PopMenuView(level: level, ctl: self))
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)

        let screen = NSScreen.screens.first { $0.frame.contains(topLeft) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? NSRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)
        var x = topLeft.x
        if x + size.width > vf.maxX { x = flipX(size.width) }
        x = max(vf.minX, min(x, vf.maxX - size.width))
        var y = topLeft.y - size.height
        if y < vf.minY { y = vf.minY }
        y = min(y, vf.maxY - size.height)

        let panel = NSPanel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = host
        level.panel = panel
        panel.orderFront(nil)
        panel.invalidateShadow()
    }

    // MARK: Dismissal and keys

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let ours: (NSEvent) -> Bool = { [weak self] e in
            guard let self, let w = e.window else { return false }
            return self.levels.contains { $0.panel === w }
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel], handler: { [weak self] e in
            guard let self, self.isOpen, !ours(e) else { return e }
            self.closeAll()
            // A click outside only closes the menu, like a system menu; a right-click goes on to open the next one.
            return e.type == .leftMouseDown ? nil : e
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            self?.closeAll()
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { [weak self] e in
            guard let self, self.isOpen else { return e }
            self.key(e)
            return nil
        }) { monitors.append(m) }
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.closeAll()
        }
    }

    private func key(_ e: NSEvent) {
        guard let level = levels.last else { return }
        let d = levels.count - 1
        switch e.keyCode {
        case 53: closeAll()                                       // Esc
        case 125: level.highlight = level.step(1)                 // down
        case 126: level.highlight = level.step(-1)                // up
        case 124:                                                 // right
            if let i = level.highlight, level.items[i].submenu != nil {
                openSubmenu(of: level, row: i)
                levels.last?.highlight = levels.last?.step(1)
            }
        case 123: if d > 0 { close(below: d - 1) }                // left
        case 36, 76, 49:                                          // Return, Enter, Space
            if let i = level.highlight {
                if level.items[i].submenu != nil {
                    openSubmenu(of: level, row: i)
                    levels.last?.highlight = levels.last?.step(1)
                } else { activate(level, i) }
            }
        default: break
        }
    }
}

// MARK: - Drawing

struct PopMenuView: View {
    /// Space between the border and the rows.
    static let inset: CGFloat = 5

    @ObservedObject var level: PopMenuLevel
    let ctl: PopMenuController

    var body: some View {
        let checks = level.items.contains { $0.canCheck }
        VStack(alignment: .leading, spacing: 1) {
            ForEach(level.items.indices, id: \.self) { i in
                let item = level.items[i]
                if item.isSeparator {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                        .padding(.horizontal, 4).padding(.vertical, 4)
                } else {
                    row(item, i, checks: checks)
                }
            }
            Color.clear.frame(width: 170, height: 0)
        }
        .padding(Self.inset)
        .fixedSize()
        .background(TJ.bg)
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(level.color, lineWidth: 2))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .coordinateSpace(name: "popmenu")
        .preferredColorScheme(.dark)
    }

    private func row(_ item: PopMenu.Item, _ i: Int, checks: Bool) -> some View {
        let lit = level.highlight == i && item.isEnabled
        return HStack(spacing: 7) {
            if checks {
                Image(systemName: "checkmark").font(.tj(10, weight: .heavy))
                    .foregroundColor(level.color).opacity(item.isOn ? 1 : 0)
                    .frame(width: 12)
            }
            Text(item.title)
                .font(.tj(item.isEnabled ? 12.5 : 11.5, weight: item.isEnabled ? .medium : .regular))
                .foregroundColor(item.isEnabled ? .white : TJ.mute)
                .lineLimit(1).fixedSize()
            Spacer(minLength: 14)
            if item.submenu != nil {
                Image(systemName: "chevron.right").font(.tj(9.5, weight: .bold))
                    .foregroundColor(lit ? level.color : TJ.mute)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(lit ? level.color.opacity(0.2) : .clear))
        .background(GeometryReader { g in
            Color.clear.onAppear { level.rowFrames[i] = g.frame(in: .named("popmenu")) }
        })
        .contentShape(Rectangle())
        .onHover { ctl.hover(level, i, inside: $0) }
        .onTapGesture { ctl.activate(level, i) }
    }
}

/// Takes the first click even though its panel never becomes key.
private final class FirstMouseHostingView<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Right-click

/// A transparent view that only claims right-clicks and Control-clicks, so taps, double-clicks
/// and hover still reach the SwiftUI view underneath.
private struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.action = action; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let e = NSApp.currentEvent else { return nil }
            let secondary = e.type == .rightMouseDown || (e.type == .leftMouseDown && e.modifierFlags.contains(.control))
            return secondary ? super.hitTest(point) : nil
        }
        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) { action?() }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
    }
}
