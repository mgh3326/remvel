import AppKit

/// What landed in the user's repositories and what is open there, in one searchable list:
/// what deserves a look first, then other people's work by author, with the user's own, automations'
/// and what was looked at already folded. Reads GitHub only; nothing here can change it.
final class ChangesPanel: NSObject {
    /// Where the panel goes for a size, as the clipboard popup decides.
    var placement: ((NSSize) -> NSPoint)?
    var isVisible: Bool { panel.isVisible }
    var topLeft: NSPoint { NSPoint(x: panel.frame.minX, y: panel.frame.maxY) }

    /// How far back the list goes.
    private static let period: TimeInterval = 7 * 86_400
    /// Opening the list again sooner than this shows what was read last.
    private static let freshFor: TimeInterval = 3 * 60

    private struct Group {
        let key: String
        let title: String
        var changes: [ListedChange]
        /// More than its rows show, such as commits only counted.
        var extra = 0
        var note = ""
    }

    private enum Row {
        /// ⏎ folds or unfolds it.
        case group(Group, open: Bool)
        case change(ListedChange)
        /// No folders chosen yet; ⏎ opens Settings.
        case setUp
    }

    private let panel = ListPanel(
        contentRect: NSRect(origin: .zero, size: PopupController.previewSize),
        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
        backing: .buffered,
        defer: true
    )
    private let searchField = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let detail = NSTextView()
    private let footer = NSTextField(labelWithString: "")

    private var changes: [ListedChange] = []
    private var bots: [BotCommits] = []
    private var rows: [Row] = []
    /// Groups the user folded or unfolded, against how each starts.
    private var toggled: Set<String> = []
    private var loadGeneration = 0
    private var syncing = false
    private var syncedAt: Date?
    private var problem: String?
    /// What was said on each pull request shown since the list opened, by change id.
    private var remarks: [String: [Remark]] = [:]
    /// The change the detail shows, so that reading GitHub again does not scroll it back.
    private var shown: ListedChange?

    override init() {
        super.init()
        configure()
    }

    func toggle() {
        if panel.isVisible { close() } else { show() }
    }

