import AppKit

final class MarkdownDocumentController: NSDocumentController {
    private final class TabGroup {
        var tabs: [EditorWindowController]
        var selected: EditorWindowController

        init(_ editor: EditorWindowController) {
            tabs = [editor]
            selected = editor
        }
    }

    private var groups: [TabGroup] = []
    private weak var lastPresentedWindow: NSWindow?

    override func openDocument(withContentsOf url: URL, display displayDocument: Bool,
                               completionHandler: @escaping (NSDocument?, Bool, Error?) -> Void) {
        let anchor = activeEditorWindow
        let emptyTab = displayDocument ? anchor.flatMap(replaceableDocument(in:)) : nil
        super.openDocument(withContentsOf: url, display: false) { [weak self, weak anchor, weak emptyTab] document, wasOpen, error in
            if displayDocument, let self, let document {
                self.showDocument(document, near: anchor, replacing: emptyTab)
                if !wasOpen { self.noteNewRecentDocument(document) }
            }
            completionHandler(document, wasOpen, error)
        }
    }

    override func openUntitledDocumentAndDisplay(_ displayDocument: Bool) throws -> NSDocument {
        let anchor = activeEditorWindow
        let document = try super.openUntitledDocumentAndDisplay(false)
        if displayDocument { showDocument(document, near: anchor, replacing: nil) }
        return document
    }

    private var activeEditorWindow: NSWindow? {
        managedWindow(NSApp.keyWindow) ??
            managedWindow(NSApp.mainWindow) ??
            managedWindow(lastPresentedWindow) ??
            managedWindow(currentDocument?.windowControllers.first?.window) ??
            NSApp.orderedWindows.lazy.compactMap { self.managedWindow($0) }.first
    }

    private func showDocument(_ document: NSDocument, near requestWindow: NSWindow?,
                              replacing emptyTab: MarkdownDocument?) {
        if document.windowControllers.isEmpty {
            document.makeWindowControllers()
            if let editor = document.windowControllers.first as? EditorWindowController,
               let anchor = tabAnchor(for: requestWindow),
               let anchorEditor = anchor.windowController as? EditorWindowController, anchorEditor !== editor {
                let group = group(for: anchorEditor) ?? makeGroup(anchorEditor)
                let index = group.tabs.firstIndex { $0 === anchorEditor } ?? (group.tabs.count - 1)
                group.tabs.insert(editor, at: index + 1)
                let emptyDocument = replaceableDocument(in: anchor) === emptyTab ? emptyTab : nil
                select(editor, in: group, bringForward: true) { emptyDocument?.close() }
                return
            }
        }
        document.showWindows()
    }

    private func tabAnchor(for requestWindow: NSWindow?) -> NSWindow? {
        managedWindow(requestWindow) ?? activeEditorWindow
    }

    private func managedWindow(_ window: NSWindow?) -> NSWindow? {
        guard let window, let editor = window.windowController as? EditorWindowController,
              let document = editor.document as? MarkdownDocument,
              documents.contains(where: { $0 === document }) else { return nil }
        return group(for: editor)?.selected.window ?? window
    }

    private func replaceableDocument(in window: NSWindow) -> MarkdownDocument? {
        guard window.attachedSheet == nil,
              let document = window.windowController?.document as? MarkdownDocument,
              !document.isDocumentEdited,
              document.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return document
    }

    private func group(for editor: EditorWindowController) -> TabGroup? {
        groups.first { $0.tabs.contains { $0 === editor } }
    }

    private func makeGroup(_ editor: EditorWindowController) -> TabGroup {
        let group = TabGroup(editor)
        groups.append(group)
        return group
    }

    func reveal(_ editor: EditorWindowController) {
        let group = group(for: editor) ?? makeGroup(editor)
        select(editor, in: group, bringForward: true)
    }

    private func select(_ editor: EditorWindowController, in group: TabGroup, bringForward: Bool = false,
                        then completion: (() -> Void)? = nil) {
        let previous = group.selected
        if previous !== editor {
            guard previous.window?.attachedSheet == nil, previous.passVisibleWindow(to: editor) else { return }
            editor.matchSidebar(of: previous)
            group.selected = editor
        }
        updateTabBar(in: group)
        if previous !== editor { editor.matchTabBarScroll(of: previous) }
        editor.window?.isExcludedFromWindowsMenu = false
        editor.presentWindow(bringForward: bringForward)
        lastPresentedWindow = editor.window
        completion?()
    }

