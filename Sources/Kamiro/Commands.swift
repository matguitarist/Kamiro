import AppKit
import Combine
import KamiroKit
import SwiftUI

/// The key window's browser, mirrored for the menu bar: Commands don't observe @Observable models.
final class MenuState: ObservableObject {
    static let shared = MenuState()
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var canGoUp = false
    @Published private(set) var hasSelection = false
    /// File › Rename, or Rename 3 Items… (S-064).
    @Published private(set) var renameTitle = String(localized: "Rename")
    /// File › Edit Photo Info…, nil when the selection has none to edit (S-072).
    @Published private(set) var infoTitle: String?
    /// File › Pin to Sidebar has a folder to pin (S-032).
    @Published private(set) var canPin = false
    /// File › Compress and Extract Here (S-035).
    @Published private(set) var compressTitle: String?
    @Published private(set) var canExtract = false
    /// File › Show Disk Usage (S-063).
    @Published private(set) var canShowDiskUsage = false
    @Published private(set) var isReady = false
    /// The window shows a tag's items or search results (S-027, S-029).
    @Published private(set) var isVirtual = false
    @Published private(set) var mode: ViewMode = .details
    @Published private(set) var groupBy: GroupBy = .none
    /// View › Show or Hide Hidden Files; set by HiddenFiles.
    @Published var showsHidden = HiddenFiles.shown
    /// The key window's list has the keyboard: Delete shortcuts go to it, not to a text field.
    @Published var listFocused = false
    private(set) weak var browser: BrowserModel?

    func activate(_ browser: BrowserModel) {
        self.browser = browser
        refresh(browser)
    }

    func refresh(_ browser: BrowserModel) {
        guard browser === self.browser else { return }
        canGoBack = browser.history.canGoBack
        canGoForward = browser.history.canGoForward
        canGoUp = browser.canGoUp
        hasSelection = !browser.selection.isEmpty
        renameTitle = browser.renameTitle
        infoTitle = browser.infoTitle
        canPin = !browser.pinTargets.isEmpty
        compressTitle = browser.compressTargets.isEmpty ? nil : browser.compressTitle
        canExtract = !browser.extractTargets.isEmpty
        canShowDiskUsage = browser.diskUsageTarget != nil
        // A tag's items aren't a folder: nothing can be made or pasted there.
        isReady = browser.state == .ready && !browser.isVirtual
        isVirtual = browser.isVirtual
        mode = browser.mode
        groupBy = browser.groupBy
        showsHidden = HiddenFiles.shown
    }
}

