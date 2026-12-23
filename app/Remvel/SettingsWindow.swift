import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

final class SettingsWindow {
    static let shared = SettingsWindow()

    /// Set by the app delegate: called with nil while a new shortcut is being recorded.
    var onHotkeyRecording: ((Bool) -> Void)?

    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = "Remvel Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var windows = WindowMover.shared
    @State private var launchAtLogin = SMAppService.mainApp.status != .notRegistered
    /// Registered but not allowed: macOS lists Remvel in Login Items and leaves it off until the user turns it on.
    @State private var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    @State private var selectedApp: String?
    @State private var safariReadable = HistoryImport.safariReadable

    var body: some View {
        Form {
            Section("General") {
                LabeledContent("Open Remvel") {
                    ShortcutRecorder(combo: $settings.hotkey)
                        .frame(width: 120, height: 24)
                }
                LabeledContent {
                    ShortcutRecorder(combo: $settings.tabsHotkey)
                        .frame(width: 120, height: 24)
                } label: {
                    Text("Search browser tabs")
                    Text("Safari and Chromium browsers (Edge, Chrome, Whale, Arc…). ⇥ in either window switches to the other.")
                }
                LabeledContent {
                    ShortcutRecorder(combo: $settings.changesHotkey)
                        .frame(width: 120, height: 24)
                } label: {
                    Text("Changes in your repositories")
                    Text("Pull requests and pushes on GitHub. Choose folders under Changes below.")
                }
                Picker("Show popup", selection: $settings.popupPosition) {
                    ForEach(PopupPosition.allCases) { Text($0.label).tag($0) }
                }
                Picker("Open with", selection: $settings.popupStart) {
                    ForEach(PopupStart.allCases) { Text($0.label).tag($0) }
                }
                Picker("Keep history", selection: $settings.historyLimit) {
                    ForEach(Settings.historyLimits, id: \.self) { limit in
                        Text(limit == 0 ? "Unlimited" : "\(limit.formatted()) items").tag(limit)
                    }
                }
                Toggle("Show in Dock", isOn: $settings.showInDock)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            Log.app.error("launch at login failed: \(String(describing: error), privacy: .public)")
                        }
                        readLoginStatus()
                    }
                if loginNeedsApproval {
                    HStack {
                        Text("Turn Remvel on in Login Items to open it at login.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                        Button("Check Again") { readLoginStatus() }
                    }
                }
            }
            Section {
                Toggle("Send windows to other desktops and displays", isOn: $settings.windowShortcuts)
                if !windows.taken.isEmpty {
                    Text("Used by another app: \(windows.taken.map(\.label).joined(separator: " "))")
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Windows")
            } footer: {
                Text("⌃⌥⇧← → sends the focused window to the previous or next desktop, ⌃⌥⇧1–9 to that desktop, ⌃⌥⌘← → to the previous or next display, keeping its place on the screen. macOS tiles windows itself: Window → Move & Resize.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Remember tabs, so closed ones can be found again", isOn: $settings.rememberTabs)
                Toggle("Keep the text of the page you were reading", isOn: $settings.tabPageText)
                    .disabled(!settings.rememberTabs)
                Toggle("Search browser history", isOn: $settings.importHistory)
                    .onChange(of: settings.importHistory) { _, enabled in
                        if enabled { HistoryImport.shared.run(force: true) }
                    }
                if settings.importHistory && !safariReadable {
                    HStack {
                        Text("Safari's history needs Full Disk Access.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Settings…") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                        Button("Check Again") {
                            safariReadable = HistoryImport.safariReadable
                            if safariReadable { HistoryImport.shared.run(force: true) }
                        }
                    }
                }
            } header: {
                Text("Browser tabs")
            } footer: {
                Text("A browser's tabs are read as you use it (when its window title changes or you switch away, at most every ten seconds) and stored only on this Mac. Closed tabs show below the open ones in the tab list, and pages from the browsers' history (a year at most) below those while you search; ⏎ opens one again. Safari gives page text as is; Chromium browsers (Edge, Chrome, Whale…) give it once View › Developer › Allow JavaScript from Apple Events is on.")
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(settings.changeFolders, id: \.self) { folder in
                    HStack {
                        Text((folder as NSString).abbreviatingWithTildeInPath)
                        Spacer()
                        Button("Remove") { settings.changeFolders.removeAll { $0 == folder } }
                    }
                }
                Button("Add Folder…", action: addChangeFolder)
                TextField("Point out files in", text: list($settings.changePaths), prompt: Text("db/migrate/, config/"))
                TextField("Point out descriptions with", text: list($settings.changePhrases), prompt: Text("Risk: high"))
            } header: {
                Text("Changes")
            } footer: {
                Text("Remvel follows the GitHub repositories checked out in these folders that you can push to. It reads them through the gh command when you open the list, and never touches the checkouts. Separate several entries with commas. Large changes, failed checks and submodules that went back are always pointed out.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Include nightly builds", isOn: $settings.nightlyUpdates)
            } header: {
                Text("Updates")
            } footer: {
                Text("Remvel checks GitHub every six hours. Nightly builds come from every change to main; releases are tested versions.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Find text in copied images", isOn: $settings.recognizeText)
                    .onChange(of: settings.recognizeText) { _, enabled in
                        if enabled { TextRecognizer.shared.backfill() }
                    }
            } header: {
                Text("Search")
            } footer: {
                Text("Images are read on this Mac with Apple's Vision framework, a fraction of a second each, so searching finds the words in screenshots.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Pause recording", isOn: $settings.paused)
                Toggle("Ignore copies from other devices (Universal Clipboard)", isOn: $settings.ignoreRemoteClipboard)
                Toggle("Hide Remvel from screen sharing and screenshots", isOn: $settings.hideFromScreenSharing)
                Toggle("Show link previews", isOn: $settings.linkPreviews)
            } header: {
                Text("Privacy")
            } footer: {
                Text("Passwords that apps mark as concealed, such as from 1Password, are never recorded. Link previews load a page only when you select its link, and never for links that look like sign-in, reset or token links.")
                    .foregroundStyle(.secondary)
            }
            Section("Ignored apps") {
                List(settings.ignoredApps, id: \.self, selection: $selectedApp) { bundleID in
                    HStack {
                        if let icon = SourceApps.icon(bundleID) {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        }
                        Text(SourceApps.name(bundleID))
                        Spacer()
                        Text(bundleID).foregroundStyle(.tertiary).font(.caption)
                    }
                }
                .frame(minHeight: 110)
                HStack {
                    Button("Add App…", action: addApp)
                    Button("Remove") {
                        settings.ignoredApps.removeAll { $0 == selectedApp }
                        selectedApp = nil
                    }
                    .disabled(selectedApp == nil)
                }
            }
        }
        .formStyle(.grouped)
        // The form scrolls; at its full height the window ran off the bottom of the screen.
        .frame(width: 480, height: min(720, (NSScreen.main?.visibleFrame.height ?? 800) - 80))
        // Back from System Settings, where Login Items are allowed.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in readLoginStatus() }
    }

