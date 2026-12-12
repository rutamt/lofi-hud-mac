import AppKit

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
}

/// Checks GitHub Releases for a newer version and can download and swap itself in place.
/// Downloads made by the app carry no quarantine flag, so the ad-hoc signed build opens without
/// a Gatekeeper prompt.
enum Updater {
    struct Release: Equatable {
        let version: String
        let page: URL
        let dmg: URL?
    }

    /// `owner/repo`, from Info.plist so forks can point elsewhere.
    static var repo: String {
        Bundle.main.object(forInfoDictionaryKey: "LoFiHUDGitHubRepo") as? String ?? "rutamt/lofi-hud-mac"
    }

    private static let lastCheckKey = "LastUpdateCheck"

    /// At most once a day for automatic checks.
    static var isAutoCheckDue: Bool {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        return Date().timeIntervalSince1970 - last > 24 * 3600
    }

    /// Completion runs on main with the newer release, nil if up to date, or an error.
    static func check(completion: @escaping (Result<Release?, Error>) -> Void) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LoFiHUD/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { data, response, error in
            let result: Result<Release?, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                result = .success(nil)  // no releases published yet
            } else if let data, let release = parse(data) {
                result = .success(isNewer(release.version, than: AppInfo.version) ? release : nil)
            } else {
                result = .failure(URLError(.cannotParseResponse))
            }
            DispatchQueue.main.async {
                if case .success = result {
                    UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
                }
                if case .failure(let e) = result {
                    Log.app.notice("Update check failed: \(e.localizedDescription, privacy: .public)")
                }
                completion(result)
            }
        }.resume()
    }

    static func parse(_ data: Data) -> Release? {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable { let tag_name: String; let html_url: URL; let assets: [Asset]? }
        guard let p = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        let version = p.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        let dmg = p.assets?.first { $0.name.lowercased().hasSuffix(".dmg") }?.browser_download_url
        return Release(version: version, page: p.html_url, dmg: dmg)
    }

    /// Numeric dotted comparison: "2.10.0" > "2.9.1".
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ s: String) -> [Int] { s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    static func presentAvailable(_ release: Release) {
        let canInstall = release.dmg != nil && installDestination != nil
        let alert = NSAlert()
        alert.messageText = "LoFi HUD \(release.version) is available"
        alert.informativeText = canInstall
            ? "You have \(AppInfo.version). LoFi HUD will download the update, replace itself and relaunch. Your settings are kept."
            : "You have \(AppInfo.version). Download the DMG, quit LoFi HUD, and drag the new app into Applications to replace it. Your settings are kept."
        alert.addButton(withTitle: canInstall ? "Install & Restart" : "Download")
        alert.addButton(withTitle: "Release Notes")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if canInstall, let dmg = release.dmg {
                MainActor.assumeIsolated { install(dmg: dmg, release: release) }
            } else {
                NSWorkspace.shared.open(release.dmg ?? release.page)
            }
        case .alertSecondButtonReturn: NSWorkspace.shared.open(release.page)
        default: break
        }
    }

    // MARK: What's New

    private static let lastSeenKey = "LastSeenVersion"

    /// True once per version change. Always records the running version. With no record yet
    /// (the first run of the first version that tracks this), an existing install counts as an
    /// update and a brand-new one doesn't.
    static func versionChangedSinceLastLaunch(hadExistingInstall: Bool) -> Bool {
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: lastSeenKey)
        defaults.set(AppInfo.version, forKey: lastSeenKey)
        guard let last else { return hadExistingInstall }
        return isNewer(AppInfo.version, than: last)
    }

    /// Fetches the release notes (markdown body) for the running version; nil if unavailable.
    static func fetchNotes(completion: @escaping (_ notes: String?, _ page: URL) -> Void) {
        let tag = "v\(AppInfo.version)"
        let page = URL(string: "https://github.com/\(repo)/releases/tag/\(tag)")!
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/tags/\(tag)") else {
            return completion(nil, page)
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("LoFiHUD/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            struct Payload: Decodable { let body: String? }
            let body = data.flatMap { try? JSONDecoder().decode(Payload.self, from: $0) }?.body
            DispatchQueue.main.async { completion(body, page) }
        }.resume()
    }

    /// Condenses release-notes markdown into plain alert text.
    static func plainNotes(_ markdown: String, limit: Int = 900) -> String {
        var lines: [String] = []
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("##") { // headings: drop the version title, keep section names
                line = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                if line.lowercased().hasPrefix("lofi hud") { continue }
                line = line.uppercased()
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = "• " + line.dropFirst(2)
            }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            lines.append(line)
        }
        var text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    // MARK: Self-install

    /// The running .app, if it can be replaced in place (not a dev build, not run from a DMG).
    private static var installDestination: URL? {
        let url = Bundle.main.bundleURL
        guard url.pathExtension == "app", !url.path.hasPrefix("/Volumes/") else { return nil }
        guard FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) else { return nil }
        return url
    }

    private static var installing = false

    @MainActor
    private static func install(dmg: URL, release: Release) {
        guard !installing, let dest = installDestination else { return }
        installing = true
        let window = UpdateProgressWindow(version: release.version)
        window.show()

        func fail(_ message: String) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { window.close() }
                installing = false
                let alert = NSAlert()
                alert.messageText = "Couldn’t install the update"
                alert.informativeText = "\(message)\n\nYou can download it manually instead."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Cancel")
                NSApp.activate()
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
            }
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("lofihud-update-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch {
            return fail(error.localizedDescription)
        }

        let downloader = Downloader(
            onProgress: { p in MainActor.assumeIsolated { window.setProgress(p) } },
            onFinish: { result in
                MainActor.assumeIsolated {
                switch result {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: work)
                    if (error as? URLError)?.code == .cancelled {
                        installing = false
                    } else {
                        fail(error.localizedDescription)
                    }
                case .success(let file):
                    window.setInstalling()
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            let image = work.appendingPathComponent("update.dmg")
                            try FileManager.default.moveItem(at: file, to: image)
                            let staged = try stage(image: image, in: work)
                            try launchSwapper(staged: staged, dest: dest, work: work)
                            DispatchQueue.main.async { NSApp.terminate(nil) }
                        } catch {
                            try? FileManager.default.removeItem(at: work)
                            let message = error.localizedDescription
                            DispatchQueue.main.async { MainActor.assumeIsolated { fail(message) } }
                        }
                    }
                }
                }
            })
        window.onCancel = { downloader.cancel() }
        downloader.start(dmg)
    }

    /// Download with progress reporting; callbacks arrive on the main queue.
    private final class Downloader: NSObject, URLSessionDownloadDelegate {
        private let onProgress: (Double?) -> Void
        private let onFinish: (Result<URL, Error>) -> Void
        private var task: URLSessionDownloadTask?
        private var session: URLSession?
        private var finished = false

        init(onProgress: @escaping (Double?) -> Void, onFinish: @escaping (Result<URL, Error>) -> Void) {
            self.onProgress = onProgress
            self.onFinish = onFinish
        }

        func start(_ url: URL) {
            var request = URLRequest(url: url, timeoutInterval: 120)
            request.setValue("LoFiHUD/\(AppInfo.version)", forHTTPHeaderField: "User-Agent")
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
            self.session = session
            task = session.downloadTask(with: request)
            task?.resume()
        }

        func cancel() { task?.cancel() }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
            onProgress(total > 0 ? Double(written) / Double(total) : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            // The system deletes `location` when this returns, so claim it now.
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("lofihud-\(UUID().uuidString).dmg")
            finished = true
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                onFinish(.failure(InstallError("The server returned HTTP \(http.statusCode).")))
            } else {
                do {
                    try FileManager.default.moveItem(at: location, to: kept)
                    onFinish(.success(kept))
                } catch {
                    onFinish(.failure(error))
                }
            }
            session.finishTasksAndInvalidate()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error, !finished else { return }
            finished = true
            onFinish(.failure(error))
            session.finishTasksAndInvalidate()
        }
    }

    private struct InstallError: LocalizedError {
        let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw InstallError("\((tool as NSString).lastPathComponent) failed: \(String(decoding: data, as: UTF8.self).prefix(200))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// Mounts the DMG, copies the app out, validates it, and unmounts.
    private static func stage(image: URL, in work: URL) throws -> URL {
        let mount = work.appendingPathComponent("mnt")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-mountpoint", mount.path, image.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }

        let apps = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard let app = apps.first else { throw InstallError("The downloaded image doesn’t contain an app.") }
        let staged = work.appendingPathComponent("LoFi HUD.app")
        try run("/usr/bin/ditto", [app.path, staged.path])

        guard let bundle = Bundle(url: staged),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw InstallError("The downloaded app doesn’t match this one.")
        }
        try run("/usr/bin/codesign", ["--verify", "--strict", staged.path])
        return staged
    }

    /// A detached script that waits for this process to quit, swaps the bundle (keeping a backup
    /// until the new one is in place), clears quarantine and relaunches.
    private static func launchSwapper(staged: URL, dest: URL, work: URL) throws {
        let script = work.appendingPathComponent("swap.sh")
        let body = """
            #!/bin/bash
            PID="$1"; NEW="$2"; DEST="$3"; WORK="$4"
            for _ in $(seq 1 100); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
            BACKUP="$WORK/old.app"
            mv "$DEST" "$BACKUP" || { open "$DEST"; exit 1; }
            if /usr/bin/ditto "$NEW" "$DEST"; then
                /usr/bin/xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
            else
                rm -rf "$DEST"; mv "$BACKUP" "$DEST"
            fi
            open "$DEST"
            rm -rf "$WORK"
            """
        try body.write(to: script, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), staged.path, dest.path, work.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }
}

