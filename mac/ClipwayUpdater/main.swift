import ClipwayCore
import Darwin
import Foundation

// ClipwayUpdater.xpc: the installer of Clipway's automatic updates (docs/UPDATES.md).
//
// The app is sandboxed: it can neither unpack an app nor replace itself, and everything it writes
// is quarantined. This service, embedded in Clipway.app and reachable only by it, runs outside the
// sandbox with one job: replace the Clipway.app that embeds it with a newer one signed by
// Clipway's update key. It trusts nothing the app sends, and never reads twice what the app can
// write: it copies the zip's bytes once into a private folder of its own (mode 700, outside the
// app's sandbox), checks that copy, in this order, the size, the SHA-256, the Ed25519 signature of
// the zip and of the release (key compiled in ClipwayCore), unpacks that same copy into a hidden
// folder next to the app, checks the new app's bundle id, version and build (higher than the
// installed one), and that its code is exactly the one the signed release announced (code
// directory hashes), and swaps both apps in one atomic rename. The old app is then deleted. Any
// failure leaves the installed app untouched.

final class Installer: NSObject, UpdaterService, @unchecked Sendable {
    /// Clipway.app, three levels above this service: Clipway.app/Contents/XPCServices/ClipwayUpdater.xpc.
    private var hostApp: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private var publicKey: String {
        #if DEBUG
        // Debug builds only: tests sign with a throwaway key, named in the Info.plist of the copy
        // they made (mac/tools/e2e-update.sh).
        if let test = Bundle(url: hostApp)?.object(forInfoDictionaryKey: "ClipwayUpdateTest") as? [String: String], let key = test["key"] { return key }
        #endif
        return Update.publicKey
    }

    func install(zipPath: String, release: Data, reply: @escaping @Sendable (String?) -> Void) {
        do {
            let r = try JSONDecoder().decode(Update.Release.self, from: release)
            try run(zip: URL(fileURLWithPath: zipPath), release: r)
            reply(nil)
        } catch let refusal as Update.Refusal {
            reply(refusal.message)
        } catch {
            reply(Update.Refusal.install.message)
        }
    }

    private func run(zip: URL, release: Update.Release) throws {
        let host = hostApp
        guard host.pathExtension == "app",
              let installedInfo = NSDictionary(contentsOf: host.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        else { throw Update.Refusal.location }

        // 1. The zip's bytes, read once (no link followed, a regular file of the announced size) and
        //    checked in memory: size, SHA-256, Ed25519. Those exact bytes are then written into a
        //    folder only this service can write, and that copy is what gets unpacked: the app's file
        //    is never read again, so changing it after the checks changes nothing.
        let data = try Self.readOnce(zip, size: release.size)
        if let refusal = Update.check(data, against: release, publicKey: publicKey) { throw refusal }
        let vault = try Self.privateFolder()
        defer { try? FileManager.default.removeItem(at: vault) }
        let copy = vault.appendingPathComponent("update.zip")
        guard FileManager.default.createFile(atPath: copy.path, contents: data, attributes: [.posixPermissions: 0o600]),
              let written = try? Data(contentsOf: copy), written == data
        else { throw Update.Refusal.install }

        // 2. Unpacked next to the app (same volume, so the swap is one rename), never quarantined,
        //    in a folder readable and writable by this user only.
        let parent = host.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else { throw Update.Refusal.location }
        let staging = parent.appendingPathComponent(".Clipway-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw Update.Refusal.location
        }
        guard Self.tool("/usr/bin/ditto", ["-x", "-k", "--noqtn", copy.path, staging.path]) else { throw Update.Refusal.unpack }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
        guard entries == ["Clipway.app"] else { throw Update.Refusal.bundle }
        let fresh = staging.appendingPathComponent("Clipway.app", isDirectory: true)

        // 3. The new app: same bundle id, announced version and build, higher build, and a valid
        //    code signature whose code directory hash is one the signed release announced.
        guard let newInfo = NSDictionary(contentsOf: fresh.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let identifier = installedInfo["CFBundleIdentifier"] as? String
        else { throw Update.Refusal.bundle }
        if let refusal = Update.checkBundle(newInfo: newInfo, installedInfo: installedInfo, version: release.version, build: release.build) {
            throw refusal
        }
        guard Update.codeMatches(fresh, identifier: identifier, cdhashes: release.cdhashes) else { throw Update.Refusal.codeSignature }
        _ = Self.tool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", fresh.path])

        // 4. One atomic swap: Clipway.app is the new app; the old one is left in the staging folder,
        //    deleted with it.
        guard renamex_np(fresh.path, host.path, UInt32(RENAME_SWAP)) == 0 else { throw Update.Refusal.install }
    }

    /// The bytes of the zip the app downloaded, read in one pass from one open file: no symbolic
    /// link followed, a regular file, exactly the announced size, never memory-mapped (a mapping
    /// would follow later writes by the app).
    private static func readOnce(_ url: URL, size: Int) throws -> Data {
        guard size > 0, size <= Update.zipMax else { throw Update.Refusal.size }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Update.Refusal.size }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) == size else { throw Update.Refusal.size }
        guard let data = try handle.read(upToCount: size + 1), data.count == size else { throw Update.Refusal.size }
        return data
    }

    /// A new folder in this service's own temporary folder, mode 700. The service runs outside the
    /// sandbox: the sandboxed app can neither read nor write there.
    private static func privateFolder() throws -> URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ClipwayUpdater-XXXXXXXX").path
        var template = Array(base.utf8CString)
        guard let made = mkdtemp(&template) else { throw Update.Refusal.install }
        return URL(fileURLWithPath: String(cString: made), isDirectory: true)
    }

    /// Runs a system tool, quietly. True when it exits with 0.
    private static func tool(_ path: String, _ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: UpdaterService.self)
        connection.exportedObject = Installer()
        connection.resume()
        return true
    }
}

let delegate = Listener()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