    func show(at topLeft: NSPoint? = nil) {
        panel.sharingType = Settings.shared.hideFromScreenSharing ? .none : .readOnly
        searchField.stringValue = ""
        if let topLeft {
            panel.setFrameTopLeftPoint(topLeft)
        } else if let origin = placement?(panel.frame.size) {
            panel.setFrameOrigin(origin)
        }
        load()
        sync()
        NSApp.activate(ignoringOtherApps: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    func close() {
        panel.orderOut(nil)
        remarks = [:]
        toggled = []
        shown = nil
        table.deselectAll(nil)
    }

    /// For `Snapshot`: lays out the stored changes, or `samples` when there are none, without reading GitHub.
    func prepareSnapshot(samples: [ListedChange], remarks: [String: [Remark]], then: @escaping (NSView) -> Void) {
        self.remarks = remarks
        load { [self] in
            if changes.isEmpty {
                changes = samples
                reload()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { then(self.panel.contentView!) }
        }
    }

    // MARK: Reading

    /// Shows what is stored, at once.
    private func load(then: (() -> Void)? = nil) {
        loadGeneration += 1
        let generation = loadGeneration
        let query = searchField.stringValue
        let settings = Settings.shared
        let rules = ChangeRules(phrases: settings.changePhrases, paths: settings.changePaths)
        let since = Date(timeIntervalSinceNow: -Self.period).unixMillis
        Core.shared.run({ try $0.changes(query: query, rules: rules, since: since) }) { [weak self] result in
            guard let self, generation == loadGeneration else { return }
            if case .success(let found) = result { changes = found }
            reload()
            then?()
        }
    }

    /// Reads GitHub again, then shows what is new.
    private func sync(force: Bool = false) {
        let folders = Settings.shared.changeFolders
        guard !syncing, !folders.isEmpty else { return updateStatus() }
        if !force, let syncedAt, -syncedAt.timeIntervalSinceNow < Self.freshFor { return updateStatus() }
        syncing = true
        updateStatus()
        let since = Date(timeIntervalSinceNow: -Self.period).unixMillis
        Core.shared.runLong({ try $0.syncChanges(folders: folders, since: since, now: Date().unixMillis) }) { [weak self] result in
            guard let self else { return }
            syncing = false
            switch result {
            case .success(let sync):
                syncedAt = Date()
                bots = sync.bots
                problem = sync.failed.isEmpty ? nil : "Could not read \(sync.failed.map(Self.shortName).joined(separator: ", "))"
            case .failure(let error):
                if case Error.GitHub(let message) = error { problem = message } else { problem = "Could not read GitHub" }
                Log.app.error("reading changes failed")
            }
            load()
        }
    }

    // MARK: Rows

    private func reload() {
        let selected = table.selectedRow
        let selectedKey = rows.indices.contains(selected) ? Self.key(rows[selected]) : nil
        if Settings.shared.changeFolders.isEmpty && changes.isEmpty {
            rows = [.setUp]
        } else if !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            rows = changes.map(Row.change)
        } else {
            rows = groups().flatMap { group -> [Row] in
                let open = toggled.contains(group.key) != Self.startsOpen(group.key)
                return [.group(group, open: open)] + (open ? group.changes.map(Row.change) : [])
            }
        }
        table.reloadData()
        // Where the selection was; else the first change.
        let same = selectedKey.flatMap { key in rows.firstIndex { Self.key($0) == key } }
        let first = rows.firstIndex { if case .change = $0 { true } else { false } } ?? 0
        select(same ?? (selectedKey == nil || selectedKey == "setup" ? first : selected))
        updateStatus()
    }

    private func groups() -> [Group] {
        var attention = Group(key: "attention", title: "Worth a look", changes: [])
        var mine = Group(key: "mine", title: "Yours", changes: [])
        var automatic = Group(key: "bots", title: "Automations", changes: [])
        var seen = Group(key: "seen", title: "Seen", changes: [])
        var people: [Group] = []
        for listed in changes {
            let change = listed.change
            if listed.seen {
                seen.changes.append(listed)
            } else if change.bot {
                automatic.changes.append(listed)
            } else if listed.attention {
                attention.changes.append(listed)
            } else if change.mine {
                mine.changes.append(listed)
            } else if let at = people.firstIndex(where: { $0.title == change.author }) {
                people[at].changes.append(listed)
            } else {
                people.append(Group(key: "by \(change.author)", title: change.author, changes: [listed]))
            }
        }
        automatic.extra = bots.reduce(0) { $0 + Int($1.count) }
        automatic.note = bots.map { "\($0.author) — \($0.count) commits to \(Self.shortName($0.repo))" }.joined(separator: "\n")
        return ([attention] + people + [mine, automatic, seen]).filter { $0.changes.count + $0.extra > 0 }
    }

    private static func startsOpen(_ key: String) -> Bool {
        !["mine", "bots", "seen"].contains(key)
    }

    private static func key(_ row: Row) -> String {
        switch row {
        case .group(let group, _): "group \(group.key)"
        case .change(let listed): listed.change.id
        case .setUp: "setup"
        }
    }

    /// "remvel" from "mgh3326/remvel".
    private static func shortName(_ repo: String) -> String {
        repo.split(separator: "/").last.map(String.init) ?? repo
    }

    private func select(_ row: Int) {
        guard !rows.isEmpty else { return selectionChanged() }
        let row = max(0, min(row, rows.count - 1))
        table.selectRowIndexes([row], byExtendingSelection: false)
        // Its group's title too, when it is the first in it.
        if row > 0, case .group = rows[row - 1] { table.scrollRowToVisible(row - 1) }
        table.scrollRowToVisible(row)
        selectionChanged()
    }

    private var selectedRow: Row? {
        rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
    }

    // MARK: Actions

    /// ⏎: a pull request in tuicr, anything else on GitHub; folds or unfolds a group.
    private func activate() {
        switch selectedRow {
        case .group(let group, _):
            toggled.formSymmetricDifference([group.key])
            reload()
        case .change(let listed):
            if listed.change.number != nil, let script = Self.reviewScript(listed.change) {
                open(listed) { Self.runInTerminal(script) }
            } else {
                openOnGitHub()
            }
        case .setUp:
            close()
            SettingsWindow.shared.show()
        case nil:
            NSSound.beep()
        }
    }

    /// ⌘⏎
    private func openOnGitHub() {
        guard case .change(let listed) = selectedRow, let url = URL(string: listed.change.url), url.scheme == "https" else {
            return NSSound.beep()
        }
        open(listed) { NSWorkspace.shared.open(url) }
    }

    /// Opening a change is looking at it.
    private func open(_ listed: ListedChange, _ run: () -> Void) {
        close()
        run()
        if !listed.seen { setSeen([listed.change.id], true) }
    }

    /// ⌥⌫: puts the selected change, or a whole group, away as seen; in "Seen", takes it back out.
    private func toggleSeen() {
        switch selectedRow {
        case .change(let listed): setSeen([listed.change.id], !listed.seen)
        case .group(let group, _) where group.key != "seen" && !group.changes.isEmpty:
            setSeen(group.changes.map(\.change.id), true)
        default: NSSound.beep()
        }
    }

    private func setSeen(_ ids: [String], _ seen: Bool) {
        // The list moves on at once: the next row takes the selection.
        let moved = Set(ids)
        for index in changes.indices where moved.contains(changes[index].change.id) { changes[index].seen = seen }
        loadGeneration += 1
        let row = table.selectedRow
        table.deselectAll(nil)
        reload()
        select(row)
        Core.shared.perform("mark change seen") { try $0.setChangesSeen(ids: ids, at: seen ? Date().unixMillis : nil) }
    }

    /// A script that opens the pull request in tuicr, signed in as the account that can read it; nil without tuicr.
    private static func reviewScript(_ change: Change) -> URL? {
        let places = ["/opt/homebrew/bin/tuicr", "/usr/local/bin/tuicr", NSHomeDirectory() + "/.cargo/bin/tuicr"]
        guard let tuicr = places.first(where: FileManager.default.isExecutableFile) else { return nil }
        func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = """
            #!/bin/zsh -l
            export GH_TOKEN="$(env -u GH_TOKEN -u GITHUB_TOKEN gh auth token --user \(quoted(change.account)))"
            \(quoted(tuicr)) pr \(quoted(change.url)) || { echo; read -k "?tuicr stopped. Press any key to close." }

            """
        let name = change.id.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let url = FileManager.default.temporaryDirectory.appending(path: "review-\(String(name)).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url
        } catch {
            return nil
        }
    }

    /// In cmux when it is installed, else the Mac's own terminal for scripts.
    private static func runInTerminal(_ script: URL) {
        if let cmux = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.cmuxterm.app") {
            NSWorkspace.shared.open([script], withApplicationAt: cmux, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(script)
        }
    }

    // MARK: Detail

    private func selectionChanged() {
        updateFooter()
        if case .change(let listed) = selectedRow, listed == shown { return }
        shown = nil
        detail.textStorage?.setAttributedString(NSAttributedString())
        switch selectedRow {
        case .group(let group, _):
            let text = DetailText()
            text.add(group.title, .title)
            text.add(count(group), .dim)
            if !group.note.isEmpty { text.add("\n" + group.note, .body) }
            detail.textStorage?.setAttributedString(text.result)
        case .change(let listed):
            shown = listed
            showDetail(listed)
            loadRemarks(listed.change)
        case .setUp:
            let text = DetailText()
            text.add("Follow your repositories", .title)
            text.add("Choose the folders your checkouts are in, in Settings › Changes. Remvel reads what lands on their main "
                + "branches, and their open pull requests, from GitHub through the gh command.", .body)
            detail.textStorage?.setAttributedString(text.result)
        case nil: break
        }
        detail.scrollToBeginningOfDocument(nil)
    }

    private func showDetail(_ listed: ListedChange) {
        let change = listed.change
        let text = DetailText()
        text.add(change.title, .title)
        let state = switch change.state {
        case .open: change.draft ? "Draft" : "Open"
        case .merged: "Merged"
        case .pushed: "Pushed without a pull request"
        }
        let when = Date(unixMillis: change.at).formatted(date: .abbreviated, time: .shortened)
        text.add([change.repo + (change.number.map { " #\($0)" } ?? ""), change.author, state, when].joined(separator: " · "), .dim)
        if !listed.reasons.isEmpty { text.add(listed.reasons.joined(separator: " · "), .warning) }

        for pointer in change.pointers {
            text.add("\n" + pointer.path, .heading)
            if !pointer.known {
                text.add("GitHub could not compare the two commits.", .dim)
                continue
            }
            if pointer.lost > 0 {
                text.add("Went back: \(pointer.lost) commits it had are gone.", .warning)
            }
            text.add("\(pointer.gained.count) new commits · \(pointer.files) files  +\(pointer.added) −\(pointer.deleted)", .dim)
            for title in pointer.gained.prefix(30) { text.add("• " + title, .body) }
            if pointer.gained.count > 30 { text.add("and \(pointer.gained.count - 30) more", .dim) }
        }
        let body = Self.readable(change.body)
        if !body.isEmpty {
            text.add("\nDescription", .heading)
            text.add(body, .body)
        }
        if let said = remarks[change.id], !said.isEmpty {
            text.add("\nReview", .heading)
            for remark in said {
                let place = [remark.author, remark.path, remark.resolved ? "resolved" : ""].filter { !$0.isEmpty }
                text.add(place.joined(separator: " · "), .dim)
                text.add(Self.readable(remark.text) + "\n", remark.resolved ? .dim : .body)
            }
        }
        if !change.paths.isEmpty {
            text.add("\n\(change.files) \(change.files == 1 ? "file" : "files")  +\(change.added) −\(change.deleted)", .heading)
            text.add(change.paths.joined(separator: "\n"), .code)
            if change.files > change.paths.count { text.add("and \(Int(change.files) - change.paths.count) more", .dim) }
        }
        detail.textStorage?.setAttributedString(text.result)
    }

    /// Markdown as written, without the markup that only a web page can show. Review tools leave notes for
    /// themselves in comments; of those only a finding's severity is worth reading.
    private static func readable(_ text: String) -> String {
        let steps = [
            ("<!--[^>]*severity:\\s*(\\w+)[^>]*-->\\s*", "[$1] "),
            ("<!--[\\s\\S]*?-->", ""),
            ("!\\[([^\\]]*)\\]\\([^)]*\\)", "[$1]"),
            ("</?(a|b|br|blockquote|code|details|div|h[1-6]|img|p|picture|source|strong|sub|summary|sup|table|tbody|td|th|thead|tr)(\\s[^>]*)?/?>", ""),
            ("\\r\\n", "\n"),
            ("\\n([ \\t]*\\n){2,}", "\n\n"),
        ]
        let plain = steps.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: .regularExpression) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count > 6000 ? plain.prefix(6000) + "…" : plain
    }

    /// Adds what was said on the selected pull request, once the selection rests on it.
    private func loadRemarks(_ change: Change) {
        guard change.number != nil, remarks[change.id] == nil, panel.isVisible else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, isSelected(change), remarks[change.id] == nil else { return }
            Core.shared.runLong({ try $0.remarks(change: change) }) { [weak self] result in
                guard let self, panel.isVisible, case .success(let said) = result else { return }
                remarks[change.id] = said
                // Without scrolling back: the user may be reading already.
                if !said.isEmpty, isSelected(change), case .change(let listed) = selectedRow { showDetail(listed) }
            }
        }
    }