    func selectTab(_ index: Int, from editor: EditorWindowController) {
        guard let group = group(for: editor), group.tabs.indices.contains(index) else { return }
        select(group.tabs[index], in: group)
    }

    func cycleTabs(from editor: EditorWindowController, by offset: Int) {
        guard let group = group(for: editor),
              let index = group.tabs.firstIndex(where: { $0 === group.selected }) else { return }
        selectTab((index + group.tabs.count + offset) % group.tabs.count, from: editor)
    }

    func reorderTab(_ index: Int, to destination: Int, from editor: EditorWindowController) {
        guard let group = group(for: editor), group.tabs.indices.contains(index),
              group.tabs.indices.contains(destination) else { return }
        let tab = group.tabs.remove(at: index)
        group.tabs.insert(tab, at: destination)
        updateTabBar(in: group)
    }

    func closeTab(_ index: Int, from editor: EditorWindowController) {
        guard let group = group(for: editor), group.tabs.indices.contains(index) else { return }
        let tab = group.tabs[index]
        if tab !== group.selected, let document = tab.document as? MarkdownDocument, !document.isDocumentEdited {
            document.close()
        } else {
            select(tab, in: group) { tab.window?.performClose(nil) }
        }
    }

    func canDetachTab(from editor: EditorWindowController) -> Bool {
        (group(for: editor)?.tabs.count ?? 0) > 1
    }

    func detachTab(_ index: Int? = nil, from editor: EditorWindowController, at point: NSPoint? = nil) {
        guard let group = group(for: editor), group.tabs.count > 1,
              let index = index ?? group.tabs.firstIndex(where: { $0 === editor }),
              group.tabs.indices.contains(index) else { return }
        let tab = group.tabs[index]
        if group.selected.leaveFullScreenIfNeeded(then: { [weak self, weak editor, weak tab] in
            guard let self, let editor, let tab,
                  let index = self.group(for: editor)?.tabs.firstIndex(where: { $0 === tab }) else { return }
            self.detachTab(index, from: editor, at: point)
        }) { return }
        let previous = group.selected
        let frame = previous.window?.frame
        if previous === tab {
            let nextIndex = index + 1 < group.tabs.count ? index + 1 : index - 1
            select(group.tabs[nextIndex], in: group)
            guard group.selected !== tab else { return }
        }
        remove(tab, from: group, frame: frame)
        if let window = tab.window, let frame {
            tab.matchSidebar(of: previous)
            let origin = point.map { NSPoint(x: $0.x - min(140, frame.width / 2), y: $0.y - frame.height + 16) }
                ?? NSPoint(x: frame.minX + 24, y: frame.minY - 24)
            let screen = NSScreen.screens.first { $0.frame.contains(point ?? origin) } ?? window.screen
            let proposed = NSRect(origin: origin, size: frame.size)
            window.setFrame(screen.map { window.constrainFrameRect(proposed, to: $0) } ?? proposed, display: false)
        }
        select(tab, in: makeGroup(tab))
    }

    func windowWillClose(_ editor: EditorWindowController, frame: NSRect) {
        guard let group = group(for: editor) else { return }
        remove(editor, from: group, frame: frame)
    }

    private func remove(_ editor: EditorWindowController, from group: TabGroup, frame: NSRect?) {
        guard let index = group.tabs.firstIndex(where: { $0 === editor }) else { return }
        group.tabs.remove(at: index)
        if group.tabs.isEmpty {
            groups.removeAll { $0 === group }
        } else if group.selected === editor {
            let next = group.tabs[min(index, group.tabs.count - 1)]
            if let frame { next.window?.setFrame(frame, display: false) }
            next.matchSidebar(of: editor)
            group.selected = next
            select(next, in: group)
        } else {
            updateTabBar(in: group)
        }
    }

    func tabTitleChanged(_ editor: EditorWindowController) {
        if let group = group(for: editor) { updateTabBar(in: group) }
    }

    func windowBecameActive(_ editor: EditorWindowController) {
        lastPresentedWindow = editor.window
    }

    private func updateTabBar(in group: TabGroup) {
        let tabs = group.tabs.map(\.tabDescriptor)
        let selected = group.tabs.firstIndex { $0 === group.selected } ?? 0
        group.selected.showTabs(tabs, selected: selected)
    }
}
