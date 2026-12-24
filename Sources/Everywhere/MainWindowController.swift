import AppKit
import EverywhereCore
import Quartz
import UniformTypeIdentifiers

private extension NSUserInterfaceItemIdentifier {
    static let name = NSUserInterfaceItemIdentifier("name")
    static let path = NSUserInterfaceItemIdentifier("path")
    static let size = NSUserInterfaceItemIdentifier("size")
    static let date = NSUserInterfaceItemIdentifier("date")
}

private final class CancelFlag {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool { lock.withLock { flag } }
    func cancel() { lock.withLock { flag = true } }
}

/// The results list. Adds the keyboard shortcuts a file list is expected to have.
final class ResultsTableView: NSTableView {
    var onOpen: ((_ reveal: Bool) -> Void)?
    var onQuickLook: (() -> Void)?
    var onTrash: (() -> Void)?
    var onType: ((String) -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        switch event.keyCode {
        case 36, 76:
            onOpen?(flags.contains(.command))
        case 49:
            onQuickLook?()
        case 51 where flags.contains(.command):
            onTrash?()
        default:
            if flags.isDisjoint(with: [.command, .control]), let text = event.characters,
               let scalar = text.unicodeScalars.first, text.unicodeScalars.count == 1,
               !CharacterSet.controlCharacters.contains(scalar), !(0xF700...0xF8FF).contains(scalar.value) {
                onType?(text)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// Right-clicking a row outside the selection acts on that row alone.
    var actionRows: IndexSet {
        clickedRow >= 0 && !selectedRowIndexes.contains(clickedRow) ? IndexSet(integer: clickedRow) : selectedRowIndexes
    }
}

final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate,
    NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation, QLPreviewPanelDataSource,
    QLPreviewPanelDelegate {
    private let controller: IndexController
    private let searchItem = NSSearchToolbarItem(itemIdentifier: NSToolbarItem.Identifier("search"))
    private let tableView = ResultsTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let activityLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let emptyLabel = NSTextField(labelWithString: "")

    private var results: [Int32] = []
    private var resultsIndex: FileIndex?
    private var rowCache: [Int: FileIndex.Row] = [:]
    private var searchNumber = 0
    private var runningSearch: CancelFlag?
    private var progressTimer: Timer?
    private var previewURLs: [URL] = []
    /// True while the window is hidden and the results list has been emptied.
    private var isReleased = false
    private var keptSelection = Set<Int32>()

    /// Mirrors the table's sort descriptor, which the table saves and restores itself.
    private var sortKey = SortKey.name
    private var sortAscending = true

    private let iconCache = NSCache<NSString, NSImage>()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()
    private let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()
    private let countFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()

#if DEBUG
    /// Screenshots only: shows the demo folder as if it were a home folder.
    var displayAlias: (from: String, to: String)?
#endif

    init(controller: IndexController) {
        self.controller = controller
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Everywhere"
        window.minSize = NSSize(width: 520, height: 300)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("MainWindow")
        buildToolbar()
        buildContent()

        controller.onContentChange = { [weak self] in self?.indexContentChanged() }
        NotificationCenter.default.addObserver(self, selector: #selector(indexStateChanged),
                                               name: .indexStateChanged, object: controller)
        NotificationCenter.default.addObserver(self, selector: #selector(releaseResults),
                                               name: NSApplication.didHideNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(restoreResults),
                                               name: NSApplication.didUnhideNotification, object: nil)
        indexStateChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Layout

    private func buildToolbar() {
        guard let window else { return }
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [searchItem.itemIdentifier]
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        let field = searchItem.searchField
        field.placeholderString = "Search files and folders"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(searchChanged)
        searchItem.preferredWidthForSearchField = 2000
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [searchItem.itemIdentifier]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [searchItem.itemIdentifier]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        itemIdentifier == searchItem.itemIdentifier ? searchItem : nil
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }

        let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, String)] = [
            (.name, "Name", 280, 120, "name"),
            (.path, "Path", 380, 120, "path"),
            (.size, "Size", 90, 60, "size"),
            (.date, "Date Modified", 150, 90, "date"),
        ]
        for (id, title, width, minWidth, key) in columns {
            let column = NSTableColumn(identifier: id)
            column.title = title
            column.width = width
            column.minWidth = minWidth
            column.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            if id == .size { column.headerCell.alignment = .right }
            // Name and Path absorb window resizing; Size and Date keep their width.
            column.resizingMask = id == .name || id == .path ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            tableView.addTableColumn(column)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.style = .fullWidth
        tableView.rowHeight = 22
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsColumnReordering = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.autosaveName = "Results"
        tableView.autosaveTableColumns = true
        tableView.target = self
        tableView.doubleAction = #selector(openSelection)
        tableView.setDraggingSourceOperationMask([.copy, .link, .generic], forLocal: false)
        if tableView.sortDescriptors.isEmpty {
            tableView.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        }
        adoptSortDescriptor()
        tableView.onOpen = { [weak self] reveal in
            if reveal { self?.revealInFinder(nil) } else { self?.openSelection(nil) }
        }
        tableView.onQuickLook = { [weak self] in self?.togglePreview(nil) }
        tableView.onTrash = { [weak self] in self?.moveToTrash(nil) }
        tableView.onType = { [weak self] text in self?.typeIntoSearch(text) }
        tableView.menu = contextMenu()

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let separator = NSBox()
        separator.boxType = .separator
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        for label in [statusLabel, activityLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
        }
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .tertiaryLabelColor
        emptyLabel.alignment = .center

        for view in [scroll, separator, statusLabel, activityLabel, spinner, emptyLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            statusLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: spinner.leadingAnchor, constant: -12),
            activityLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            activityLabel.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: activityLabel.leadingAnchor, constant: -6),
            spinner.centerYAnchor.constraint(equalTo: statusLabel.centerYAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(openSelection), keyEquivalent: "")
        menu.addItem(withTitle: "Reveal in Finder", action: #selector(revealInFinder), keyEquivalent: "")
        menu.addItem(withTitle: "Quick Look", action: #selector(togglePreview), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Copy Path", action: #selector(copyPath), keyEquivalent: "")
        menu.addItem(withTitle: "Copy Name", action: #selector(copyName), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Move to Trash", action: #selector(moveToTrash), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        return menu
    }

    // MARK: Showing the window

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        restoreResults()
        focusSearch(nil)
    }

    func hide() {
        window?.orderOut(nil)
        NSApp.hide(nil)
        // Only frees the graphics memory once the window is off screen.
        releaseResults()
    }

    func windowWillClose(_ notification: Notification) {
        // After the window has actually gone.
        DispatchQueue.main.async { self.releaseResults() }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        restoreResults()
    }

    /// The rows on screen hold most of the window's graphics memory (about
    /// 100 MB after some use), so let them go while nobody is looking.
    @objc private func releaseResults() {
        guard !isReleased else { return }
        isReleased = true
        runningSearch?.cancel()
        searchNumber += 1
        keptSelection = Set(tableView.selectedRowIndexes.filter { $0 < results.count }.map { results[$0] })
        results = []
        rowCache = [:]
        iconCache.removeAllObjects()
        tableView.reloadData()
        window?.displayIfNeeded()
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Memory.releaseFreed() }
    }

    @objc private func restoreResults() {
        guard isReleased else { return }
        isReleased = false
        runSearch()
    }

    @objc func focusSearch(_ sender: Any?) {
        window?.makeFirstResponder(searchItem.searchField)
        searchItem.searchField.selectText(nil)
    }

    private func typeIntoSearch(_ text: String) {
        let field = searchItem.searchField
        window?.makeFirstResponder(field)
        field.stringValue += text
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        runSearch()
    }

    var searchText: String {
        get { searchItem.searchField.stringValue }
        set {
            searchItem.searchField.stringValue = newValue
            runSearch()
        }
    }

    // MARK: Index state

    @objc private func indexStateChanged() {
        progressTimer?.invalidate()
        progressTimer = nil
        switch controller.state {
        case .idle:
            spinner.stopAnimation(nil)
            activityLabel.stringValue = ""
        case .loading:
            spinner.startAnimation(nil)
            activityLabel.stringValue = "Loading index…"
        case .scanning:
            spinner.startAnimation(nil)
            updateProgress()
            progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                self?.updateProgress()
            }
        case .ready:
            spinner.stopAnimation(nil)
            activityLabel.stringValue = ""
        }
        updateStatus()
    }

    private func updateProgress() {
        let found = countFormatter.string(from: controller.scanProgress as NSNumber) ?? ""
        activityLabel.stringValue = "Indexing… \(found) items"
    }

    private func indexContentChanged() {
        if isReleased {
            // Don't hold on to an index that has since been rebuilt.
            if resultsIndex !== controller.index {
                resultsIndex = nil
                keptSelection = []
            }
            return
        }
        // Only refresh while someone can see it.
        guard window?.isVisible == true || resultsIndex !== controller.index else { return }
        runSearch()
    }

    // MARK: Searching

    @objc private func searchChanged(_ sender: Any?) { runSearch() }

    func controlTextDidChange(_ obj: Notification) { runSearch() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.moveDown(_:)) || selector == #selector(NSResponder.insertNewline(_:)),
              !results.isEmpty else { return false }
        window?.makeFirstResponder(tableView)
        if tableView.selectedRow < 0 {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        }
        return true
    }