struct KamiroCommands: Commands {
    @ObservedObject var menu: MenuState
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Prefs.showStatusBar, store: Prefs.defaults) private var showStatusBar = true
    @AppStorage(Prefs.showInspector, store: Prefs.defaults) private var showInspector = false
    @AppStorage(Prefs.showColumnPreview, store: Prefs.defaults) private var showColumnPreview = true

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: KamiroApp.browserID) }
                .keyboardShortcut("n")
            Button("New Tab") { Tabs.open(nil, besides: Tabs.front, with: openWindow) }
                .keyboardShortcut("t")
            Divider()
            Button("Open") { menu.browser?.open() }
                .keyboardShortcut("o")
                .disabled(!menu.hasSelection)
            Button("Open in New Tab") { menu.browser?.open(newTab: true) }
                .keyboardShortcut("o", modifiers: [.command, .control])
                .disabled(!menu.hasSelection)
            Button("Quick Look") { menu.browser?.quickLook?() }
                .keyboardShortcut("y")
                .disabled(!menu.hasSelection)
            Button("Show in Enclosing Folder") { menu.browser?.showInEnclosingFolder() }
                .disabled(!(menu.isVirtual && menu.hasSelection))
            Button("Properties") { menu.browser?.showProperties() }
                .keyboardShortcut("i")
                .disabled(!(menu.isReady || menu.hasSelection))
            Button("Show Disk Usage") { menu.browser?.showDiskUsage() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(!menu.canShowDiskUsage)
            Divider()
            Button("New Folder") { menu.browser?.newFolder() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!menu.isReady)
            Menu("New File") {
                NewFileItems { menu.browser?.newFile($0) }
            }
            .disabled(!menu.isReady)
            Button("New File from Clipboard") { menu.browser?.newFileFromClipboard() }
                .disabled(!menu.isReady)
            Divider()
            Button(menu.renameTitle) { menu.browser?.beginRename() }
                .disabled(!menu.hasSelection)
            Button(menu.infoTitle ?? String(localized: "Edit Info")) { menu.browser?.beginEditingInfo() }
                .disabled(menu.infoTitle == nil)
            Button("Duplicate") { menu.browser?.duplicateSelection() }
                .keyboardShortcut("d")
                .disabled(!(menu.hasSelection && menu.listFocused))
            Button(menu.compressTitle ?? String(localized: "Compress")) { menu.browser?.compressSelection() }
                .disabled(menu.compressTitle == nil)
            Button("Extract Here") { menu.browser?.extractSelection() }
                .disabled(!menu.canExtract)
            Button("Pin to Sidebar") { menu.browser?.pinToSidebar() }
                .keyboardShortcut("t", modifiers: [.command, .control])
                .disabled(!menu.canPin)
            // Disabled while a text field has the keyboard, so ⌘⌫ still deletes text there.
            Button("Move to Trash") { menu.browser?.trashSelection() }
                .keyboardShortcut(.delete)
                .disabled(!(menu.hasSelection && menu.listFocused))
            Button("Delete Immediately…") { menu.browser?.askDeleteImmediately() }
                .keyboardShortcut(.delete, modifiers: [.command, .option])
                .disabled(!(menu.hasSelection && menu.listFocused))
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find") { menu.browser?.focusFilter() }
                .keyboardShortcut("f")
                .disabled(menu.browser == nil)
        }
        CommandGroup(after: .pasteboard) {
            // The selection's paths, or the folder's; the list must have the keyboard, so a text
            // field keeps ⌥⌘C.
            Button("Copy Path") { menu.browser?.copyPathOfSelection() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!(menu.listFocused && (menu.hasSelection || menu.isReady)))
            Button("Move Items Here") { menu.browser?.paste(move: true) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!(menu.listFocused && menu.isReady))
        }
        CommandGroup(before: .toolbar) {
            ForEach(ViewMode.allCases, id: \.self) { mode in
                Toggle(mode.title, isOn: Binding(get: { menu.mode == mode }, set: { if $0 { menu.browser?.mode = mode } }))
                    .keyboardShortcut(mode.key)
            }
            Divider()
            // Groups show in the details view.
            Menu("Group By") {
                ForEach(GroupBy.allCases, id: \.self) { group in
                    Toggle(group.title, isOn: Binding(get: { menu.groupBy == group }, set: { if $0 { menu.browser?.groupBy = group } }))
                }
            }
            .disabled(menu.mode != .details)
            Button("Use as Defaults") { menu.browser?.useAsDefaults() }
                .help("Show folders you haven't changed like this one")
            Divider()
            Button(menu.showsHidden ? "Hide Hidden Files" : "Show Hidden Files") { HiddenFiles.toggle() }
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Divider()
        }
        CommandGroup(after: .toolbar) {
            Button(showStatusBar ? "Hide Status Bar" : "Show Status Bar") { showStatusBar.toggle() }
                .keyboardShortcut("/")
            Button(showInspector ? "Hide Inspector" : "Show Inspector") { showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            // The column view's last column for a selected file, as in the Finder.
            Button(showColumnPreview ? "Hide Preview" : "Show Preview") { showColumnPreview.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(menu.mode != .columns)
            Button("Refresh") { menu.browser?.refresh() }
                .keyboardShortcut("r")
        }
        CommandMenu("Go") {
            Button("Back") { menu.browser?.goBack() }
                .keyboardShortcut("[")
                .disabled(!menu.canGoBack)
            Button("Forward") { menu.browser?.goForward() }
                .keyboardShortcut("]")
                .disabled(!menu.canGoForward)
            // ⌘↑ is handled by the list: as a menu shortcut it would also fire in the address field.
            Button("Enclosing Folder") { menu.browser?.goUp() }
                .disabled(!menu.canGoUp)
            Divider()
            Button("Home") { menu.browser?.go(to: VirtualPlace.home.url) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            ForEach(GoPlace.all) { place in
                Button(place.title) { menu.browser?.go(to: place.url) }
                    .keyboardShortcut(place.key, modifiers: place.modifiers)
            }
            Divider()
            Button("Connect to Server…") { menu.browser?.showConnectToServer() }
                .keyboardShortcut("k")
                .disabled(menu.browser == nil)
            Button("Go to Folder…") { menu.browser?.beginEditingPath() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Edit Address") { menu.browser?.beginEditingPath() }
                .keyboardShortcut("l")
        }
    }
}

/// Calls `onKey` when this view's window becomes the key window.
struct WindowObserver: NSViewRepresentable {
    let onKey: () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onKey = onKey
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) { view.onKey = onKey }

    final class ObserverView: NSView {
        var onKey: (() -> Void)?
        private var token: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
            guard let window else { return }
            token = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                           queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onKey?() }
            }
        }
    }
}