/// Small floating window: "Downloading LoFi HUD 1.2.0…" with a progress bar and Cancel.
@MainActor
private final class UpdateProgressWindow {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let cancel = NSButton(title: "Cancel", target: nil, action: nil)
    private let version: String
    var onCancel: (() -> Void)?

    init(version: String) {
        self.version = version
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 108),
                        styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Updating LoFi HUD"
        panel.isReleasedWhenClosed = false
        panel.level = .floating

        label.stringValue = "Downloading LoFi HUD \(version)…"
        bar.style = .bar
        bar.isIndeterminate = true
        bar.minValue = 0
        bar.maxValue = 1
        bar.startAnimation(nil)
        cancel.bezelStyle = .rounded
        cancel.target = self
        cancel.action = #selector(cancelTapped)
        cancel.keyEquivalent = "\u{1b}"

        let stack = NSStackView(views: [label, bar, cancel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        panel.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalToConstant: 300),
        ])
        cancel.setContentHuggingPriority(.required, for: .horizontal)
    }

    func show() {
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel.orderOut(nil) }

    func setProgress(_ fraction: Double?) {
        guard let fraction else { return }
        if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
        bar.doubleValue = fraction
        label.stringValue = "Downloading LoFi HUD \(version)… \(Int(fraction * 100))%"
    }

    func setInstalling() {
        label.stringValue = "Installing…"
        cancel.isEnabled = false
        bar.isIndeterminate = true
        bar.startAnimation(nil)
    }

    @objc private func cancelTapped() {
        close()
        onCancel?()
    }
}
