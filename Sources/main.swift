import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private lazy var settings = SettingsWindowController()

    private var currentDocument: NSDocument? {
        NSDocumentController.shared.currentDocument
            ?? NSApp.orderedWindows.lazy.compactMap { $0.windowController?.document as? NSDocument }.first
    }

    private var currentEditor: EditorWindowController? {
        currentDocument?.windowControllers.first as? EditorWindowController
    }

    func applicationWillTerminate(_ notification: Notification) {
        currentEditor?.saveWindowSize()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let app = NSApplication.shared
        EditorSettings.applyAppearance()
        let documents = NSDocumentController.shared
        let menu = NSMenu()

        let appMenu = addMenu("LuType", to: menu)
        addItem("关于 LuType", "orderFrontStandardAboutPanel:", to: appMenu)
        addItem("设置…", NSStringFromSelector(#selector(showSettings)), key: ",", to: appMenu, target: self)
        appMenu.addItem(.separator())
        addItem("隐藏 LuType", "hide:", key: "h", to: appMenu)
        let hideOthers = addItem("隐藏其他应用", "hideOtherApplications:", key: "h", to: appMenu)
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        addItem("显示全部", "unhideAllApplications:", to: appMenu)
        appMenu.addItem(.separator())
        addItem("退出 LuType", "terminate:", key: "q", to: appMenu)

        let file = addMenu("文件", to: menu)
        addItem("新建文稿", "newDocument:", key: "n", to: file, target: documents)
        addItem("打开…", "openDocument:", key: "o", to: file, target: documents)
        file.addItem(.separator())
        addItem("关闭标签页", "performClose:", key: "w", to: file)
        addItem("保存", NSStringFromSelector(#selector(saveCurrentDocument)), key: "s", to: file, target: self)
        let saveAs = addItem("另存为…", NSStringFromSelector(#selector(saveCurrentDocumentAs)),
                             key: "s", to: file, target: self)
        saveAs.keyEquivalentModifierMask = [.command, .shift, .option]
        file.addItem(.separator())
        addItem("导出 HTML…", NSStringFromSelector(#selector(exportHTML)), to: file, target: self)
        addItem("导出 Word…", NSStringFromSelector(#selector(exportWord)), to: file, target: self)
        addItem("导出富文本…", NSStringFromSelector(#selector(exportRTF)), to: file, target: self)
        addItem("打印或存为 PDF…", NSStringFromSelector(#selector(printCurrentDocument)), key: "p", to: file, target: self)

        let edit = addMenu("编辑", to: menu)
        addItem("撤销", "undo:", key: "z", to: edit)
        let redo = addItem("重做", "redo:", key: "z", to: edit)
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        addItem("剪切", "cut:", key: "x", to: edit)
        addItem("复制", "copy:", key: "c", to: edit)
        addItem("粘贴", "paste:", key: "v", to: edit)
        addItem("全选", "selectAll:", key: "a", to: edit)
        let findAction = NSStringFromSelector(#selector(findInDocument))
        let find = addItem("查找…", findAction, key: "f", to: edit, target: self)
        find.tag = Int(NSTextFinder.Action.showFindInterface.rawValue)
        let replace = addItem("查找并替换…", findAction, key: "f", to: edit, target: self)
        replace.tag = Int(NSTextFinder.Action.showReplaceInterface.rawValue)
        replace.keyEquivalentModifierMask = [.command, .option]
        let findFiles = addItem("搜索当前工作区…", NSStringFromSelector(#selector(searchFolder)),
                                key: "f", to: edit, target: self)
        findFiles.keyEquivalentModifierMask = [.command, .shift]

        let format = addMenu("格式", to: menu)
        for formatting in MarkdownFormatting.allCases {
            if [.quote, .heading1].contains(formatting) { format.addItem(.separator()) }
            let item = addItem(formatting.title, NSStringFromSelector(#selector(formatDocument)),
                               key: formatting.key, to: format, target: self)
            item.tag = formatting.rawValue
        }

        let languages = NSMenu(title: "代码块语言")
        let languageParent = addItem("代码块语言", "", to: format)
        languageParent.submenu = languages
        for language in CodeLanguage.allCases {
            let item = addItem(language.title, NSStringFromSelector(#selector(selectCodeLanguage)),
                               to: languages, target: self)
            item.representedObject = language.rawValue
        }
        addItem("复制代码块", NSStringFromSelector(#selector(copyCodeBlock)), to: format, target: self)

        let view = addMenu("显示", to: menu)
        let sidebar = addItem("切换侧栏", NSStringFromSelector(#selector(toggleSidebar)), key: "l", to: view, target: self)
        sidebar.keyEquivalentModifierMask = [.command, .option]
        addItem("大纲", NSStringFromSelector(#selector(showOutline)), to: view, target: self)
        addItem("当前工作区文件", NSStringFromSelector(#selector(showFiles)), to: view, target: self)
        view.addItem(.separator())
        for (index, title) in EditorSettings.displayModes.enumerated() {
            let mode = addItem(title, NSStringFromSelector(#selector(changeDisplayMode)),
                               key: "\(index + 1)", to: view, target: self)
            mode.keyEquivalentModifierMask = [.command, .option]
            mode.tag = index
        }
        view.addItem(.separator())
        addItem("文稿统计", NSStringFromSelector(#selector(showDocumentStatistics)), to: view, target: self)
        addItem("专注模式", NSStringFromSelector(#selector(toggleFocus)), to: view, target: self)
        addItem("打字机模式", NSStringFromSelector(#selector(toggleTypewriter)), to: view, target: self)

        let windows = addMenu("窗口", to: menu)
        addItem("最小化", "performMiniaturize:", key: "m", to: windows)
        addItem("缩放", "performZoom:", to: windows)
        addItem("置于最前", "arrangeInFront:", to: windows)
        windows.addItem(.separator())
        let nextTab = addItem("下一个标签页", NSStringFromSelector(#selector(selectNextTab)),
                              key: "\t", to: windows, target: self)
        nextTab.keyEquivalentModifierMask = [.control]
        let previousTab = addItem("上一个标签页", NSStringFromSelector(#selector(selectPreviousTab)),
                                  key: "\t", to: windows, target: self)
        previousTab.keyEquivalentModifierMask = [.control, .shift]
        addItem("将标签页移到新窗口", NSStringFromSelector(#selector(detachTab)), to: windows, target: self)
        app.windowsMenu = windows
        app.mainMenu = menu
    }

    @objc private func saveCurrentDocument(_ sender: Any?) {
        currentDocument?.save(sender)
    }

    @objc private func showSettings() {
        settings.showWindow(nil)
        settings.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func saveCurrentDocumentAs(_ sender: Any?) {
        currentDocument?.saveAs(sender)
    }

    @objc private func exportHTML() {
        (currentDocument as? MarkdownDocument)?.exportHTML()
    }

    @objc private func exportWord() {
        (currentDocument as? MarkdownDocument)?.exportRichText(asWord: true)
    }

    @objc private func exportRTF() {
        (currentDocument as? MarkdownDocument)?.exportRichText(asWord: false)
    }

    @objc private func printCurrentDocument(_ sender: Any?) {
        currentDocument?.printDocument(sender)
    }

    @objc private func findInDocument(_ sender: NSMenuItem) {
        if let action = NSTextFinder.Action(rawValue: sender.tag) { currentEditor?.showFindBar(action) }
    }

    @objc private func formatDocument(_ sender: NSMenuItem) {
        if let formatting = MarkdownFormatting(rawValue: sender.tag) { currentEditor?.applyFormatting(formatting) }
    }

    @objc private func selectCodeLanguage(_ item: NSMenuItem) {
        if let value = item.representedObject as? String, let language = CodeLanguage(rawValue: value) {
            currentEditor?.selectCodeLanguage(language)
        }
    }

    @objc private func copyCodeBlock() { currentEditor?.copySelectedCode() }

    @objc private func searchFolder() {
        currentEditor?.showFolderSearch()
    }

    @objc private func toggleSidebar() {
        currentEditor?.toggleNavigation()
    }

    @objc private func showOutline() { currentEditor?.showOutline() }

    @objc private func showFiles() { currentEditor?.showFiles() }

    @objc private func changeDisplayMode(_ sender: NSMenuItem) { currentEditor?.setDisplayMode(sender.tag) }

    @objc private func showDocumentStatistics() {
        guard let editor = currentEditor, let window = editor.window else { return }
        let alert = NSAlert()
        alert.messageText = "文稿统计"
        alert.informativeText = "\(editor.wordCount) 词 · \(editor.characterCount) 字符"
        alert.beginSheetModal(for: window)
    }

    @objc private func toggleFocus() {
        currentEditor?.toggleFocus()
    }

    @objc private func toggleTypewriter() {
        currentEditor?.toggleTypewriter()
    }

    private var documentTabs: MarkdownDocumentController? {
        NSDocumentController.shared as? MarkdownDocumentController
    }

    @objc private func selectNextTab() {
        if let editor = currentEditor { documentTabs?.cycleTabs(from: editor, by: 1) }
    }

    @objc private func selectPreviousTab() {
        if let editor = currentEditor { documentTabs?.cycleTabs(from: editor, by: -1) }
    }

    @objc private func detachTab() {
        if let editor = currentEditor { documentTabs?.detachTab(from: editor) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if [#selector(selectNextTab), #selector(selectPreviousTab), #selector(detachTab)].contains(menuItem.action) {
            guard let editor = currentEditor else { return false }
            return documentTabs?.canDetachTab(from: editor) == true
        }
        if menuItem.action == #selector(selectCodeLanguage) { return currentEditor?.canSelectCodeLanguage == true }
        if menuItem.action == #selector(copyCodeBlock) { return currentEditor?.canCopyCode == true }
        if menuItem.action == #selector(showSettings) { return true }
        if menuItem.action == #selector(changeDisplayMode) {
            menuItem.state = currentEditor?.displayMode == menuItem.tag ? .on : .off
        }
        if menuItem.action == #selector(toggleFocus) {
            menuItem.state = currentEditor?.focusEnabled == true ? .on : .off
        }
        if menuItem.action == #selector(toggleTypewriter) {
            menuItem.state = currentEditor?.typewriterEnabled == true ? .on : .off
        }
        return currentDocument != nil
    }

    private func addMenu(_ title: String, to menu: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        menu.addItem(item)
        return submenu
    }

    @discardableResult
    private func addItem(
        _ title: String,
        _ action: String,
        key: String = "",
        to menu: NSMenu,
        target: AnyObject? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: key)
        item.target = target
        menu.addItem(item)
        return item
    }
}

let app = NSApplication.shared
NSWindow.allowsAutomaticWindowTabbing = false
let documents = MarkdownDocumentController()
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
