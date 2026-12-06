import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ArchiveFileTable: NSViewRepresentable {
    let model: ArchiveBrowserModel
    let preferences: AppPreferences
    let rows: [BrowserItem]
    let sort: BrowserSort
    func makeCoordinator() -> Coordinator { Coordinator(model: model, preferences: preferences) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let table = BrowserTable()
        table.allowsMultipleSelection = true; table.usesAlternatingRowBackgroundColors = true
        table.rowHeight = 30; table.style = .inset
        let columns: [(BrowserSort.Column, CGFloat)] = [(.name, 350), (.size, 100), (.packed, 110), (.modified, 175)]
        for (field, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(field.rawValue))
            let header = SortHeaderCell(textCell: preferences.text(field.rawValue))
            header.lineBreakMode = .byTruncatingTail
            column.headerCell = header
            column.width = width
            column.minWidth = field == .name ? 200 : 80
            table.addTableColumn(column)
        }
        table.delegate = context.coordinator; table.dataSource = context.coordinator
        table.target = context.coordinator; table.doubleAction = #selector(Coordinator.enter)
        table.enterAction = { [weak coordinator = context.coordinator] in coordinator?.enter() }
        table.prepareDrag = { [weak coordinator = context.coordinator] indexes in coordinator?.prepareDrag(indexes) ?? false }
        table.canInteract = { !model.busy && model.dialog == nil }
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        let menu = NSMenu(); menu.delegate = context.coordinator; table.menu = menu
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        context.coordinator.table = table
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.preferences = preferences
        guard let table = coordinator.table else { return }
        for column in table.tableColumns {
            guard let field = BrowserSort.Column(rawValue: column.identifier.rawValue),
                  let header = column.headerCell as? SortHeaderCell else { continue }
            let title = preferences.text(field.rawValue)
            let ascending = field == sort.column ? sort.ascending : nil
            if column.title != title || header.ascending != ascending {
                column.title = title
                header.ascending = ascending
                table.headerView?.needsDisplay = true
            }
        }

        let selectedPaths = model.selection
        let indexes = IndexSet(rows.indices.filter { selectedPaths.contains(rows[$0].id) })
        coordinator.updating = true
        defer { coordinator.updating = false }
        if coordinator.rows != rows || coordinator.language != preferences.language.rawValue {
            coordinator.rows = rows; coordinator.language = preferences.language.rawValue; table.reloadData()
        }
        if table.selectedRowIndexes != indexes { table.selectRowIndexes(indexes, byExtendingSelection: false) }
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        let model: ArchiveBrowserModel
        var preferences: AppPreferences
        var rows: [BrowserItem] = []
        var language = ""
        var updating = false
        weak var table: NSTableView?
        var session: DragExportSession?
        init(model: ArchiveBrowserModel, preferences: AppPreferences) { self.model = model; self.preferences = preferences }
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let item = rows[row]
            let cell = NSTableCellView()
            let text = NSTextField(labelWithString: ""); text.lineBreakMode = .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(text); cell.textField = text
            var leading: CGFloat = 4
            switch tableColumn?.identifier.rawValue {
            case "name":
                text.stringValue = item.name
                let image = NSImageView(); image.translatesAutoresizingMaskIntoConstraints = false
                image.image = item.isDirectory ? NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil) : NSWorkspace.shared.icon(for: UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
                image.contentTintColor = item.isDirectory ? .systemCyan : nil
                cell.addSubview(image); cell.imageView = image
                NSLayoutConstraint.activate([image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor), image.widthAnchor.constraint(equalToConstant: 20), image.heightAnchor.constraint(equalToConstant: 20)])
                leading = 32
                if item.entry?.encrypted == true { text.stringValue += " 🔒" }
                if item.entry?.redirected == true { text.stringValue += " ↗"; cell.toolTip = preferences.text("link") }
            case "size": text.stringValue = item.unpackedSize.map { preferences.bytes($0) } ?? "—"
            case "packed": text.stringValue = item.packedSize.map { preferences.bytes($0) } ?? "—"
            default:
                let formatter = DateFormatter(); formatter.locale = preferences.locale; formatter.dateStyle = .medium; formatter.timeStyle = .short
                text.stringValue = item.modificationDate.map { formatter.string(from: $0) } ?? "—"
            }
            NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: leading), text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        }
        func tableView(_ tableView: NSTableView, didClick column: NSTableColumn) {
            guard let field = BrowserSort.Column(rawValue: column.identifier.rawValue) else { return }
            model.selectSortColumn(field)
        }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table else { return }
            model.selection = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        }
        func selectionShouldChange(in tableView: NSTableView) -> Bool { !model.busy && model.dialog == nil }
        @objc func enter() {
            guard let table, table.selectedRowIndexes.count == 1, rows.indices.contains(table.selectedRow) else { return }
            model.enter(rows[table.selectedRow])
        }
        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            if model.canExtractAll, let table, table.clickedRow >= 0, !table.selectedRowIndexes.contains(table.clickedRow) {
                table.selectRowIndexes(IndexSet(integer: table.clickedRow), byExtendingSelection: false)
            }
            let item = NSMenuItem(title: preferences.text("extractSelected"), action: #selector(extract), keyEquivalent: ""); item.target = self
            menu.autoenablesItems = false; item.isEnabled = model.canExtractSelected; menu.addItem(item)
        }
        @objc func extract() { model.prepareExtraction(selected: true) }
        func prepareDrag(_ rowIndexes: IndexSet) -> Bool {
            guard !model.busy, model.dialog == nil else { return false }
            session?.cancel(); session = model.beginDrag(items: rowIndexes.map { rows[$0] })
            return session != nil
        }
        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
            guard rows.indices.contains(row) else { return nil }
            return session?.provider(for: rows[row])
        }
        func tableView(_ tableView: NSTableView, draggingSession: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            if let session { model.activateDragExport(session) }
        }
        func tableView(_ tableView: NSTableView, draggingSession: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            session?.dragEnded(operation: operation); session = nil
        }
    }
}