    private func readLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status != .notRegistered
        loginNeedsApproval = status == .requiresApproval
    }

    /// A list edited as one line, "a, b".
    private func list(_ values: Binding<[String]>) -> Binding<String> {
        Binding(
            get: { values.wrappedValue.joined(separator: ", ") },
            set: { text in
                let parts = text.split(separator: ",", omittingEmptySubsequences: false)
                values.wrappedValue = parts.map { String($0.drop { $0 == " " }) }
            }
        )
    }

    private func addChangeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose folders that hold your checkouts, such as ~/work."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !settings.changeFolders.contains(url.path) { settings.changeFolders.append(url.path) }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier, !settings.ignoredApps.contains(id) {
                settings.ignoredApps.append(id)
            }
        }
    }
}

/// Click, then press the new shortcut. Esc cancels.
private struct ShortcutRecorder: NSViewRepresentable {
    @Binding var combo: KeyCombo

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onRecord = { combo = $0 }
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.combo = combo
    }
}

private final class RecorderButton: NSButton {
    var onRecord: ((KeyCombo) -> Void)?
    var combo: KeyCombo? { didSet { refresh() } }
    private var recording = false { didSet { refresh() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        bezelStyle = .rounded
        target = self
        action = #selector(startRecording)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    @objc private func startRecording() {
        recording = true
        SettingsWindow.shared.onHotkeyRecording?(true)
        window?.makeFirstResponder(self)
    }

    private func stopRecording() {
        recording = false
        SettingsWindow.shared.onHotkeyRecording?(false)
    }

    override func resignFirstResponder() -> Bool {
        if recording { stopRecording() }
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        if event.keyCode == 53 { // Esc
            stopRecording()
            return
        }
        guard let new = KeyCombo(event: event) else {
            NSSound.beep()
            return
        }
        onRecord?(new)
        stopRecording()
    }

    private func refresh() {
        title = recording ? "Type shortcut…" : combo?.label ?? ""
    }
}