    private func isSelected(_ change: Change) -> Bool {
        if case .change(let listed) = selectedRow { listed.change.id == change.id } else { false }
    }

    private func count(_ group: Group) -> String {
        let repos = Set(group.changes.map(\.change.repo)).count
        return "\(group.changes.count + group.extra) changes" + (repos > 1 ? " in \(repos) repositories" : "")
    }

    private func updateStatus() {
        var parts: [String] = []
        if let problem { parts.append(problem) }
        if syncing {
            parts.append("Reading GitHub…")
        } else if let syncedAt {
            parts.append("Read at \(syncedAt.formatted(date: .omitted, time: .shortened))")
        }
        status.stringValue = parts.joined(separator: " · ")
        status.textColor = problem == nil ? .secondaryLabelColor : .systemOrange
    }

    private func updateFooter() {
        var hints: [(label: String, key: String)] = []
        switch selectedRow {
        case .group(let group, let open):
            hints.append((open ? "Fold" : "Unfold", "⏎"))
            if group.key != "seen", !group.changes.isEmpty { hints.append(("All seen", "⌥⌫")) }
        case .change(let listed):
            hints.append((listed.change.number == nil ? "Open on GitHub" : "Review", "⏎"))
            if listed.change.number != nil { hints.append(("GitHub", "⌘⏎")) }
            hints.append((listed.seen ? "Not seen" : "Seen", "⌥⌫"))
        case .setUp: hints.append(("Open Settings", "⏎"))
        case nil: break
        }
        hints.append(("Read again", "⌘R"))
        footer.attributedStringValue = PopupController.hints(hints)
    }