private final class SortHeaderCell: NSTableHeaderCell {
    var ascending: Bool?

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        // AppKit also uses header cells with empty titles to draw the table's margins.
        guard !stringValue.isEmpty else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }

        let triangleWidth: CGFloat = 6
        let titleSpacing: CGFloat = 5
        let trailingPadding: CGFloat = 5
        var titleFrame = cellFrame
        titleFrame.size.width = max(0, cellFrame.width - triangleWidth - titleSpacing - trailingPadding)
        super.drawInterior(withFrame: titleFrame, in: controlView)

        let titleInset: CGFloat = 10
        let titleWidth = min(ceil(attributedStringValue.size().width), max(0, titleFrame.width - titleInset))
        let x = titleFrame.minX + titleInset + titleWidth + titleSpacing + triangleWidth / 2
        let up: CGFloat = controlView.isFlipped ? -1 : 1
        drawTriangle(at: NSPoint(x: x, y: cellFrame.midY + 3 * up), direction: up, active: ascending == true)
        drawTriangle(at: NSPoint(x: x, y: cellFrame.midY - 3 * up), direction: -up, active: ascending == false)
    }

    private func drawTriangle(at center: NSPoint, direction: CGFloat, active: Bool) {
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: center.x, y: center.y + 2 * direction))
        triangle.line(to: NSPoint(x: center.x - 3, y: center.y - 2 * direction))
        triangle.line(to: NSPoint(x: center.x + 3, y: center.y - 2 * direction))
        triangle.close()
        (active ? NSColor.controlAccentColor : .tertiaryLabelColor).setFill()
        triangle.fill()
    }
}

private final class BrowserTable: NSTableView {
    var prepareDrag: ((IndexSet) -> Bool)?
    override func canDragRows(with rowIndexes: IndexSet, at mouseDownPoint: NSPoint) -> Bool {
        prepareDrag?(rowIndexes) ?? false
    }
    var enterAction: (() -> Void)?
    var canInteract: (() -> Bool)?
    override func keyDown(with event: NSEvent) {
        guard canInteract?() != false else { return }
        if event.keyCode == 36 || event.keyCode == 76 { enterAction?() } else { super.keyDown(with: event) }
    }
}

struct ArchiveDropTarget: DropDelegate {
    let model: ArchiveBrowserModel
    @Binding var targeted: Bool
    private func archiveURL() -> URL? {
        let board = NSPasteboard(name: .drag)
        guard let urls = board.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else { return nil }
        return ArchiveDropValidation.archiveURL(urls)
    }
    func validateDrop(info: DropInfo) -> Bool {
        !model.busy && model.dialog == nil && archiveURL() != nil
    }
    func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }
    func dropExited(info: DropInfo) { targeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }
    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard validateDrop(info: info), let url = archiveURL() else { return false }
        model.open(url)
        return true
    }
}

enum ArchiveDropValidation {
    static func archiveURL(_ urls: [URL]) -> URL? {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              ArchiveKind.detect(url) != nil,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }
}
