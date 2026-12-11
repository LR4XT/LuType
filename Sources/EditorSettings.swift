import AppKit

enum EditorSettings {
    static let displayModes = ["源码", "并排", "预览", "即时"]
    static let appearances = ["跟随系统", "浅色", "深色"]
    static let defaultWindowSize = NSSize(width: 744, height: 863)

    static var windowSize: NSSize {
        get {
            guard let dimensions = UserDefaults.standard.array(forKey: "editorWindowSize") as? [Double],
                  dimensions.count == 2,
                  dimensions.allSatisfy({ $0.isFinite && $0 > 0 }) else { return defaultWindowSize }
            return NSSize(width: dimensions[0], height: dimensions[1])
        }
        set {
            UserDefaults.standard.set([Double(newValue.width), Double(newValue.height)], forKey: "editorWindowSize")
        }
    }

    static var defaultMode: Int {
        get {
            let value = UserDefaults.standard.object(forKey: "initialDisplayMode") as? Int ?? 3
            return displayModes.indices.contains(value) ? value : 3
        }
        set { UserDefaults.standard.set(newValue, forKey: "initialDisplayMode") }
    }

    static var sidebarWidth: CGFloat {
        get {
            let value = UserDefaults.standard.double(forKey: "sidebarWidth")
            return value.isFinite && value >= 140 ? CGFloat(value) : 175
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "sidebarWidth") }
    }

    static var appearance: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "appearance")
            return appearances.indices.contains(value) ? value : 0
        }
        set { UserDefaults.standard.set(newValue, forKey: "appearance") }
    }

    static func applyAppearance() {
        switch appearance {
        case 1: NSApp.appearance = NSAppearance(named: .aqua)
        case 2: NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

final class SettingsWindowController: NSWindowController {
    private let displayMode = NSPopUpButton()
    private let appearance = NSPopUpButton()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 390, height: 134),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "LuType 设置"
        window.isReleasedWhenClosed = false
        window.center()

        displayMode.addItems(withTitles: EditorSettings.displayModes)
        displayMode.selectItem(at: EditorSettings.defaultMode)
        displayMode.target = self
        displayMode.action = #selector(updateDefaultMode)
        appearance.addItems(withTitles: EditorSettings.appearances)
        appearance.selectItem(at: EditorSettings.appearance)
        appearance.target = self
        appearance.action = #selector(updateAppearance)

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "新窗口的显示模式"), displayMode],
            [NSTextField(labelWithString: "外观"), appearance]
        ])
        grid.rowSpacing = 16
        grid.columnSpacing = 20
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.translatesAutoresizingMaskIntoConstraints = false
        guard let content = window.contentView else { return }
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            grid.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("LuType builds the settings window programmatically.")
    }

    @objc private func updateDefaultMode() { EditorSettings.defaultMode = displayMode.indexOfSelectedItem }

    @objc private func updateAppearance() {
        EditorSettings.appearance = appearance.indexOfSelectedItem
        EditorSettings.applyAppearance()
    }
}