    // MARK: Layout

    private func configure() {
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onDelete = { [weak self] in self?.toggleSeen() }
        panel.onCommandReturn = { [weak self] in self?.openOnGitHub() }
        panel.onReload = { [weak self] in self?.sync(force: true) }

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        panel.contentView = background

        searchField.placeholderString = "Search changes by title, author, repository or file"
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 14)
        searchField.controlSize = .large
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        table.addTableColumn(NSTableColumn(identifier: .init("change")))
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.refusesFirstResponder = true
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.drawsBackground = false

        detail.isEditable = false
        detail.drawsBackground = false
        detail.textContainerInset = NSSize(width: 4, height: 4)
        detail.isVerticallyResizable = true
        detail.autoresizingMask = .width
        detail.textContainer?.widthTracksTextView = true
        let reading = NSScrollView()
        reading.documentView = detail
        reading.hasVerticalScroller = true
        reading.drawsBackground = false

        let divider = NSBox(), line = NSBox()
        divider.boxType = .separator
        line.boxType = .separator
        footer.lineBreakMode = .byTruncatingTail
        for sub in [searchField, list, divider, reading, line, footer, status] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            background.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: background.topAnchor, constant: 12),
            searchField.heightAnchor.constraint(equalToConstant: 32),
            searchField.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -12),
            list.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            list.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 4),
            list.widthAnchor.constraint(equalToConstant: PopupController.listWidth),
            list.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -4),
            divider.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 12),
            divider.bottomAnchor.constraint(equalTo: line.topAnchor),
            divider.leadingAnchor.constraint(equalTo: list.trailingAnchor, constant: 4),
            reading.topAnchor.constraint(equalTo: divider.topAnchor),
            reading.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 12),
            reading.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -8),
            reading.bottomAnchor.constraint(equalTo: line.topAnchor, constant: -4),
            line.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -40),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 16),
            footer.centerYAnchor.constraint(equalTo: background.bottomAnchor, constant: -20),
            status.leadingAnchor.constraint(greaterThanOrEqualTo: footer.trailingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -16),
            status.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
        ])
    }

    @objc private func doubleClicked() {
        if table.clickedRow >= 0 { activate() }
    }
}

