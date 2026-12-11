import AppKit
import UniformTypeIdentifiers

final class NavigationSidebar: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    private final class Item {
        let title: String
        let url: URL?
        let line: Int?
        let directory: Bool
        let headingPath: [HeadingKey]
        var children: [Item]?

        init(title: String, url: URL? = nil, line: Int? = nil, directory: Bool = false,
             headingPath: [HeadingKey] = []) {
            self.title = title
            self.url = url
            self.line = line
            self.directory = directory
            self.headingPath = headingPath
            children = directory ? nil : []
        }
    }

    private struct HeadingKey: Hashable {
        let title: String
        let level: Int
        let occurrence: Int
    }

    var documentDirectory: (() -> URL?)?
    var jumpToLine: ((Int) -> Void)?
    var openDocument: ((URL, URL?, String?) -> Void)?
    private let switchButton = NSButton()
    private let searchButton = NSButton()
    private var showsSearch = false
    private var outlineQuery = ""
    private var fileQuery = ""
    private var headingItems: [Item] = []
    private let header = NSButton(title: "大纲", target: nil, action: nil)
    private var showsFiles = false
    private var activeHeading: Int?
    private var expandedFolders: Set<URL> = []
    private var expandedHeadings: Set<[HeadingKey]> = []
    private var updatingOutline = false
    private let search = NSSearchField()
    private let outline = NSOutlineView()
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let folderButton = NSButton(title: "选择文件夹…", target: nil, action: nil)
    private let scroll = NSScrollView()
    private var headings: [Item] = []
    private var rootFolder: URL?
    private var visibleFolder: URL?
    private var files: [Item] = []
    private var searchResults: [Item] = []
    private var searchOperation: BlockOperation?
    private let searchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    override func loadView() {
        view = SidebarBackground()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Navigation"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        column.resizingMask = .autoresizingMask
        outline.rowHeight = 32
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.autoresizesOutlineColumn = true
        outline.indentationPerLevel = 12
        outline.style = .plain
        outline.selectionHighlightStyle = .none
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(jumpToHeading)
        outline.doubleAction = #selector(openSelection)
        outline.setAccessibilityLabel("文稿导航")
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false

        header.isBordered = false
        header.font = .systemFont(ofSize: 14)
        header.target = self
        header.action = #selector(showNavigationMenu)
        header.toolTip = "切换大纲和文件"
        header.setAccessibilityLabel("侧栏模式")
        header.translatesAutoresizingMaskIntoConstraints = false
        configureButton(switchButton, symbol: "sidebar.left", label: "切换大纲与工作区文件",
                        action: #selector(toggleMode))
        configureButton(searchButton, symbol: "magnifyingglass", label: "搜索",
                        action: #selector(toggleSearch))
        search.delegate = self
        search.setAccessibilityLabel("搜索侧栏")
        folderButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        folderButton.target = self
        folderButton.action = #selector(chooseFolder)
        folderButton.bezelStyle = .rounded
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor

        let controls = NSStackView(views: [folderButton, search, hint])
        controls.orientation = .vertical
        controls.spacing = 8
        controls.alignment = .leading
        controls.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        view.addSubview(switchButton)
        view.addSubview(searchButton)
        view.addSubview(controls)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            header.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 24),
            header.leadingAnchor.constraint(greaterThanOrEqualTo: switchButton.trailingAnchor, constant: 3),
            header.trailingAnchor.constraint(lessThanOrEqualTo: searchButton.leadingAnchor, constant: -3),
            switchButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            switchButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            switchButton.widthAnchor.constraint(equalToConstant: 24),
            switchButton.heightAnchor.constraint(equalToConstant: 24),
            searchButton.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            searchButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            searchButton.widthAnchor.constraint(equalToConstant: 24),
            searchButton.heightAnchor.constraint(equalToConstant: 24),
            folderButton.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor),
            controls.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 14),
            search.widthAnchor.constraint(equalTo: controls.widthAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: controls.widthAnchor),
            scroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 0),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 13),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateRowHeights),
                                               name: NSView.frameDidChangeNotification, object: scroll.contentView)
        changeTab()
    }

    private final class SidebarBackground: NSView {
        override func draw(_ dirtyRect: NSRect) {
            EditorPalette.sidebar.setFill()
            dirtyRect.fill()
        }
    }

    private func configureButton(_ button: NSButton, symbol: String, label: String, action: Selector) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(configuration)
        button.imagePosition = .imageOnly
        button.contentTintColor = EditorPalette.ink
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func toggleMode() {
        if showsFiles { showOutline() } else { showFiles() }
    }

    @objc private func toggleSearch() {
        showsSearch.toggle()
        updateSearchField(focus: showsSearch)
    }

    func useWorkspace(_ folder: URL?) {
        guard rootFolder != folder else { return }
        rootFolder = folder
        if isViewLoaded, showsFiles { changeTab() }
    }

    func documentLocationChanged() {
        if isViewLoaded, showsFiles, rootFolder == nil { changeTab() }
    }

    @objc private func showNavigationMenu() {
        let menu = NSMenu()
        for (title, action, selected) in [("大纲", #selector(showOutline), !showsFiles),
                                          ("当前工作区文件", #selector(showFileBrowser), showsFiles)] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = selected ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: header.bounds.minY), in: header)
    }

    @objc func showOutline() {
        showsFiles = false
        changeTab()
    }

    @objc private func showFileBrowser() { showFiles() }

    func showFiles(searching: Bool = false) {
        showsFiles = true
        changeTab()
        if searching {
            showsSearch = true
            updateSearchField(focus: true)
        }
    }

    private var headingValues: [MarkdownHeading] = []

    func updateHeadings(_ values: [MarkdownHeading]) {
        guard values != headingValues else { return }
        headingValues = values
        var occurrences: [[HeadingKey]: Int] = [:]
        var availablePaths: Set<[HeadingKey]> = []
        var roots: [Item] = []
        headingItems = []
        var stack: [(level: Int, item: Item)] = []
        for heading in values {
            while let last = stack.last, last.level >= heading.level { stack.removeLast() }
            let parentPath = stack.last?.item.headingPath ?? []
            let key = parentPath + [HeadingKey(title: heading.title, level: heading.level, occurrence: 0)]
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            let path = parentPath + [HeadingKey(title: heading.title, level: heading.level, occurrence: occurrence)]
            availablePaths.insert(path)
            let item = Item(title: heading.title, line: heading.line, headingPath: path)
            headingItems.append(item)
            if let parent = stack.last?.item {
                parent.children?.append(item)
            } else {
                roots.append(item)
            }
            stack.append((heading.level, item))
        }
        headings = roots
        expandedHeadings.formIntersection(availablePaths)
        if isViewLoaded && !showsFiles { runSearch() }
    }

    private var query: String {
        showsSearch ? (showsFiles ? fileQuery : outlineQuery).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }

    private var roots: [Item] {
        if !query.isEmpty { return searchResults }
        return showsFiles ? files : headings
    }

    private func changeTab() {
        _ = view
        header.attributedTitle = NSAttributedString(string: showsFiles ? "工作区文件" : "大纲", attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: EditorPalette.ink
        ])
        outline.selectionHighlightStyle = showsFiles ? .regular : .none
        outline.setAccessibilityLabel(showsFiles ? "当前工作区文件" : "文稿大纲")
        folderButton.isHidden = !showsFiles
        if showsFiles {
            let folder = (rootFolder ?? documentDirectory?())?.standardizedFileURL
            if folder != visibleFolder { expandedFolders.removeAll() }
            visibleFolder = folder
            files = folder.map(Self.items(in:)) ?? []
            folderButton.title = folder?.lastPathComponent ?? "选择工作区…"
            folderButton.toolTip = folder?.path ?? "选择工作区"
            folderButton.setAccessibilityLabel("更换工作区文件夹")
        }
        updateSearchField()
    }

    private func updateSearchField(focus: Bool = false) {
        if !showsSearch, search.currentEditor() != nil { view.window?.makeFirstResponder(outline) }
        search.isHidden = !showsSearch
        search.placeholderString = showsFiles ? "搜索文件名或正文" : "搜索标题"
        searchButton.toolTip = showsSearch ? "关闭搜索" : "搜索"
        searchButton.setAccessibilityLabel(searchButton.toolTip)
        search.stringValue = showsFiles ? fileQuery : outlineQuery
        runSearch()
        if focus { view.window?.makeFirstResponder(search) }
    }

    private func reloadOutline() {
        updatingOutline = true
        defer { updatingOutline = false }
        outline.reloadData()
        if !showsFiles, query.isEmpty {
            restoreExpandedHeadings(headings)
            hint.stringValue = headings.isEmpty ? "文稿暂无标题" : ""
        } else if showsFiles, visibleFolder == nil {
            hint.stringValue = "选择文件夹作为工作区"
        } else if showsFiles, isSearching {
            hint.stringValue = "正在搜索…"
        } else if !query.isEmpty {
            hint.stringValue = outline.numberOfRows == 0 ? "未找到匹配项" : "\(outline.numberOfRows) 项"
        } else {
            restoreExpandedFolders(files)
            hint.stringValue = files.isEmpty ? "工作区暂无 Markdown 或图片" : ""
        }
        hint.isHidden = hint.stringValue.isEmpty
    }

    private func restoreExpandedHeadings(_ items: [Item]) {
        for item in items where expandedHeadings.contains(item.headingPath) {
            outline.expandItem(item)
            restoreExpandedHeadings(item.children ?? [])
        }
    }

    private func restoreExpandedFolders(_ items: [Item]) {
        for item in items {
            guard let url = item.url, expandedFolders.contains(url) else { continue }
            outline.expandItem(item)
            restoreExpandedFolders(children(of: item))
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard query.isEmpty, !updatingOutline, let item = notification.userInfo?["NSObject"] as? Item else { return }
        if let url = item.url {
            expandedFolders.insert(url)
        } else {
            expandedHeadings.insert(item.headingPath)
            refreshHeadingWeights()
        }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard query.isEmpty, !updatingOutline, let item = notification.userInfo?["NSObject"] as? Item else { return }
        if let url = item.url {
            expandedFolders.remove(url)
        } else {
            expandedHeadings.remove(item.headingPath)
            refreshHeadingWeights()
        }
    }

    func setActiveHeading(_ line: Int?) {
        guard activeHeading != line else { return }
        activeHeading = line
        refreshHeadingWeights()
    }

    private var activeVisibleHeading: Item? {
        guard let activeHeading else { return nil }
        var parent: Item?
        var siblings = headings
        while let candidate = siblings.last(where: { ($0.line ?? Int.max) <= activeHeading }) {
            parent = candidate
            if candidate.line == activeHeading || !outline.isItemExpanded(candidate) { break }
            siblings = candidate.children ?? []
        }
        return parent
    }

    private func refreshHeadingWeights() {
        guard isViewLoaded, !showsFiles else { return }
        let active = activeVisibleHeading
        outline.enumerateAvailableRowViews { _, row in
            guard let field = self.outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTextField else { return }
            guard let item = self.outline.item(atRow: row) as? Item else { return }
            field.attributedStringValue = self.headingTitle(item.title, active: item === active)
        }
    }

    @objc private func updateRowHeights() {
        outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
    }

    @objc private func chooseFolder() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = visibleFolder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.useWorkspace(url)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        let value = search.stringValue
        if showsFiles {
            guard fileQuery != value else { return }
            fileQuery = value
        } else {
            guard outlineQuery != value else { return }
            outlineQuery = value
        }
        runSearch()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if command == #selector(NSResponder.cancelOperation(_:)) {
            toggleSearch()
            return true
        }
        if command == #selector(NSResponder.insertNewline(_:)), !query.isEmpty {
            openFirstResult()
            return true
        }
        return false
    }

    private func openFirstResult() {
        guard !isSearching, let item = roots.first else { return }
        if let line = item.line {
            jumpToLine?(line)
        } else {
            open(item)
        }
    }

    private var isSearching = false

    private func runSearch() {
        searchOperation?.cancel()
        let query = query
        searchResults = showsFiles || query.isEmpty ? [] : headingItems.filter { $0.title.localizedStandardContains(query) }
        isSearching = showsFiles && !query.isEmpty && visibleFolder != nil
        reloadOutline()
        guard isSearching, let folder = visibleFolder else { return }
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let matches = Self.search(in: folder, for: query, operation: operation)
            DispatchQueue.main.async { [weak self] in
                guard let self, !operation.isCancelled, self.showsFiles, self.visibleFolder == folder,
                      self.query == query else { return }
                self.searchResults = matches
                self.isSearching = false
                self.reloadOutline()
            }
        }
        searchOperation = operation
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self] in
            guard !operation.isCancelled else { return }
            self?.searchQueue.addOperation(operation)
        }
    }

    private nonisolated static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]

    private nonisolated static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    private static func items(in directory: URL) -> [Item] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory,
                    includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { url in
            guard let properties = try? url.resourceValues(forKeys: keys),
                  properties.isSymbolicLink != true, properties.isPackage != true else { return nil }
            let directory = properties.isDirectory == true
            guard directory || markdownExtensions.contains(url.pathExtension.lowercased()) || isImage(url) else { return nil }
            return Item(title: url.lastPathComponent, url: url, directory: directory)
        }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private nonisolated static func search(in folder: URL, for query: String, operation: Operation) -> [Item] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var results: [Item] = []
        for case let url as URL in urls {
            if operation.isCancelled { break }
            let isMarkdown = markdownExtensions.contains(url.pathExtension.lowercased())
            guard isMarkdown || isImage(url),
                  let properties = try? url.resourceValues(forKeys: keys),
                  properties.isRegularFile == true else { continue }
            let nameMatches = url.lastPathComponent.localizedStandardContains(query)
            let contentMatches = !nameMatches && isMarkdown && (properties.fileSize ?? Int.max) <= 2_000_000
                && ((try? String(contentsOf: url, encoding: .utf8))?.localizedStandardContains(query) ?? false)
            if nameMatches || contentMatches {
                let relativePath = url.pathComponents.dropFirst(folder.pathComponents.count).joined(separator: "/")
                results.append(Item(title: relativePath, url: url))
                if results.count == 200 { break }
            }
        }
        return results.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func children(of item: Any?) -> [Item] {
        guard let item = item as? Item else { return roots }
        guard query.isEmpty else { return [] }
        if item.children == nil, let url = item.url { item.children = Self.items(in: url) }
        return item.children ?? []
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        children(of: item).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        children(of: item)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let item = item as? Item else { return false }
        return item.directory || (query.isEmpty && !(item.children?.isEmpty ?? true))
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? Item else { return nil }
        let field = NSTextField(labelWithString: item.title)
        field.lineBreakMode = showsFiles ? .byTruncatingMiddle : .byCharWrapping
        field.maximumNumberOfLines = showsFiles ? 1 : 0
        if showsFiles, let url = item.url {
            let iconName = item.directory ? "folder" : (Self.isImage(url) ? "photo" : "doc.text")
            let icon = NSImageView(image: NSImage(systemSymbolName: iconName, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            let row = NSStackView(views: [icon, field])
            row.alignment = .centerY
            row.spacing = 6
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 15),
                icon.heightAnchor.constraint(equalToConstant: 15)
            ])
            field.toolTip = url.path
            return row
        }
        if !showsFiles {
            field.attributedStringValue = headingTitle(item.title, active: item === activeVisibleHeading)
        }
        field.toolTip = item.title
        return field
    }

    private func headingTitle(_ title: String, active: Bool) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        paragraph.lineSpacing = 4
        return NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: active ? .bold : .regular),
            .foregroundColor: EditorPalette.ink,
            .paragraphStyle: paragraph
        ])
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard !showsFiles, let item = item as? Item else { return 25 }
        let level = query.isEmpty ? max(0, item.headingPath.count - 1) : 0
        let width = max(20, scroll.contentSize.width - 19 - CGFloat(level) * outline.indentationPerLevel)
        let title = headingTitle(item.title, active: true)
        let textHeight = title.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return max(31, ceil(textHeight) + 11)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !updatingOutline, NSApp.currentEvent?.type == .keyDown else { return }
        jumpToHeading()
    }

    @objc private func jumpToHeading() {
        guard !showsFiles, outline.selectedRow >= 0, let item = outline.item(atRow: outline.selectedRow) as? Item,
              let line = item.line else { return }
        jumpToLine?(line)
    }

    @objc private func openSelection() {
        guard outline.clickedRow >= 0, let item = outline.item(atRow: outline.clickedRow) as? Item else { return }
        open(item)
    }

    private func open(_ item: Item) {
        if item.directory {
            if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
        } else if let url = item.url {
            if Self.isImage(url) { NSWorkspace.shared.open(url) }
            else { openDocument?(url, visibleFolder, query.isEmpty ? nil : query) }
        }
    }
}