    private var options: SearchOptions {
        SearchOptions(matchCase: Prefs.bool(Prefs.Key.matchCase), matchPath: Prefs.bool(Prefs.Key.matchPath),
                      regex: Prefs.bool(Prefs.Key.regex))
    }

    func runSearch() {
        guard !isReleased else { return }
        runningSearch?.cancel()
        searchNumber += 1
        guard let index = controller.index else {
            display([], from: nil)
            return
        }
        let number = searchNumber
        let cancel = CancelFlag()
        runningSearch = cancel
        let query = CompiledQuery(searchText, options: options)
        let (key, ascending) = (sortKey, sortAscending)
        DispatchQueue.global(qos: .userInitiated).async {
            let found = index.search(query, sort: key, ascending: ascending) { cancel.isCancelled }
            DispatchQueue.main.async {
                guard let found, number == self.searchNumber else { return }
                self.display(found, from: index)
            }
        }
    }

    private func display(_ found: [Int32], from index: FileIndex?) {
        // Keep the same files selected when the list is refreshed underneath them.
        var selected = Set<Int32>()
        let returning = !keptSelection.isEmpty
        if resultsIndex === index {
            selected = keptSelection
            for row in tableView.selectedRowIndexes where row < results.count { selected.insert(results[row]) }
        }
        results = found
        resultsIndex = index
        rowCache.removeAll(keepingCapacity: true)
        tableView.reloadData()
        var rows = IndexSet()
        if !selected.isEmpty {
            for (row, entry) in found.enumerated() where selected.contains(entry) {
                rows.insert(row)
                if rows.count == selected.count { break }
            }
        }
        keptSelection = []
        tableView.selectRowIndexes(rows, byExtendingSelection: false)
        if returning, let first = rows.first { tableView.scrollRowToVisible(first) }
        updateStatus()
        refreshPreview()
    }