extension ChangesPanel: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .change = rows[row] { 44 } else { 28 }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("changeCell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ChangeCell ?? ChangeCell(identifier: id)
        switch rows[row] {
        case .group(let group, let open):
            cell.showGroup(group.title, count: group.changes.count + group.extra, open: open)
        case .change(let listed):
            let change = listed.change
            let added = change.added + change.pointers.reduce(0) { $0 + $1.added }
            let deleted = change.deleted + change.pointers.reduce(0) { $0 + $1.deleted }
            let place = Self.shortName(change.repo) + (change.number.map { " #\($0)" } ?? "")
            cell.showChange(change, info: "\(place) · \(change.author) · +\(added) −\(deleted)",
                            reasons: listed.reasons.joined(separator: " · "), time: TabSwitcher.ago(change.at))
        case .setUp:
            cell.showGroup("Choose folders to follow…", count: 0, open: false)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        // Clicks only: `select` tells the rest itself.
        if NSApp.currentEvent?.type == .leftMouseDown || NSApp.currentEvent?.type == .leftMouseUp { selectionChanged() }
    }
}

extension ChangesPanel: NSSearchFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        // The best match for the new text, not whatever was selected before.
        table.deselectAll(nil)
        load()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        switch selector {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): detail.pageUp(nil)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): detail.pageDown(nil)
        case #selector(NSResponder.insertNewline(_:)): activate()
        case #selector(NSResponder.cancelOperation(_:)):
            if searchField.stringValue.isEmpty {
                close()
            } else {
                searchField.stringValue = ""
                load()
            }
        default: return false
        }
        return true
    }
}

