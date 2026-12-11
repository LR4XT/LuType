import AppKit

final class EditorWindowController: NSWindowController, NSTextViewDelegate, NSTextStorageDelegate {
    private weak var markdownDocument: MarkdownDocument?
    private let source = MarkdownEditorView.makeScrollView()
    private let preview = MarkdownEditorView.makeScrollView()
    private let split = EditorSplitController()
    private let tabBar = EditorTabBar()
    private var tabBarHeight: NSLayoutConstraint?
    private let divider = SidebarDivider()
    private lazy var workspace = makeContent()
    private var sidebarConstraint: NSLayoutConstraint?
    private var sidebarGap: NSLayoutConstraint?
    private var fullWidthEditor: NSLayoutConstraint?
    private var sidebarWidth = EditorSettings.sidebarWidth
    private var sidebarVisible = true
    private let navigation = NavigationSidebar()
    private final class EditorWindow: NSWindow {
        var frameBeforeFullScreen: NSRect?
        private(set) weak var selectedWorkspace: NSViewController?

        func showWorkspace(_ workspace: NSViewController) {
            guard let host = contentViewController, selectedWorkspace !== workspace else { return }
            if workspace.parent !== host {
                (workspace.view.window as? EditorWindow)?.removeWorkspace(workspace)
                workspace.view.removeFromSuperview()
                workspace.removeFromParent()
                host.addChild(workspace)
                workspace.view.frame = host.view.bounds
                workspace.view.autoresizingMask = [.width, .height]
                host.view.addSubview(workspace.view)
            }
            selectedWorkspace?.view.isHidden = true
            selectedWorkspace = workspace
            workspace.view.isHidden = false
        }

        func removeWorkspace(_ workspace: NSViewController) {
            guard workspace.parent === contentViewController else { return }
            if selectedWorkspace === workspace { selectedWorkspace = nil }
            workspace.view.removeFromSuperview()
            workspace.removeFromParent()
        }
    }

