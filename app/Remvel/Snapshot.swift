import AppKit

/// Renders the popup offscreen to a PNG with synthetic history, for reviewing the UI
/// without opening a window or touching the user's data. Not part of normal use.
///
///     Remvel --snapshot out.png --data-dir /tmp/remvel-snap [--state default|search|queue|expanded|link|large|files|actions|list|tabs|changes] [--dark]
struct Snapshot {
    let output: URL
    let state: String
    let dark: Bool

    static var dataDirectory: URL? {
        argument("--data-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var requested: Snapshot? {
        guard let path = argument("--snapshot"), dataDirectory != nil else { return nil }
        return Snapshot(
            output: URL(fileURLWithPath: path),
            state: argument("--state") ?? "default",
            dark: CommandLine.arguments.contains("--dark")
        )
    }

    private static func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    func run(popup: PopupController) {
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        if state == "tabs" || state == "tabsearch" || state == "tabaddress" {
            renderTabs()
            return
        }
        if state == "changes" {
            renderChanges()
            return
        }
        let brief = Self.dataDirectory!.appending(path: "brief-delivered.md")
        try? "# hk 7282 — standing m1 Aside runner\n\n## Rules\n- One aside browser session at a time.\n- Read-only toward accounts.\n\n## First job: tv-run2\nRun this as one `aside exec --effort high` task.\n"
            .write(to: brief, atomically: true, encoding: .utf8)
        Core.shared.run({ store in
            if store.count() == 0 {
                try Self.fill(store)
                _ = try store.ingest(capture: Capture(
                    reps: [Rep(uti: NSPasteboard.PasteboardType.string.rawValue, data: Data("cat \(brief.path)".utf8))],
                    app: "com.apple.Terminal", derivedText: nil, thumbnailPng: nil, title: nil, copiedAt: Date().unixMillis
                ))
            }
        }) { result in
            if case .failure(let error) = result { fatalError("Snapshot data: \(error)") }
            let query = ["search": "#image rvl", "path": "brief-delivered", "link": "#link", "large": "#image", "files": "#files"][state] ?? ""
            let queueRows = state == "queue" ? [7, 1, 4] : []
            popup.prepareSnapshot(query: query, expanded: state == "expanded", previewMode: state == "large" ? .large : state == "list" ? .hidden : .beside,
                                  actions: state == "actions", queueRows: queueRows) { view in
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: output)
                NSApp.terminate(nil)
            }
        }
    }

    private static let changesPanel = ChangesPanel()

    /// What the data directory holds, or samples when it holds no changes.
    private func renderChanges() {
        func change(_ repo: String, _ number: Int64?, _ state: ChangeState, _ author: String, _ title: String, hours: Double,
                    added: Int64, deleted: Int64, mine: Bool = false, bot: Bool = false, body: String = "", paths: [String] = [],
                    pointers: [PointerMove] = [], reasons: [String] = []) -> ListedChange {
            let id = "example/\(repo)" + (number.map { "#\($0)" } ?? "@\(title)")
            return ListedChange(change: Change(
                id: id, repo: "example/\(repo)", account: "me", number: number, state: state, draft: false, head: "a1b2c3", author: author,
                mine: mine, bot: bot, at: Date(timeIntervalSinceNow: -hours * 3600).unixMillis, title: title, body: body,
                url: "https://github.com/example/\(repo)", files: Int64(max(paths.count, 1)), added: added, deleted: deleted, paths: paths,
                pointers: pointers, checksFailed: false
            ), seen: false, reasons: reasons, attention: !reasons.isEmpty)
        }
        let parser = PointerMove(path: "vendor/parser", url: "", known: true,
                                 gained: ["Read dates without a year", "Keep the time zone of a meeting"], lost: 3, files: 6, added: 214, deleted: 38)
        let samples = [
            change("calendar", nil, .pushed, "sori", "Update parser", hours: 2, added: 1, deleted: 1, paths: ["vendor/parser"],
                   pointers: [parser], reasons: ["submodule went back"]),
            change("shop", 214, .merged, "minho", "환불 상태를 주문별로 기록한다", hours: 5, added: 182, deleted: 21,
                   body: "환불을 여러 번 나눠 하면 마지막 상태만 남던 문제를 고친다.", paths: ["db/migrate/20260701_add_refunds.rb", "app/models/refund.rb"],
                   reasons: ["db/migrate/"]),
            change("shop", 215, .open, "sori", "Show the delivery date in the cart", hours: 1, added: 64, deleted: 9),
            change("shop", nil, .pushed, "sori", "Fix a typo in the receipt", hours: 7, added: 1, deleted: 1),
            change("calendar", 88, .merged, "minho", "반복 일정의 마지막 날짜를 포함한다", hours: 20, added: 31, deleted: 4),
            change("remvel", 31, .merged, "me", "Search notes", hours: 3, added: 120, deleted: 12, mine: true),
            change("shop", 213, .open, "renovate", "Update dependency vite", hours: 30, added: 9, deleted: 9, bot: true),
        ]
        Self.changesPanel.prepareSnapshot(samples: samples, remarks: [samples[0].change.id: [
            Remark(author: "reviewer", text: "<!-- severity:high -->\nThe three commits hold the leap-year fix.", path: "vendor/parser", resolved: false),
        ]]) { view in
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try! rep.representation(using: .png, properties: [:])!.write(to: output)
            NSApp.terminate(nil)
        }
    }

