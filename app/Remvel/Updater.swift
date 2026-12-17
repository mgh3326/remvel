import AppKit
import Security

/// Updates from GitHub Releases, like Sparkle does from an appcast:
/// tagged releases (`v0.2.0`) by default, plus the rolling `nightly` release when the user opts in.
/// Both carry a `Remvel-<build>.zip` asset; the higher build wins.
/// An update is installed only if it satisfies the running app's designated requirement,
/// i.e. it is signed with the same certificate, so a tampered download is refused.
final class Updater {
    struct Release {
        let build: Int
        /// "0.2.0", or "nightly".
        let version: String
        let notes: String
        let url: URL

        var title: String {
            version == "nightly" ? "Nightly Build \(build)" : "Remvel \(version) (Build \(build))"
        }
    }

    static let shared = Updater()
    static let api = "https://api.github.com/repos/mgh3326/remvel/releases"
    static let checkInterval: TimeInterval = 6 * 60 * 60

    /// Called on the main queue whenever `available` or `installing` changes.
    var onChange: (() -> Void)?
    private(set) var available: Release?
    private(set) var installing = false

    /// CI stamps the run number; local builds are 0 and never update themselves.
    let currentBuild = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    var isUpdatable: Bool { currentBuild > 0 }

    private var timer: Timer?

    func start() {
        guard isUpdatable else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            self?.check()
        }
    }

    func check(completion: ((Release?) -> Void)? = nil) {
        // /releases/latest skips prereleases, which is what nightly is.
        var urls = ["\(Self.api)/latest"]
        if Settings.shared.nightlyUpdates {
            urls.append("\(Self.api)/tags/nightly")
        }
        let group = DispatchGroup()
        var found: [Release] = []
        let lock = NSLock()
        for url in urls.compactMap(URL.init) {
            group.enter()
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            URLSession.shared.dataTask(with: request) { data, _, _ in
                if let release = data.flatMap(Self.parse) {
                    lock.withLock { found.append(release) }
                }
                group.leave()
            }.resume()
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            self.available = found.filter { $0.build > self.currentBuild }.max { $0.build < $1.build }
            self.onChange?()
            completion?(self.available)
        }
    }

    /// Reads one release; picks the newest `Remvel-<build>.zip` asset, since CI briefly has two while swapping.
    static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let notes = json["body"] as? String ?? ""
        return assets.compactMap { asset -> Release? in
            guard let name = asset["name"] as? String, name.hasPrefix("Remvel-"), name.hasSuffix(".zip"),
                  let build = Int(name.dropFirst("Remvel-".count).dropLast(".zip".count)),
                  let url = (asset["browser_download_url"] as? String).flatMap(URL.init) else { return nil }
            return Release(build: build, version: version, notes: notes, url: url)
        }.max { $0.build < $1.build }
    }

    /// Shows the release notes and installs if the user agrees.
    func offer(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "\(release.title) is available"
        alert.informativeText = "You have \(currentVersion) (Build \(currentBuild)).\n\n\(release.notes)"
        alert.addButton(withTitle: "Install and Relaunch")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            install(release)
        }
    }

    func install(_ release: Release) {
        guard !installing else { return }
        installing = true
        onChange?()
        URLSession.shared.downloadTask(with: release.url) { [weak self] zip, response, error in
            let result = Result { () -> URL in
                guard let zip else { throw UpdateError("Download failed: \(error?.localizedDescription ?? "no data")") }
                if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 {
                    throw UpdateError("Download failed (HTTP \(status)). A newer build may have replaced it; choose the update in the menu again.")
                }
                return try Self.unpackAndVerify(zip)
            }
            DispatchQueue.main.async {
                switch result {
                case .success(let app): self?.replace(with: app)
                case .failure(let error): self?.fail(error)
                }
            }
        }.resume()
    }

    private static func unpackAndVerify(_ zip: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "RemvelUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, dir.path]
        try ditto.run()
        ditto.waitUntilExit()
        let app = dir.appending(path: "Remvel.app")
        guard ditto.terminationStatus == 0, FileManager.default.fileExists(atPath: app.path) else {
            throw UpdateError("The download is not a Remvel build.")
        }
        try verifySameSigner(app)
        return app
    }

    private static func verifySameSigner(_ app: URL) throws {
        var running: SecCode?
        var runningStatic: SecStaticCode?
        var requirement: SecRequirement?
        var candidate: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &runningStatic) == errSecSuccess, let runningStatic,
              SecCodeCopyDesignatedRequirement(runningStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &candidate) == errSecSuccess, let candidate else {
            throw UpdateError("Could not read code signatures.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(candidate, flags, requirement) == errSecSuccess else {
            throw UpdateError("The update is not signed like this copy of Remvel, so it was not installed.")
        }
    }

    /// A detached shell waits for Remvel to quit, swaps the bundle, and relaunches it.
    private func replace(with app: URL) {
        let target = Bundle.main.bundleURL.path
        // `open` can fail right after the old process exits, while Launch Services still lists it; retry.
        let script = """
            exec >>"$3" 2>&1
            echo "$(date): updating $1 from $2"
            while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
            rm -rf "$1" && ditto "$2" "$1" && xattr -dr com.apple.quarantine "$1"
            for attempt in 1 2 3 4 5; do
                sleep 1
                open "$1" && exit 0
                echo "open failed (attempt $attempt)"
            done
            """
        let log = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Remvel-update.log")
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, "sh", target, app.path, log.path]
        do {
            try shell.run()
            NSApp.terminate(nil)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Swift.Error) {
        installing = false
        onChange?()
        Log.app.error("update failed: \(String(describing: error), privacy: .public)")
        let alert = NSAlert()
        alert.messageText = "Remvel could not update"
        alert.informativeText = (error as? UpdateError)?.message ?? error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private struct UpdateError: Swift.Error {
    let message: String
    init(_ message: String) { self.message = message }
}