    private final class EditorSplitController: NSSplitViewController {
        override func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect,
                                forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int) -> NSRect {
            let rect = super.splitView(splitView, effectiveRect: proposedEffectiveRect,
                                       forDrawnRect: drawnRect, ofDividerAt: dividerIndex)
            guard !rect.isEmpty else { return rect }
            return rect.insetBy(dx: -4, dy: 0)
        }
    }

    private final class SidebarDivider: NSView {
        var resize: ((CGFloat) -> Void)?
        private var lastX: CGFloat = 0

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func draw(_ dirtyRect: NSRect) {
            EditorPalette.rule.setFill()
            NSRect(x: floor(bounds.midX), y: bounds.minY, width: 1, height: bounds.height).fill()
        }

        override func mouseDown(with event: NSEvent) {
            lastX = event.locationInWindow.x
        }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            resize?(x - lastX)
            lastX = x
        }

        override func accessibilityPerformIncrement() -> Bool {
            resize?(12)
            return true
        }

        override func accessibilityPerformDecrement() -> Bool {
            resize?(-12)
            return true
        }
    }

    private final class WindowActivityBadge: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private let inactiveBadge = WindowActivityBadge(title: "未激活 ×", target: nil, action: nil)
    private var hasShownWindow = false
    private var afterFullScreenExit: (() -> Void)?
    private weak var tabFirstResponder: NSView?
    private var dismissedInactiveBadge = false
    private(set) var displayMode = EditorSettings.defaultMode
    private var headings: [MarkdownHeading] = []
    private var sourceHeadingOffsets: [Int: Int] = [:]
    private var previewHeadingOffsets: [Int: Int] = [:]
    private var isJumping = false
    private let inlineDisplay = InlineMarkdownDisplay()
    private var parsed = AttributedString()
    private var parsedSource = ""
    private var codeBlocks: [MarkdownCodeBlock] = []
    private var mediaDocumentURL: URL?
    private var styledLine: NSRange?
    private var wasStyled = false
    private(set) var focusEnabled = false
    private(set) var typewriterEnabled = false
    private var pendingPreview: DispatchWorkItem?
    private var pendingAssets: [MarkdownAsset] = []

    private var sourceText: MarkdownEditorView { source.documentView as! MarkdownEditorView }
    private var previewText: MarkdownEditorView { preview.documentView as! MarkdownEditorView }
    private var documentController: MarkdownDocumentController? {
        NSDocumentController.shared as? MarkdownDocumentController
    }

    init(document: MarkdownDocument) {
        markdownDocument = document
        let window = EditorWindow(
            contentRect: NSRect(origin: .zero, size: EditorSettings.defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init(window: window)
        shouldCascadeWindows = false
        window.minSize = NSSize(width: 540, height: 320)
        window.tabbingMode = .disallowed
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = false
        window.backgroundColor = EditorPalette.paper
        configureTextViews()
        navigation.documentDirectory = { [weak document] in document?.fileURL?.deletingLastPathComponent() }
        navigation.jumpToLine = { [weak self] in self?.jump(to: $0) }
        navigation.openDocument = { url, folder, query in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, wasOpen, error in
                if let error {
                    NSApp.presentError(error)
                    return
                }
                guard let editor = document?.windowControllers.first as? EditorWindowController else { return }
                editor.navigation.useWorkspace(folder)
                if !wasOpen { editor.showFiles() }
                if let query { editor.revealSearchMatch(query) }
            }
        }
        let host = NSViewController()
        host.view = NSView()
        window.contentViewController = host
        window.showWorkspace(workspace)
        reloadDocument()
        setDisplayMode(displayMode)
        if let screen = window.screen ?? NSScreen.main {
            let preferred = EditorSettings.windowSize
            let available = window.contentRect(forFrameRect: screen.visibleFrame).size
            window.setContentSize(NSSize(width: min(preferred.width, available.width),
                                         height: min(preferred.height, available.height)))
        }
        window.center()
        window.initialFirstResponder = displayMode == 2 ? previewText : sourceText
        observeWindow(window)
        for scrollView in [source, preview] {
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(updateOutlinePosition),
                                                   name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }
    }

    private func observeWindow(_ window: NSWindow) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameActive),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(updateWindowActivity),
                                               name: NSWindow.didResignKeyNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(restoreSidebarWidth),
                                               name: NSWindow.didResizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(rememberSizeBeforeFullScreen),
                                               name: NSWindow.willEnterFullScreenNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(clearSizeBeforeFullScreen),
                                               name: NSWindow.didExitFullScreenNotification, object: window)
    }

    required init?(coder: NSCoder) {
        fatalError("LuType builds document windows programmatically.")
    }

    @objc func saveWindowSize() {
        guard let window = window as? EditorWindow else { return }
        EditorSettings.windowSize = window.contentRect(forFrameRect: window.frameBeforeFullScreen ?? window.frame).size
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? EditorWindow else { return }
        if window.isVisible || window.isMiniaturized { saveWindowSize() }
        afterFullScreenExit = nil
        (workspace.view.window as? EditorWindow)?.removeWorkspace(workspace)
        documentController?.windowWillClose(self, frame: window.frameBeforeFullScreen ?? window.frame)
    }

    @objc private func rememberSizeBeforeFullScreen() {
        if let window = window as? EditorWindow { window.frameBeforeFullScreen = window.frame }
    }

    @objc private func clearSizeBeforeFullScreen() {
        (window as? EditorWindow)?.frameBeforeFullScreen = nil
        let action = afterFullScreenExit
        afterFullScreenExit = nil
        if let action { DispatchQueue.main.async(execute: action) }
    }

    func leaveFullScreenIfNeeded(then action: @escaping () -> Void) -> Bool {
        guard let window, window.styleMask.contains(.fullScreen) || afterFullScreenExit != nil else { return false }
        let shouldExit = afterFullScreenExit == nil
        afterFullScreenExit = action
        if shouldExit { window.toggleFullScreen(nil) }
        return true
    }

    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        let title = documentTitle(displayName)
        return markdownDocument?.isDocumentEdited == true ? "\(title) — 已编辑" : title
    }

    private func documentTitle(_ displayName: String) -> String {
        let file = markdownDocument?.fileURL
        return file?.lastPathComponent == displayName
            ? (file?.deletingPathExtension().lastPathComponent ?? displayName)
            : displayName
    }

    var tabDescriptor: EditorTabBar.Tab {
        EditorTabBar.Tab(title: documentTitle(markdownDocument?.displayName ?? window?.title ?? "未命名"),
                         edited: markdownDocument?.isDocumentEdited == true)
    }

    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        documentController?.tabTitleChanged(self)
    }

    override func showWindow(_ sender: Any?) {
        if let documentController { documentController.reveal(self) }
        else { presentWindow() }
    }

    func presentWindow(bringForward: Bool = true) {
        guard let window = window as? EditorWindow else { return }
        let hadWorkspace = window.selectedWorkspace === workspace
        window.showWorkspace(workspace)
        if !hadWorkspace {
            let responder = tabFirstResponder?.window === window ? tabFirstResponder : nil
            window.initialFirstResponder = responder ?? (displayMode == 2 ? previewText : sourceText)
            window.makeFirstResponder(window.initialFirstResponder)
            for view in [sourceText, previewText] where !view.htmlRows.isEmpty { view.needsLayout = true }
            super.synchronizeWindowTitleWithDocumentName()
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        let wasVisible = window.isVisible
        if !wasVisible {
            super.showWindow(nil)
        }
        if !wasVisible || (bringForward && !window.isKeyWindow) {
            window.makeKeyAndOrderFront(nil)
        }
        updateWindowActivity()
        guard !hasShownWindow else { return }
        hasShownWindow = true
        window.contentView?.layoutSubtreeIfNeeded()
        restoreSidebarWidth()
        for scrollView in [source, preview] {
            let clip = scrollView.contentView
            clip.scroll(to: .zero)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    func passVisibleWindow(to next: EditorWindowController) -> Bool {
        guard afterFullScreenExit == nil, let visible = window as? EditorWindow,
              let parked = next.window as? EditorWindow else { return false }
        if let responder = visible.firstResponder as? NSView, responder.isDescendant(of: workspace.view) {
            tabFirstResponder = responder
        }
        sourceText.preservesSyntaxOnResign = true
        defer { sourceText.preservesSyntaxOnResign = false }
        guard visible.makeFirstResponder(nil) else { return false }
        visible.initialFirstResponder = nil
        parked.initialFirstResponder = nil
        // Keep each tab's editor and WebKit views mounted in the visible window.
        // NSWindowController carries its content controller to any newly assigned window.
        let visibleHost = visible.contentViewController
        let parkedHost = parked.contentViewController
        NotificationCenter.default.removeObserver(self, name: nil, object: visible)
        NotificationCenter.default.removeObserver(next, name: nil, object: parked)
        window = nil
        next.window = nil
        contentViewController = parkedHost
        next.contentViewController = visibleHost
        window = parked
        next.window = visible
        observeWindow(parked)
        next.observeWindow(visible)
        parked.isExcludedFromWindowsMenu = true
        return true
    }

    func documentLocationChanged() {
        navigation.documentLocationChanged()
        refreshPreview()
        documentController?.tabTitleChanged(self)
    }

    private func revealSearchMatch(_ query: String) {
        let match = (sourceText.string as NSString).localizedStandardRange(of: query)
        guard match.location != NSNotFound else { return }
        if displayMode == 2 { setDisplayMode(3) }
        sourceText.setSelectedRange(match)
        window?.makeFirstResponder(sourceText)
        scroll(sourceText, to: match.location)
    }

    func reloadDocument() {
        sourceText.string = markdownDocument?.markdown ?? ""
        refreshPreview()
    }

    func textStorage(
        _ textStorage: NSTextStorage,
        didProcessEditing editedMask: NSTextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        markdownDocument?.markdown = textStorage.string
        pendingPreview?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refreshPreview() }
        pendingPreview = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150), execute: work)
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        markdownDocument?.undoManager
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if sourceText.string == parsedSource { updateInlineStyle() }
        centerInsertionPoint()
    }

    private func configureTextViews() {
        sourceText.isRichText = false
        sourceText.importsGraphics = false
        sourceText.allowsUndo = true
        sourceText.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        sourceText.textColor = .labelColor
        sourceText.insertionPointColor = .labelColor
        sourceText.textContainerInset = NSSize(width: 30, height: 45)
        sourceText.textContainer?.lineFragmentPadding = 0
        sourceText.backgroundColor = EditorPalette.paper
        sourceText.linkTextAttributes = [.foregroundColor: EditorPalette.link,
                                         .underlineStyle: NSUnderlineStyle.single.rawValue]
        sourceText.codeAction = { [weak self] block, copy, point in
            guard let self, let current = self.currentCodeBlocks.first(where: { $0.range.location == block.range.location })
            else { return }
            if copy { self.copyCode(current) } else { self.showLanguages(for: current, at: point) }
        }
        sourceText.syntaxVisibilityDidChange = { [weak self] in self?.updateInlineStyle(force: true) }
        sourceText.isAutomaticQuoteSubstitutionEnabled = false
        sourceText.isAutomaticDashSubstitutionEnabled = false
        sourceText.isAutomaticTextReplacementEnabled = false
        sourceText.isAutomaticSpellingCorrectionEnabled = false
        sourceText.usesFindBar = true
        sourceText.setAccessibilityLabel("Markdown 编辑区")
        sourceText.delegate = self
        sourceText.textStorage?.delegate = self
        sourceText.layoutManager?.delegate = inlineDisplay
        sourceText.htmlRowSpacing = MarkdownHTMLEmbed.spacing

        previewText.isEditable = false
        previewText.isSelectable = true
        previewText.textContainerInset = NSSize(width: 30, height: 45)
        previewText.textContainer?.lineFragmentPadding = 0
        previewText.backgroundColor = EditorPalette.paper
        for view in [sourceText, previewText] {
            view.pasteAssets = { [weak self] pasteboard in
                self?.pasteAssets(from: pasteboard) ?? false
            }
        }
        for scrollView in [source, preview] {
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentView.clipsToBounds = true
            scrollView.scrollerStyle = .overlay
            scrollView.autohidesScrollers = true
            scrollView.backgroundColor = EditorPalette.paper
        }
        previewText.setAccessibilityLabel("Markdown 预览")
        previewText.linkTextAttributes = [.foregroundColor: EditorPalette.link, .underlineStyle: NSUnderlineStyle.single.rawValue]
    }

    private func makeContent() -> NSViewController {
        let root = NSViewController()
        root.view = NSView()
        root.addChild(navigation)
        root.addChild(split)
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin

        for scrollView in [source, preview] {
            let controller = NSViewController()
            controller.view = scrollView
            let item = NSSplitViewItem(viewController: controller)
            item.minimumThickness = 110
            item.canCollapse = true
            split.addSplitViewItem(item)
        }

        let sidebar = navigation.view
        let splitView = split.view
        splitView.clipsToBounds = true
        for pane in [sidebar, splitView, divider, tabBar] {
            pane.translatesAutoresizingMaskIntoConstraints = false
            root.view.addSubview(pane)
        }
        let sidebarWidthConstraint = sidebar.widthAnchor.constraint(equalToConstant: sidebarWidth)
        sidebarConstraint = sidebarWidthConstraint
        let bodyLeading = splitView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1)
        sidebarGap = bodyLeading
        fullWidthEditor = splitView.leadingAnchor.constraint(equalTo: root.view.leadingAnchor)
        let tabBarHeight = tabBar.heightAnchor.constraint(equalToConstant: 0)
        self.tabBarHeight = tabBarHeight
        tabBar.isHidden = true
        tabBar.onSelect = { [weak self] index in
            guard let self else { return }
            self.documentController?.selectTab(index, from: self)
        }
        tabBar.onClose = { [weak self] index in
            guard let self else { return }
            self.documentController?.closeTab(index, from: self)
        }
        tabBar.onDetach = { [weak self] index, point in
            guard let self else { return }
            self.documentController?.detachTab(index, from: self, at: point)
        }
        tabBar.onReorder = { [weak self] index, destination in
            guard let self else { return }
            self.documentController?.reorderTab(index, to: destination, from: self)
        }
        tabBar.onNewTab = { NSDocumentController.shared.newDocument(nil) }
        divider.setAccessibilityElement(true)
        divider.setAccessibilityRole(.splitter)
        divider.setAccessibilityLabel("调整侧栏宽度")
        divider.resize = { [weak self] delta in
            guard let self, let current = self.sidebarConstraint?.constant else { return }
            self.sidebarWidth = self.clampedSidebarWidth(current + delta)
            EditorSettings.sidebarWidth = self.sidebarWidth
            self.restoreSidebarWidth()
            self.window?.contentView?.layoutSubtreeIfNeeded()
        }

        inactiveBadge.isBordered = false
        inactiveBadge.wantsLayer = true
        inactiveBadge.layer?.cornerRadius = 5
        inactiveBadge.layer?.backgroundColor = NSColor.gray.withAlphaComponent(0.52).cgColor
        inactiveBadge.font = .systemFont(ofSize: 12)
        inactiveBadge.toolTip = "此文稿窗口当前未激活。点按可隐藏提示。"
        inactiveBadge.setAccessibilityLabel("隐藏窗口未激活提示")
        inactiveBadge.target = self
        inactiveBadge.action = #selector(dismissInactiveBadge)
        inactiveBadge.isHidden = true
        inactiveBadge.translatesAutoresizingMaskIntoConstraints = false
        root.view.addSubview(inactiveBadge)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.view.safeAreaLayoutGuide.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: splitView.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: splitView.trailingAnchor),
            tabBarHeight,
            splitView.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            bodyLeading,
            sidebarWidthConstraint,
            sidebar.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: root.view.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 11),
            divider.centerXAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 0.5),
            divider.topAnchor.constraint(equalTo: root.view.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
            splitView.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
            inactiveBadge.trailingAnchor.constraint(equalTo: root.view.trailingAnchor, constant: -9),
            inactiveBadge.bottomAnchor.constraint(equalTo: root.view.bottomAnchor, constant: -8),
            inactiveBadge.widthAnchor.constraint(equalToConstant: 58),
            inactiveBadge.heightAnchor.constraint(equalToConstant: 19)
        ])

        return root
    }

    func showTabs(_ tabs: [EditorTabBar.Tab], selected: Int) {
        let hidden = tabs.count <= 1
        if tabBar.isHidden != hidden {
            tabBar.isHidden = hidden
            tabBarHeight?.constant = hidden ? 0 : EditorTabBar.height
            let inset = NSSize(width: 30, height: hidden ? 45 : 22)
            sourceText.textContainerInset = inset
            previewText.textContainerInset = inset
        }
        if !hidden { tabBar.update(tabs, selected: selected) }
    }

    func matchSidebar(of editor: EditorWindowController) {
        guard sidebarWidth != editor.sidebarWidth || sidebarVisible != editor.sidebarVisible else { return }
        sidebarWidth = editor.sidebarWidth
        setSidebarVisible(editor.sidebarVisible)
        restoreSidebarWidth()
    }

    func matchTabBarScroll(of editor: EditorWindowController) {
        tabBar.inheritScrollPosition(from: editor.tabBar)
    }

    @objc func toggleNavigation() {
        setSidebarVisible(!sidebarVisible)
    }

    func showFolderSearch() {
        setSidebarVisible(true)
        navigation.showFiles(searching: true)
    }

    private var currentCodeBlocks: [MarkdownCodeBlock] {
        if sourceText.string == parsedSource { return codeBlocks }
        let current = sourceText.string
        return MarkdownCodeBlock.blocks(in: current, parsed: MarkdownAnalysis.parse(current))
    }

    private var selectedCodeBlock: MarkdownCodeBlock? {
        let location = sourceText.selectedRange().location
        return currentCodeBlocks.first { NSLocationInRange(location, $0.range) ||
            (location == NSMaxRange($0.body) && location == (sourceText.string as NSString).length) }
    }

    var canCopyCode: Bool { displayMode != 2 && selectedCodeBlock != nil }
    var canSelectCodeLanguage: Bool { displayMode != 2 && selectedCodeBlock?.languageRange != nil }

    func copySelectedCode() {
        if let block = selectedCodeBlock { copyCode(block) }
    }

    private func copyCode(_ block: MarkdownCodeBlock) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(block.code, forType: .string)
    }

    func selectCodeLanguage(_ language: CodeLanguage) {
        if let block = selectedCodeBlock { replaceCodeLanguage(language, for: block) }
    }

    private func showLanguages(for block: MarkdownCodeBlock, at point: NSPoint) {
        guard let range = block.languageRange else { return }
        let menu = NSMenu(title: "代码语言")
        for language in CodeLanguage.allCases {
            let item = NSMenuItem(title: language.title, action: #selector(clickCodeLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.rawValue
            item.tag = range.location
            item.state = language == block.language ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: point, in: sourceText)
    }

    @objc private func clickCodeLanguage(_ item: NSMenuItem) {
        guard let tag = item.representedObject as? String, let language = CodeLanguage(rawValue: tag),
              let block = currentCodeBlocks.first(where: { $0.languageRange?.location == item.tag }) else { return }
        replaceCodeLanguage(language, for: block)
    }

    private func replaceCodeLanguage(_ language: CodeLanguage, for block: MarkdownCodeBlock) {
        guard let range = block.languageRange, block.languageTag != language.rawValue else { return }
        let selection = sourceText.selectedRange()
        sourceText.breakUndoCoalescing()
        sourceText.insertText(language.rawValue, replacementRange: range)
        let delta = language.rawValue.utf16.count - range.length
        let target = selection.location >= NSMaxRange(range) ? selection.location + delta : selection.location
        let length = (sourceText.string as NSString).length
        let location = min(target, length)
        sourceText.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
        sourceText.breakUndoCoalescing()
        refreshPreview()
    }

    func textView(_ textView: NSTextView, doCommandBy action: Selector) -> Bool {
        guard textView === sourceText, !sourceText.hasMarkedText(),
              [#selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)),
               #selector(NSResponder.insertNewline(_:))].contains(action),
              let block = selectedCodeBlock else { return false }
        let selection = sourceText.selectedRange()
        guard selection.location >= block.body.location, NSMaxRange(selection) <= NSMaxRange(block.body),
              block.closing?.location != selection.location else { return false }
        let source = sourceText.string as NSString
        let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location, length: selection.location - line.location))
        let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
        switch action {
        case #selector(NSResponder.insertTab(_:)):
            sourceText.insertText("    ", replacementRange: selection)
        case #selector(NSResponder.insertBacktab(_:)):
            let removable = indent.hasPrefix("\t") ? 1 : min(4, indent.prefix { $0 == " " }.count)
            guard removable > 0 else { return true }
            sourceText.insertText("", replacementRange: NSRange(location: line.location, length: removable))
            sourceText.setSelectedRange(NSRange(location: selection.location - removable, length: selection.length))
        default:
            let opening = block.opening.map { source.substring(with: $0) } ?? ""
            let delimiter = opening.hasSuffix("\r\n") ? "\r\n" : (opening.hasSuffix("\r") ? "\r" : "\n")
            sourceText.insertText(delimiter + indent, replacementRange: selection)
        }
        return true
    }

    func applyFormatting(_ formatting: MarkdownFormatting) {
        if displayMode == 2 {
            setDisplayMode(3)
        }
        window?.makeFirstResponder(sourceText)
        formatting.apply(to: sourceText)
    }

    private func pasteAssets(from pasteboard: NSPasteboard) -> Bool {
        guard let document = markdownDocument, MarkdownAsset.canRead(pasteboard) else { return false }
        do {
            let assets = try MarkdownAsset.read(from: pasteboard)
            guard !assets.isEmpty else { return false }
            if let url = document.fileURL, !document.isDraft {
                insertAssets(assets, for: url)
            } else if pendingAssets.isEmpty {
                pendingAssets = assets
                document.runModalSavePanel(for: .saveAsOperation, delegate: self,
                                           didSave: #selector(didSaveForAssetPaste(_:saved:context:)), contextInfo: nil)
            }
        } catch {
            document.presentError(error)
        }
        return true
    }

    @objc private func didSaveForAssetPaste(_ document: NSDocument, saved: Bool, context: UnsafeMutableRawPointer?) {
        let assets = pendingAssets
        pendingAssets = []
        if saved, let url = document.fileURL, !assets.isEmpty { insertAssets(assets, for: url) }
    }

    private func insertAssets(_ assets: [MarkdownAsset], for documentURL: URL) {
        do {
            let references = try MarkdownAsset.write(assets, for: documentURL)
            if displayMode == 2 { setDisplayMode(3) }
            window?.makeFirstResponder(sourceText)
            sourceText.insertAssetReferences(references)
            refreshPreview()
        } catch {
            markdownDocument?.presentError(error)
        }
    }

    func showFindBar(_ action: NSTextFinder.Action) {
        if displayMode == 2 {
            setDisplayMode(3)
        }
        window?.makeFirstResponder(sourceText)
        let sender = NSMenuItem()
        sender.tag = Int(action.rawValue)
        sourceText.performTextFinderAction(sender)
    }

    func toggleFocus() {
        focusEnabled.toggle()
        updateInlineStyle(force: true)
    }

    func toggleTypewriter() {
        typewriterEnabled.toggle()
        centerInsertionPoint()
    }

    private func centerInsertionPoint() {
        guard typewriterEnabled, displayMode != 2,
              let layout = sourceText.layoutManager, let container = sourceText.textContainer else { return }
        layout.ensureLayout(for: container)
        let index = NSMaxRange(sourceText.selectedRange())
        let lineRect: NSRect
        if layout.numberOfGlyphs == 0 || (index == (sourceText.string as NSString).length
                                         && layout.extraLineFragmentTextContainer != nil) {
            lineRect = layout.extraLineFragmentRect
        } else {
            let glyph = layout.glyphIndexForCharacter(at: min(index, (sourceText.string as NSString).length - 1))
            lineRect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let clip = source.contentView
        let requested = NSRect(x: clip.bounds.minX,
                               y: lineRect.midY + sourceText.textContainerOrigin.y - clip.bounds.height / 2,
                               width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        source.reflectScrolledClipView(clip)
    }

    private func updateInlineStyle(force: Bool = false) {
        let live = displayMode == 3
        guard live || focusEnabled || wasStyled, sourceText.string == parsedSource,
              !sourceText.hasMarkedText() else { return }
        let line = sourceText.revealsSyntax || focusEnabled
            ? (sourceText.string as NSString).lineRange(for: sourceText.selectedRange()) : NSRange(location: 0, length: 0)
        guard force || line != styledLine else { return }
        styledLine = line
        wasStyled = live || focusEnabled
        inlineDisplay.update(sourceText, parsed: parsed, codeBlocks: codeBlocks, enabled: live, focus: focusEnabled)
    }

    func showOutline() {
        setSidebarVisible(true)
        navigation.showOutline()
    }

    func showFiles() {
        setSidebarVisible(true)
        navigation.showFiles()
    }

    var wordCount: Int { MarkdownAnalysis.wordCount(in: String(parsed.characters)) }
    var characterCount: Int { parsed.characters.count }

    @objc private func windowBecameActive() {
        documentController?.windowBecameActive(self)
        updateWindowActivity()
        if inlineDisplay.reloadMedia(documentURL: markdownDocument?.fileURL) {
            refreshPreview()
        }
    }

    @objc private func updateWindowActivity() {
        if !dismissedInactiveBadge, !inactiveBadge.isHidden, window?.isKeyWindow == true,
           NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100)) { [weak self] in
                self?.updateWindowActivity()
            }
            return
        }
        inactiveBadge.isHidden = dismissedInactiveBadge || window?.isKeyWindow != false
    }

    @objc private func dismissInactiveBadge() {
        dismissedInactiveBadge = true
        updateWindowActivity()
    }

    private func setSidebarVisible(_ visible: Bool) {
        guard sidebarVisible != visible else { return }
        sidebarVisible = visible
        navigation.view.isHidden = !visible
        divider.isHidden = !visible
        if visible {
            fullWidthEditor?.isActive = false
            sidebarGap?.isActive = true
        } else {
            sidebarGap?.isActive = false
            fullWidthEditor?.isActive = true
        }
        restoreSidebarWidth()
    }

    private func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        let available = window?.contentView?.bounds.width ?? 744
        return min(max(140, width), max(140, available - 250))
    }

    @objc private func restoreSidebarWidth() {
        let width = clampedSidebarWidth(sidebarWidth)
        sidebarConstraint?.constant = width
        divider.setAccessibilityValue(NSNumber(value: Double(width)))
    }

    private func jump(to line: Int) {
        isJumping = true
        defer {
            isJumping = false
            navigation.setActiveHeading(line)
        }
        if displayMode != 2, let offset = sourceHeadingOffsets[line] {
            scroll(sourceText, to: offset)
        }
        if displayMode == 1 || displayMode == 2, let offset = previewHeadingOffsets[line] {
            scroll(previewText, to: offset)
        }
    }

    private func scroll(_ view: NSTextView, to character: Int) {
        guard let layout = view.layoutManager, let container = view.textContainer,
              let scrollView = view.enclosingScrollView,
              character < (view.string as NSString).length else { return }
        layout.ensureLayout(for: container)
        let glyph = layout.glyphIndexForCharacter(at: character)
        let lineRect = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = max(0, lineRect.minY + view.textContainerOrigin.y - 35)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    @objc private func updateOutlinePosition() {
        for view in [sourceText, previewText] where !view.htmlRows.isEmpty { view.needsLayout = true }
        guard !isJumping, !headings.isEmpty else { return }
        let view: NSTextView = displayMode == 2 ? previewText : sourceText
        guard let layout = view.layoutManager, let container = view.textContainer,
              let clip = view.enclosingScrollView?.contentView, !view.string.isEmpty else { return }
        let point = NSPoint(x: 0, y: max(0, clip.bounds.minY + 36 - view.textContainerOrigin.y))
        layout.ensureLayout(for: container)
        guard layout.numberOfGlyphs > 0 else { return }
        let glyph = min(layout.glyphIndex(for: point, in: container), layout.numberOfGlyphs - 1)
        let offset = layout.characterIndexForGlyph(at: glyph)
        let offsets = displayMode == 2 ? previewHeadingOffsets : sourceHeadingOffsets
        let line = headings.last { (offsets[$0.line] ?? Int.max) <= offset }?.line
        navigation.setActiveHeading(line ?? headings.first?.line)
    }

    func setDisplayMode(_ mode: Int) {
        guard EditorSettings.displayModes.indices.contains(mode) else { return }
        displayMode = mode
        let sourceOnly = mode == 0 || mode == 3
        let previewOnly = mode == 2
        if !sourceOnly { split.splitViewItems[1].isCollapsed = false }
        if !previewOnly { split.splitViewItems[0].isCollapsed = false }
        split.splitViewItems[0].isCollapsed = previewOnly
        split.splitViewItems[1].isCollapsed = sourceOnly
        refreshPreview()
        window?.makeFirstResponder(previewOnly ? previewText : sourceText)
    }

    private func refreshPreview() {
        pendingPreview?.cancel()
        pendingPreview = nil
        let markdown = markdownDocument?.markdown ?? ""
        let documentURL = markdownDocument?.fileURL
        if markdown != parsedSource || documentURL != mediaDocumentURL {
            parsed = MarkdownAnalysis.parse(markdown)
            inlineDisplay.prepareMedia(source: markdown, parsed: parsed, documentURL: documentURL)
            codeBlocks = MarkdownCodeBlock.blocks(in: markdown, parsed: parsed)
            parsedSource = markdown
            mediaDocumentURL = documentURL
        }
        headings = MarkdownAnalysis.headings(in: parsed)
        sourceHeadingOffsets = [:]
        let source = markdown as NSString
        var line = 1
        var location = 0
        for heading in headings {
            while line < heading.line && location < source.length {
                location = NSMaxRange(source.lineRange(for: NSRange(location: location, length: 0)))
                line += 1
            }
            sourceHeadingOffsets[heading.line] = location
        }
        navigation.updateHeadings(headings)
        updateInlineStyle(force: true)
        defer { updateOutlinePosition() }
        guard !split.splitViewItems[1].isCollapsed else { return }
        let offset = preview.contentView.bounds.origin
        previewHeadingOffsets = [:]
        var htmlRows: [Int: [MarkdownHTMLEmbed]] = [:]
        let rendered = MarkdownPreview.render(parsed, baseURL: documentURL) { line, offset in
            self.previewHeadingOffsets[line] = offset
        } recordEmbed: { embed, offset in
            htmlRows[offset] = [embed]
        }
        previewText.textStorage?.setAttributedString(rendered)
        previewText.htmlRows = htmlRows
        if let container = previewText.textContainer {
            previewText.layoutManager?.ensureLayout(for: container)
        }
        preview.contentView.scroll(to: preview.contentView.constrainBoundsRect(NSRect(
            origin: offset, size: preview.contentView.bounds.size
        )).origin)
        preview.reflectScrolledClipView(preview.contentView)
    }
}