    private func updateStatus() {
        guard !isReleased else { return }
        let count = countFormatter.string(from: results.count as NSNumber) ?? "\(results.count)"
        var text = results.count == 1 ? "1 item" : "\(count) items"
        let selected = tableView.numberOfSelectedRows
        if selected > 0 {
            text += " · \(countFormatter.string(from: selected as NSNumber) ?? "") selected"
        }
        statusLabel.stringValue = controller.index == nil ? "" : text

        if controller.index == nil {
            emptyLabel.stringValue = controller.state == .idle ? "" : "Indexing your files…"
        } else {
            emptyLabel.stringValue = results.isEmpty ? "No results" : ""
        }
        emptyLabel.isHidden = emptyLabel.stringValue.isEmpty
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    private func rowData(_ row: Int) -> FileIndex.Row? {
        guard row >= 0, row < results.count else { return nil }
        if let cached = rowCache[row] { return cached }
        guard let data = resultsIndex?.row(results[row]) else { return nil }
        if rowCache.count > 2000 { rowCache.removeAll(keepingCapacity: true) }
        rowCache[row] = data
        return data
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id)
        guard let data = rowData(row) else {
            cell.textField?.stringValue = ""
            cell.imageView?.image = nil
            return cell
        }
        switch id {
        case .name:
            cell.textField?.stringValue = data.name
            cell.imageView?.image = icon(for: data)
        case .path:
            var path = data.parentPath
#if DEBUG
            if let alias = displayAlias, path.hasPrefix(alias.from) {
                path = alias.to + path.dropFirst(alias.from.count)
            }
#endif
            cell.textField?.stringValue = path
        case .size:
            cell.textField?.stringValue = data.isDirectory ? "" : sizeFormatter.string(fromByteCount: data.size)
        default:
            cell.textField?.stringValue = data.modified == 0 ? "" :
                dateFormatter.string(from: Date(timeIntervalSince1970: TimeInterval(data.modified)))
        }
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = id == .path ? .byTruncatingMiddle : .byTruncatingTail
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        cell.addSubview(text)
        cell.textField = text
        var leading = cell.leadingAnchor
        var inset: CGFloat = 2
        if id == .name {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.imageScaling = .scaleProportionallyUpOrDown
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
            ])
            leading = image.trailingAnchor
            inset = 6
        } else {
            text.textColor = .secondaryLabelColor
        }
        if id == .size {
            text.alignment = .right
            text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leading, constant: inset),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// Plain files share one icon per extension; folders with an extension are
    /// usually bundles (apps) and get their own.
    private func icon(for data: FileIndex.Row) -> NSImage {
        let ext = (data.name as NSString).pathExtension.lowercased()
        let key: String
        if data.isDirectory {
            key = ext.isEmpty ? "/folder" : data.path
        } else {
            key = ext.isEmpty ? "/file" : ext
        }
        if let cached = iconCache.object(forKey: key as NSString) { return cached }
        let image: NSImage
        if data.isDirectory {
            image = ext.isEmpty ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(forFile: data.path)
        } else {
            image = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
        iconCache.setObject(image, forKey: key as NSString)
        return image
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        adoptSortDescriptor()
        runSearch()
    }

    private func adoptSortDescriptor() {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
              let column = ["name", "path", "size", "date"].firstIndex(of: key) else { return }
        sortKey = SortKey(rawValue: column) ?? .name
        sortAscending = descriptor.ascending
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateStatus()
        refreshPreview()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        rowData(row).map { NSURL(fileURLWithPath: $0.path) }
    }

    // MARK: Actions

    private func urls(for rows: IndexSet) -> [URL] {
        rows.compactMap { rowData($0) }.map { URL(fileURLWithPath: $0.path) }
    }

    private var actionURLs: [URL] { urls(for: tableView.actionRows) }

    @objc func openSelection(_ sender: Any?) {
        let targets = actionURLs
        if targets.count > 20 {
            let alert = NSAlert()
            alert.messageText = "Open \(targets.count) items?"
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        targets.forEach { NSWorkspace.shared.open($0) }
    }

    @objc func revealInFinder(_ sender: Any?) {
        let targets = actionURLs
        if !targets.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(targets) }
    }

    @objc func copy(_ sender: Any?) {
        let targets = actionURLs
        guard !targets.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(targets as [NSURL])
    }

    @objc func copyPath(_ sender: Any?) {
        copyText(actionURLs.map(\.path))
    }

    @objc func copyName(_ sender: Any?) {
        copyText(actionURLs.map(\.lastPathComponent))
    }

    private func copyText(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc func moveToTrash(_ sender: Any?) {
        let targets = actionURLs
        guard !targets.isEmpty else { return }
        NSWorkspace.shared.recycle(targets) { [weak self] _, error in
            guard let error, let window = self?.window else { return }
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    @objc func toggleOption(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        Prefs.set(!Prefs.bool(key), key)
        runSearch()
    }

    @objc func sortBy(_ sender: NSMenuItem) {
        let key = ["name", "path", "size", "date"][sender.tag]
        let ascending = sortKey.rawValue == sender.tag ? !sortAscending : true
        tableView.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleOption):
            item.state = (item.representedObject as? String).map(Prefs.bool) == true ? .on : .off
            return true
        case #selector(sortBy):
            item.state = sortKey.rawValue == item.tag ? .on : .off
            return true
        case #selector(focusSearch):
            return true
        default:
            return !tableView.actionRows.isEmpty
        }
    }

    // MARK: Quick Look

    @objc func togglePreview(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), panel.isVisible {
            panel.orderOut(nil)
        } else if !tableView.actionRows.isEmpty {
            window?.makeFirstResponder(tableView)
            previewURLs = actionURLs
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func refreshPreview() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
              panel.dataSource === self else { return }
        previewURLs = urls(for: tableView.selectedRowIndexes)
        panel.reloadData()
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        previewURLs = actionURLs
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        previewURLs[index] as NSURL
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Let the arrow keys keep moving through the results while previewing.
        guard event.type == .keyDown, [125, 126].contains(event.keyCode) else { return false }
        tableView.keyDown(with: event)
        return true
    }
}
