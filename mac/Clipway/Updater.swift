import AppKit
import ClipwayCore
import Observation

/// Automatic updates (docs/UPDATES.md).
///
/// - Check: `https://clip.sidali.dev/update.json` 3 seconds after launch and then once a day (again
///   an hour after a failure), when Automatic updates is on, the default. The request carries no
///   identifier: no cookie, no device id, a fixed User-Agent "Clipway-mac/<version>". No redirect
///   is followed: nothing is ever asked of another host.
/// - A newer build, Automatic updates on: it installs by itself once Clipway has been left alone
///   for half a minute (Update.installsItself): nothing on its way, no window and no menu of
///   Clipway open. Nothing shows on screen, and nothing comes to the front. The new version says
///   it once in its menu.
/// - Meanwhile, or after Check for Updates: the menu and Settings offer the newer build, and a
///   click installs it at once.
/// - Install: the zip is downloaded, never more than its announced size, its SHA-256 and Ed25519
///   signatures are checked (Update.check), then ClipwayUpdater.xpc checks it all again, swaps
///   Clipway.app for the new one, and the new version opens.
@MainActor
@Observable
final class Updater {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Update.Release)
        case downloading
        case installing
        case failed(String)
    }

    private enum Keys {
        static let automatic = "automaticUpdates"
        static let lastCheck = "updatesLastCheck"
        static let lastAttempt = "updatesLastAttempt"
        /// The build whose refusal was told in a notification: told once.
        static let notified = "updatesNotifiedBuild"
        /// The version that ran last, and the one to name once in the menu after an update.
        static let lastRun = "lastRunVersion"
        static let updated = "updatedTo"
    }

    /// Automatic updates, on by default: the check at launch and once a day, and the newer version
    /// installed by itself. Turned on again: checks at once.
    var automatic: Bool {
        didSet {
            guard automatic != oldValue else { return }
            defaults.set(automatic, forKey: Keys.automatic)
            if automatic { check(manual: false) }
        }
    }

    private(set) var state: State = .idle
    /// The build whose download or install was refused, and why: the menu and Settings say it.
    private(set) var refused: (build: Int, message: String)?

    /// The newer release found, if any.
    var available: Update.Release? {
        switch state {
        case .available(let r): r
        default: release
        }
    }

    /// Why the newer release did not install, when a check refused it.
    var refusal: String? {
        guard let refused, refused.build == available?.build else { return nil }
        return refused.message
    }

    /// The installed version, the first time its menu opens after an update (`noticed`).
    var updatedTo: String? {
        defaults.string(forKey: Keys.updated) == AppModel.version ? AppModel.version : nil
    }

    /// Whether Clipway is in the middle of something: no update installs by itself then.
    @ObservationIgnored var busy: () -> Bool = { false }
    /// When anything last moved in Clipway: an item, a copy, a window.
    @ObservationIgnored var lastActivity: () -> Date = { .distantPast }
    /// Called before the new version opens, so that the relay and the clipboard are let go first.
    @ObservationIgnored var willRelaunch: (() -> Void)?

    /// How often the clock is looked at, to see whether a check is due (Update.checkDue).
    private static let clock: TimeInterval = 900
    /// How often a newer version that waits looks whether Clipway is left alone.
    private static let look: TimeInterval = 5

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let redirects = NoRedirects()
    @ObservationIgnored private var release: Update.Release?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var waiting: Timer?
    /// When an install last failed or was put off with Later.
    @ObservationIgnored private var heldAt: Date?
    /// The install under way shows nothing: it started by itself.
    @ObservationIgnored private var quiet = false
    @ObservationIgnored private var alerting = false
    @ObservationIgnored private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 600
        c.httpAdditionalHeaders = ["User-Agent": "Clipway-mac/\(AppModel.version)", "Accept-Language": "en"]
        return URLSession(configuration: c)
    }()

    private init() {
        defaults.register(defaults: [Keys.automatic: true])
        automatic = defaults.bool(forKey: Keys.automatic)
    }

    static var installedBuild: Int {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    // MARK: Tests of debug builds

    #if DEBUG
    /// Debug builds only. A copy made by mac/tools/e2e-update.sh names, in its Info.plist, the
    /// throwaway key its test releases are signed with and the address of its manifest, on this
    /// Mac. In the Info.plist and not in launch arguments: those are dropped when a sandboxed app
    /// opens its new version, and the copy that opens after an update must still be a test.
    static let test: (key: String, manifest: URL)? = {
        guard let entry = Bundle.main.object(forInfoDictionaryKey: "ClipwayUpdateTest") as? [String: String],
              let key = entry["key"], let manifest = entry["manifest"].flatMap(URL.init(string:)),
              manifest.scheme == "http", manifest.host == "127.0.0.1", manifest.port != nil
        else { return nil }
        return (key, manifest)
    }()

    /// `--debug-update-install` runs with nobody to click: alerts are printed and answered with
    /// their first button.
    private static let unattended = CommandLine.arguments.contains("--debug-update-install")
    /// Called after each check, and after an install that failed by itself, for `--debug-menu`.
    var debugChecked: (() -> Void)?
    #endif

    /// A copy made to try updates: it opens no window and stays out of the Dock. Never in a
    /// release build.
    static var isTestCopy: Bool {
        #if DEBUG
        return test != nil
        #else
        return false
        #endif
    }

    private static var manifestURL: URL {
        #if DEBUG
        if let test { return test.manifest }
        #endif
        return Update.manifestURL
    }

    /// Where the zip must come from: the reference relay, or the local server of a test.
    private static var origin: String {
        #if DEBUG
        if let test, let origin = Update.origin(of: test.manifest) { return origin }
        #endif
        return Update.origin
    }

    private static var publicKey: String {
        #if DEBUG
        if let test { return test.key }
        #endif
        return Update.publicKey
    }

    /// `--debug-update-skip-app-check` hands the zip to the installer service unchecked, to test
    /// the service's own checks. Never in a release build.
    private static var skipsOwnCheck: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--debug-update-skip-app-check")
        #else
        return false
        #endif
    }

    // MARK: Checking

    /// At launch, before anything else: is this the first run of a newer version? The menu says
    /// so once.
    func noteLaunch() {
        // A copy made to try updates keeps no trace of its runs.
        guard !Self.isTestCopy else { return }
        if let version = Update.updatedTo(installed: AppModel.version, lastRun: defaults.string(forKey: Keys.lastRun)) {
            defaults.set(version, forKey: Keys.updated)
        }
        if defaults.string(forKey: Keys.lastRun) != AppModel.version {
            defaults.set(AppModel.version, forKey: Keys.lastRun)
        }
    }

    /// The menu showed which version this is: it is not said again.
    func noticed() {
        if defaults.object(forKey: Keys.updated) != nil { defaults.removeObject(forKey: Keys.updated) }
    }

    /// At launch: a first check a few seconds later, then a look every quarter of an hour at
    /// whether one is due.
    func start() {
        guard timer == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            #if DEBUG
            // `--debug-update-check` asks as the menu's Check for Updates… does, whatever
            // Automatic updates says.
            if CommandLine.arguments.contains("--debug-update-check") {
                self.check(manual: true, alerts: true)
                return
            }
            #endif
            if self.automatic { self.check(manual: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.clock, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue() }
        }
    }

    private func checkIfDue() {
        func date(_ key: String) -> Date? {
            let seconds = defaults.double(forKey: key)
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        guard automatic, Update.checkDue(now: Date(), lastCheck: date(Keys.lastCheck), lastAttempt: date(Keys.lastAttempt)) else { return }
        check(manual: false)
    }

    /// Nothing is being asked, downloaded or installed.
    private var resting: Bool {
        switch state {
        case .checking, .downloading, .installing: false
        default: true
        }
    }

    /// Asks update.json. `manual`: Check for Updates in Settings, which says the answer there.
    /// `alerts`: Check for Updates… in the menu, which says it in an alert.
    func check(manual: Bool, alerts: Bool = false) {
        guard resting, !alerting else { return }
        if manual { state = .checking }
        defaults.set(Date().timeIntervalSince1970, forKey: Keys.lastAttempt)
        Task { @MainActor in
            do {
                let answer = try await latest()
                defaults.set(Date().timeIntervalSince1970, forKey: Keys.lastCheck)
                release = answer.release
                #if DEBUG
                print("clipway: update check: " + (answer.release.map { "\($0.version) (\($0.build)) is available" } ?? "no newer version") + " (HTTP \(answer.status))")
                fflush(stdout)
                #endif
                if let found = answer.release {
                    state = .available(found)
                    #if DEBUG
                    debugChecked?()
                    #endif
                    if alerts {
                        offer()
                    } else if !manual {
                        installIfQuiet()
                    }
                    watch()
                } else {
                    state = manual ? .upToDate : .idle
                    #if DEBUG
                    debugChecked?()
                    #endif
                    if alerts { alert("Clipway is up to date", "Clipway \(AppModel.version) is the newest version.") }
                }
            } catch {
                #if DEBUG
                print("clipway: update check failed: \(error.localizedDescription)")
                fflush(stdout)
                debugChecked?()
                #endif
                let message = "Clipway couldn't reach clip.sidali.dev. Check your connection and try again."
                state = manual && !alerts ? .failed(message) : (release.map { .available($0) } ?? .idle)
                if alerts { alert("Couldn't check for updates", message) }
            }
        }
    }

    /// update.json as the server gives it now, and the newer release it announces, if any.
    private func latest() async throws -> (release: Update.Release?, status: Int) {
        var request = URLRequest(url: Self.manifestURL)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (status, body) = try await fetch(request, limit: Update.manifestMax)
        // 404: a relay without releases. Nothing to offer, and nothing wrong.
        guard status == 200 || status == 404 else { throw URLError(.badServerResponse) }
        let release = status == 200
            ? Update.parse(body, installedBuild: Self.installedBuild, systemVersion: Self.systemVersion, origin: Self.origin)
            : nil
        return (release, status)
    }

    /// One request. No redirect is followed (NoRedirects), and its answer is read up to `limit`
    /// bytes: nothing longer than expected is ever kept.
    private func fetch(_ request: URLRequest, limit: Int) async throws -> (status: Int, body: Data) {
        let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        guard status == 200 else {
            bytes.task.cancel()
            return (status, Data())
        }
        let body = try await Self.read(bytes, limit: limit)
        return (status, body)
    }

    /// The body of an answer as it arrives, `limit` bytes at most: a longer one is given up. Off
    /// the main thread: it is read byte by byte.
    private nonisolated static func read(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var body = Data()
        body.reserveCapacity(min(limit, 8 * 1024 * 1024))
        for try await byte in bytes {
            guard body.count < limit else {
                bytes.task.cancel()
                throw Update.Refusal.size
            }
            body.append(byte)
        }
        return body
    }

    // MARK: Installing

    /// While a newer version waits to install by itself, a look every few seconds at whether
    /// Clipway is left alone. No timer when nothing waits.
    private func watch() {
        guard waiting == nil, mayInstallItself else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: Self.look, repeats: true) { _ in
            Task { @MainActor in Updater.shared.installIfQuiet() }
        }
        timer.tolerance = 1
        waiting = timer
    }

    /// A newer version is known, Automatic updates is on, and its download was not refused.
    private var mayInstallItself: Bool {
        guard automatic, let release else { return false }
        return refused?.build != release.build
    }

    /// The newer version installs by itself when nothing stands in the way (Update.installsItself).
    /// Asked after each check, then every few seconds while it waits.
    private func installIfQuiet() {
        guard mayInstallItself, let release else {
            waiting?.invalidate()
            waiting = nil
            return
        }
        guard resting, !alerting,
              Update.installsItself(automatic: automatic, busy: busy(), quietFor: Date().timeIntervalSince(lastActivity()),
                                    refused: refused?.build == release.build, now: Date(), heldAt: heldAt)
        else { return }
        install(release, quietly: true)
    }

    /// The menu's "Update to Clipway x.y.z…" and Settings' Install: what is new, then Install or Later.
    func offer() {
        guard resting, !alerting, let release = available else { return }
        var text = (release.notes.isEmpty ? "" : Update.plainNotes(release.notes) + "\n\n")
            + "You have \(AppModel.version). Clipway checks the update's signature, replaces itself and opens again."
        if automatic { text += " Choose Later, and Clipway installs it by itself later on, when you are not using it." }
        guard alert("Clipway \(release.version) is available", text, buttons: ["Install", "Later"]) else {
            heldAt = Date()
            return
        }
        install(release, quietly: false)
    }

    /// Download, check, hand over to the installer service, open the new version. `quietly`: by
    /// itself, with nothing on screen.
    private func install(_ release: Update.Release, quietly: Bool) {
        guard resting else { return }
        state = .downloading
        quiet = quietly
        Task { @MainActor in
            do {
                let zip = try await download(release)
                // Something started while the zip was on its way: it is not cut short for an
                // update nobody asked for now. The zip is dropped, and asked for again later.
                if quietly, busy() {
                    try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
                    state = .available(release)
                    return
                }
                state = .installing
                try await installService(zip: zip, release: release)
                relaunch()
            } catch let refusal as Update.Refusal {
                fail(refusal.message, of: release, refused: true)
            } catch let error as InstallError {
                fail(error.text, of: release, refused: true)
            } catch {
                fail("The download did not finish. Check your connection and try again.", of: release, refused: false)
            }
        }
    }

    private struct InstallError: Error { let text: String }

    /// `refused`: the download or the app in it did not pass a check, and would not pass it the
    /// next time either. An install that started by itself fails without a word on screen: the
    /// menu keeps the offer and says why under it, and one notification says so, once per version.
    private func fail(_ message: String, of release: Update.Release, refused: Bool) {
        heldAt = Date()
        if refused { self.refused = (release.build, message) }
        #if DEBUG
        print("clipway: update failed: \(message)")
        fflush(stdout)
        #endif
        guard !quiet else {
            state = .available(release)
            if refused, defaults.integer(forKey: Keys.notified) < release.build {
                defaults.set(release.build, forKey: Keys.notified)
                Notifier.shared.post("Clipway \(release.version) was not installed", body: message, replacing: "update", lasting: true)
            }
            #if DEBUG
            debugChecked?()
            #endif
            return
        }
        state = .failed(message)
        alert("Update not installed", message + " Clipway keeps working with the current version.")
        state = .available(release)
    }

    /// Downloads the zip, checks its size, SHA-256 and signatures, and leaves it in the app's
    /// temporary folder for the installer service.
    private func download(_ release: Update.Release) async throws -> URL {
        let (status, data) = try await fetch(URLRequest(url: release.url), limit: release.size)
        guard status == 200 else { throw URLError(.badServerResponse) }
        if !Self.skipsOwnCheck, let refusal = Update.check(data, against: release, publicKey: Self.publicKey) { throw refusal }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("update", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent(release.fileName)
        try data.write(to: zip)
        return zip
    }

    /// ClipwayUpdater.xpc checks the zip again and swaps the apps.
    private func installService(zip: URL, release: Update.Release) async throws {
        let payload = try JSONEncoder().encode(release)
        let name = (Bundle.main.bundleIdentifier ?? "dev.sidali.clipway") + ".updater"
        let message: String? = try await withCheckedThrowingContinuation { continuation in
            nonisolated(unsafe) let connection = NSXPCConnection(serviceName: name)
            connection.remoteObjectInterface = NSXPCInterface(with: UpdaterService.self)
            connection.resume()
            let once = Once()
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                if once.take() { continuation.resume(throwing: InstallError(text: Update.Refusal.install.message)) }
                connection.invalidate()
            } as? UpdaterService
            guard let proxy else {
                if once.take() { continuation.resume(throwing: InstallError(text: Update.Refusal.install.message)) }
                return
            }
            proxy.install(zipPath: zip.path, release: payload) { result in
                if once.take() { continuation.resume(returning: result) }
                connection.invalidate()
            }
        }
        try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
        if let message { throw InstallError(text: message) }
    }

    /// Opens the new Clipway.app, then quits. The relay and the clipboard are let go first, as
    /// when Clipway quits, so that two versions never work at the same time. It is opened as a new
    /// instance: this one is still running, and macOS would otherwise only bring it forward.
    private func relaunch() {
        #if DEBUG
        print("clipway: update installed, opening the new version")
        fflush(stdout)
        #endif
        willRelaunch?()
        open(tries: 3)
    }

    /// This version cannot go on, its files were replaced under it: it quits whether the new one
    /// opened or not, after two more tries a second apart. Nothing comes to the front.
    private func open(tries: Int) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, _ in
            let opened = app != nil
            Task { @MainActor in
                guard !opened, tries > 1 else { return NSApp.terminate(nil) }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Updater.shared.open(tries: tries - 1)
            }
        }
    }

    // MARK: Alerts

    /// One alert of the updater at a time. True when the first button was chosen.
    @discardableResult
    private func alert(_ title: String, _ text: String, buttons: [String] = []) -> Bool {
        #if DEBUG
        if Self.unattended {
            print("clipway: alert: \(title) | \(text.replacingOccurrences(of: "\n", with: " / "))" + (buttons.isEmpty ? "" : " [\(buttons.joined(separator: ", "))]"))
            fflush(stdout)
            return true
        }
        #endif
        guard !alerting else { return false }
        alerting = true
        defer { alerting = false }
        NSApp.activate()
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        for button in buttons { box.addButton(withTitle: button) }
        return box.runModal() == .alertFirstButtonReturn
    }
}

/// The server answers update.json and the zip itself. A redirect is never followed: it ends the
/// request with the redirect as its answer, which is not the 200 a check or a download needs.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// True the first time only: an XPC reply and an error handler can both fire.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