    private static let tabSwitcher = TabSwitcher()

    private func renderTabs() {
        let edge = Browser(bundleId: "com.microsoft.edgemac", name: "Microsoft Edge", safari: false)
        let whale = Browser(bundleId: "com.naver.Whale", name: "NAVER Whale", safari: false)
        let safari = Browser(bundleId: "com.apple.Safari", name: "Safari", safari: true)
        let samples: [(Browser, String, String)] = [
            (edge, "Pull requests · mgh3326/remvel", "https://github.com/mgh3326/remvel/pulls"),
            (edge, "Galaxy admin — metadata requests", "https://www.example.com/admin/galaxy/metadata_requests/59302"),
            (edge, "Linear — Inbox", "https://linear.app/inbox"),
            (edge, "Pull requests · mgh3326/remvel", "https://github.com/mgh3326/remvel/pulls"),
            (whale, "네이버 지도", "https://map.naver.com/"),
            (whale, "Rust 표준 라이브러리 문서", "https://doc.rust-lang.org/std/"),
            (safari, "Apple Developer Documentation", "https://developer.apple.com/documentation/appkit"),
            (safari, "Hacker News", "https://news.ycombinator.com/"),
        ]
        let tabs = samples.enumerated().map { index, sample in
            BrowserTab(browser: sample.0, windowId: 1, tabId: index + 1, title: sample.1, url: sample.2, active: index == 0)
        }
        // Two tabs closed earlier, remembered in the snapshot's own database.
        let gone = [TabSeen(url: "https://shopping.naver.com/cart", title: "장바구니", active: false),
                    TabSeen(url: "https://doc.rust-lang.org/book/", title: "The Rust Programming Language", active: false)]
        let now = Date().unixMillis
        Core.shared.run({ store in
            try store.recordTabs(browser: whale.bundleId, tabs: gone, at: now - 3 * 86_400_000)
            try store.recordTabs(browser: whale.bundleId, tabs: [], at: now - 2 * 3_600_000)
            try store.importVisits(visits: [
                Visit(browser: edge.bundleId, url: "https://crates.io/crates/rusqlite", title: "rusqlite - crates.io: Rust Package Registry",
                      lastVisit: now - 5 * 86_400_000, visitCount: 4),
                Visit(browser: safari.bundleId, url: "https://www.rust-lang.org/learn", title: "Learn Rust",
                      lastVisit: now - 40 * 86_400_000, visitCount: 1),
                Visit(browser: safari.bundleId, url: "https://play.rust-lang.org/?version=stable&mode=debug&gist=1a2b", title: "",
                      lastVisit: now - 3 * 3_600_000, visitCount: 1),
                Visit(browser: safari.bundleId, url: "https://play.rust-lang.org/?version=nightly&gist=9f8e", title: "Rust Playground",
                      lastVisit: now - 5 * 3_600_000, visitCount: 2),
                Visit(browser: safari.bundleId, url: "https://login.rust-lang.example/oauth2/authorize?client_id=x&state=y", title: "",
                      lastVisit: now - 60_000, visitCount: 1),
            ], now: now)
        }) { _ in
            Self.tabSwitcher.prepareSnapshot(tabs, query: state == "tabsearch" ? "rust" : state == "tabaddress" ? "rust-lang.org" : "") { view in
                let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: rep)
                try! rep.representation(using: .png, properties: [:])!.write(to: output)
                NSApp.terminate(nil)
            }
        }
    }

    /// Synthetic items only.
    private static func fill(_ store: Remvel) throws {
        let text = NSPasteboard.PasteboardType.string.rawValue
        let samples: [(String, String)] = [
            ("let pageSize = 100", "com.apple.dt.Xcode"),
            ("https://www.example.com/admin/galaxy/metadata_requests/59302?tab=history", "com.apple.Safari"),
            ("https://www.example.com/admin/galaxy/metadata_requests/59417?tab=history", "com.apple.Safari"),
            ("https://github.com/mgh3326/remvel", "com.apple.Safari"),
            ("#1274DF", "com.figma.Desktop"),
            ("cargo test --release", "com.apple.Terminal"),
            ("회의 메모 — 검색과 미리보기", "com.apple.Notes"),
            ("검색은 메인 스레드를 막지 않는다", "com.apple.Notes"),
            ("rgb(41, 155, 141)", "com.figma.Desktop"),
            ("Release checklist — Remvel 0.3\n\n검색과 저장은 백그라운드에서 처리합니다.\nThe main thread only draws the interface.\n\n• Keep the list at 30 pt per row.\n• Read only the visible page of metadata.\n• Load large text previews in small chunks.", "com.apple.Notes"),
        ]
        var at = Date().unixMillis - 3_600_000
        for (body, app) in samples {
            at += 60_000
            let id = try store.ingest(capture: Capture(
                reps: [Rep(uti: text, data: Data(body.utf8))], app: app, derivedText: nil,
                thumbnailPng: nil, title: nil, copiedAt: at
            )).id
            if body.hasPrefix("cargo") { try store.setPinned(id: id, pinned: true, at: 1) }
        }
        _ = try store.saveNote(id: nil, text: "배포 전 확인\n- 버전 올리기\n- CHANGELOG 정리", at: at + 5_000)
        for (index, name) in ["river-valley", "review-panel-dark", "archive-levels"].enumerated() {
            let image = NSApp.applicationIconImage!
            let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
            let reps = [Rep(uti: NSPasteboard.PasteboardType.png.rawValue, data: png + Data([UInt8(index)]))]
            var capture = Preprocessor.capture(reps: reps, app: "com.apple.Safari", copiedAt: at + Int64(index) * 1000)
            capture.title = "\(name).png"
            let id = try store.ingest(capture: capture).id
            try store.setRecognizedText(id: id, text: "Remvel clipboard history 검색 미리보기")
        }
        // Several files in one copy, written next to the snapshot's database; one has gone missing.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("remvel-snapshot-files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let icon = NSBitmapImageRep(data: NSApp.applicationIconImage!.tiffRepresentation!)!
            .representation(using: .png, properties: [:])!
        var paths: [String] = []
        for name in ["coffee-dripper.png", "kettle.png", "beans.png", "notes.txt"] {
            let url = folder.appendingPathComponent(name)
            try (name.hasSuffix(".txt") ? Data("Pour-over notes".utf8) : icon).write(to: url)
            paths.append(url.path)
        }
        paths.append(folder.appendingPathComponent("moved-away.png").path)
        _ = try store.ingest(capture: Capture(
            reps: [Rep(uti: PasteboardWatcher.filePathsUTI, data: Data(paths.joined(separator: "\n").utf8))],
            app: "com.apple.finder", derivedText: nil, thumbnailPng: nil, title: nil, copiedAt: at + 10_000
        ))
    }
}