extension ChangesPanel: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

/// Text built up a paragraph at a time, in a few styles.
private final class DetailText {
    enum Style { case title, heading, body, dim, warning, code }

    let result = NSMutableAttributedString()

    func add(_ text: String, _ style: Style) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 2
        let (font, color): (NSFont, NSColor) = switch style {
        case .title: (.systemFont(ofSize: 15, weight: .semibold), .labelColor)
        case .heading: (.systemFont(ofSize: 12, weight: .semibold), .labelColor)
        case .body: (.systemFont(ofSize: 13), .labelColor)
        case .dim: (.systemFont(ofSize: 12), .secondaryLabelColor)
        case .warning: (.systemFont(ofSize: 12, weight: .medium), .systemOrange)
        case .code: (.monospacedSystemFont(ofSize: 11, weight: .regular), .secondaryLabelColor)
        }
        result.append(NSAttributedString(string: text + "\n", attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph,
        ]))
    }
}

/// State icon → title over "repository · author · size · why" → how long ago. Also draws a group's title.
private final class ChangeCell: NSTableCellView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let info = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private var tint = NSColor.secondaryLabelColor
    private var infoText = "", reasons = ""
    private var titleCentered: NSLayoutConstraint!
    private var titleOnTop: NSLayoutConstraint!

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { render() }
    }

    func showGroup(_ name: String, count: Int, open: Bool) {
        title.stringValue = name
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        time.stringValue = count > 0 ? "\(count)" : ""
        (infoText, reasons, tint) = ("", "", .secondaryLabelColor)
        setIcon(open ? "chevron.down" : "chevron.right", size: 10)
        titleOnTop.isActive = false
        titleCentered.isActive = true
        render()
    }

    func showChange(_ change: Change, info: String, reasons: String, time ago: String) {
        title.stringValue = change.title
        title.font = .systemFont(ofSize: 13)
        time.stringValue = ago
        (infoText, self.reasons) = (info, reasons)
        switch change.state {
        case .open:
            tint = change.draft ? .secondaryLabelColor : .systemGreen
            setIcon("arrow.triangle.pull", size: 13)
        case .merged:
            tint = .systemPurple
            setIcon("arrow.triangle.merge", size: 13)
        case .pushed:
            tint = .secondaryLabelColor
            setIcon("arrow.up.circle", size: 13)
        }
        titleCentered.isActive = false
        titleOnTop.isActive = true
        render()
    }

    private func setIcon(_ name: String, size: CGFloat) {
        icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    private func render() {
        let selected = backgroundStyle == .emphasized
        let strong = NSColor.alternateSelectedControlTextColor
        let group = infoText.isEmpty
        icon.contentTintColor = selected ? strong : tint
        title.textColor = selected ? strong : group ? .secondaryLabelColor : .labelColor
        time.textColor = selected ? strong.withAlphaComponent(0.7) : .tertiaryLabelColor
        // Why comes first: the end is what gets cut off.
        let text = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 11)
        if !reasons.isEmpty {
            text.append(NSAttributedString(string: reasons + "   ", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: selected ? strong : NSColor.systemOrange,
            ]))
        }
        text.append(NSAttributedString(string: infoText, attributes: [
            .font: font, .foregroundColor: selected ? strong.withAlphaComponent(0.7) : NSColor.secondaryLabelColor,
        ]))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        info.attributedStringValue = text
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        for label in [title, info] {
            label.lineBreakMode = .byTruncatingTail
            label.usesSingleLineMode = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        time.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        time.alignment = .right
        for sub in [icon, title, info, time] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            addSubview(sub)
        }
        titleCentered = title.centerYAnchor.constraint(equalTo: centerYAnchor)
        titleOnTop = title.topAnchor.constraint(equalTo: topAnchor, constant: 5)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(equalTo: time.leadingAnchor, constant: -6),
            info.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            info.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            info.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            time.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            time.widthAnchor.constraint(equalToConstant: 36),
            time.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
