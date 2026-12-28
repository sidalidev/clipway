import CryptoKit
import Foundation
import Security

/// Automatic updates of the Mac app (docs/UPDATES.md): reading `update.json`, and the checks made
/// on the downloaded zip before anything is unpacked. Used by the app and again, independently, by
/// its installer service (ClipwayUpdater.xpc), which trusts nothing the app tells it.
public enum Update {
    /// The only host updates come from, whatever relay the app uses.
    public static let host = "clip.sidali.dev"
    public static let origin = "https://\(host)"
    public static let manifestURL = URL(string: "\(origin)/update.json")!
    /// Ed25519 public key of Clipway's update key (raw 32 bytes, base64). The private half signs
    /// releases on the publisher's computer and is never in the repository or on the server.
    public static let publicKey = "UxhFUIq3/gngOvPb31KTZV5p0kQOTPMaGRhG7eqBxik="
    /// The manifest is a small file; the zip a few MB.
    public static let manifestMax = 64 * 1024
    public static let zipMax = 200 * 1024 * 1024
    /// Check at launch, then once a day; after a failure, again an hour later.
    public static let interval: TimeInterval = 86_400
    public static let retry: TimeInterval = 3_600

    /// The Mac entry of update.json, validated.
    public struct Release: Equatable, Sendable, Codable {
        public let version: String
        public let build: Int
        public let url: URL
        public let sha256: String
        public let size: Int
        public let ed25519: String
        /// Code directory hashes of the app inside the zip, one per architecture (40 lowercase hex),
        /// and the Ed25519 signature of `Update.releaseMessage` that binds them to this zip. Since
        /// 0.4.2: the installer accepts only an unpacked app whose code is exactly the one announced.
        public let cdhashes: [String]
        public let releaseEd25519: String
        public let minimumSystemVersion: String
        public let notes: String

        public init(version: String, build: Int, url: URL, sha256: String, size: Int, ed25519: String,
                    cdhashes: [String], releaseEd25519: String, minimumSystemVersion: String, notes: String) {
            self.version = version
            self.build = build
            self.url = url
            self.sha256 = sha256
            self.size = size
            self.ed25519 = ed25519
            self.cdhashes = cdhashes
            self.releaseEd25519 = releaseEd25519
            self.minimumSystemVersion = minimumSystemVersion
            self.notes = notes
        }

        /// The name the zip must have: clipway-mac-<version>.zip.
        public var fileName: String { "clipway-mac-\(version).zip" }
    }

    /// Why an update is refused.
    public enum Refusal: Error, Equatable, Sendable {
        case size, checksum, signature, bundle, version, codeSignature, location, unpack, install

        public var message: String {
            switch self {
            case .size: "The download does not have the announced size."
            case .checksum: "The download does not match the published checksum."
            case .signature: "The download is not signed with Clipway's key."
            case .bundle: "The download does not contain Clipway."
            case .version: "The download is not a newer version."
            case .codeSignature: "The new app's code signature is not valid."
            case .location: "Clipway cannot replace itself in this folder. Move it to Applications, or download the new version by hand."
            case .unpack: "The download could not be unpacked."
            case .install: "The new version could not be put in place."
            }
        }
    }

    /// How long Clipway must have been left alone before a newer version installs by itself.
    public static let settle: TimeInterval = 30

    // MARK: When to check

    /// Whether the periodic check is due: a day after the last answer, and never less than an hour
    /// after the last try, which is when a failed one is tried again. A clock that was set back
    /// does not stop the checks.
    public static func checkDue(now: Date, lastCheck: Date?, lastAttempt: Date?) -> Bool {
        if let lastCheck, (0..<interval).contains(now.timeIntervalSince(lastCheck)) { return false }
        if let lastAttempt, (0..<retry).contains(now.timeIntervalSince(lastAttempt)) { return false }
        return true
    }

    // MARK: When to install

    /// Whether a newer version installs by itself now. Only when Automatic updates is on, and
    /// never in the middle of something. `busy`: an item is on its way, or a window or the menu of
    /// Clipway is open. `quietFor`: how long ago anything last moved (an item, a copy, a window);
    /// the update waits for `settle` seconds of calm, so that it never lands between two copies.
    /// A download that was refused is not asked for again by itself (it would be refused again).
    /// `heldAt`: when an install last failed, or was put off with Later: not by itself again
    /// within the hour.
    public static func installsItself(automatic: Bool, busy: Bool, quietFor: TimeInterval, refused: Bool, now: Date, heldAt: Date?) -> Bool {
        guard automatic, !busy, !refused, !(0..<settle).contains(quietFor) else { return false }
        if let heldAt, (0..<retry).contains(now.timeIntervalSince(heldAt)) { return false }
        return true
    }

    /// The version to name once in the menu after an update: the installed one, when the version
    /// that ran before it was older. Nothing on a first launch, nor after a return to an older version.
    public static func updatedTo(installed: String, lastRun: String?) -> String? {
        guard let lastRun, compare(lastRun, installed) < 0 else { return nil }
        return installed
    }

    // MARK: Versions

    /// Compares "x.y.z" versions part by part (a missing part is 0, a suffix after "-" or "+" is ignored).
    public static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ v: String) -> [Int] {
            let core = v.trimmingCharacters(in: .whitespaces).split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? ""
            return core.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let d = (i < x.count ? x[i] : 0) - (i < y.count ? y[i] : 0)
            if d != 0 { return d < 0 ? -1 : 1 }
        }
        return 0
    }

    // MARK: Manifest

    /// Reads update.json and returns the Mac release if it is valid and newer than the installed
    /// build (CFBundleVersion, which is authoritative), and runs on this macOS; nil otherwise.
    /// `origin`: where the zip must come from (tests of debug builds use a local relay).
    public static func parse(_ data: Data, installedBuild: Int, systemVersion: String, origin: String = Update.origin) -> Release? {
        guard data.count <= manifestMax,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mac = root["mac"] as? [String: Any],
              let version = mac["version"] as? String, isVersion(version),
              let build = mac["build"] as? Int, build > 0,
              let urlText = mac["url"] as? String, let url = URL(string: urlText),
              let sha = (mac["sha256"] as? String)?.lowercased(), isHex64(sha),
              let size = mac["size"] as? Int, size > 0, size <= zipMax,
              let signature = mac["ed25519"] as? String, let raw = Data(base64Encoded: signature), raw.count == 64,
              let cdhashes = mac["cdhashes"] as? [String], (1...cdhashesMax).contains(cdhashes.count), cdhashes.allSatisfy(isHex40),
              let releaseSignature = mac["releaseEd25519"] as? String, Data(base64Encoded: releaseSignature)?.count == 64
        else { return nil }
        let minimum = (mac["minimumSystemVersion"] as? String) ?? "14.0"
        let notes = String(((root["notes"] as? String) ?? "").prefix(2000))
        let release = Release(version: version, build: build, url: url, sha256: sha, size: size, ed25519: signature,
                              cdhashes: cdhashes, releaseEd25519: releaseSignature, minimumSystemVersion: minimum, notes: notes)
        guard urlAllowed(url, fileName: release.fileName, origin: origin) else { return nil }
        guard build > installedBuild else { return nil }
        guard compare(systemVersion, minimum) >= 0 else { return nil }
        return release
    }

    /// https://clip.sidali.dev/download/clipway-mac-<version>.zip, exactly: never another address
    /// slipped into the manifest.
    public static func urlAllowed(_ url: URL, fileName: String, origin: String = Update.origin) -> Bool {
        url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
            && url.path == "/download/\(fileName)" && url.absoluteString == "\(origin)/download/\(fileName)"
    }

    static func isVersion(_ v: String) -> Bool {
        let parts = v.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts.allSatisfy { !$0.isEmpty && $0.count <= 4 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    static func isHex64(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isHex40(_ s: String) -> Bool {
        s.utf8.count == 40 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// One code directory hash per architecture of the app (arm64, x86_64), a few at most.
    static let cdhashesMax = 4

    /// What `releaseEd25519` signs: the zip and the code it must unpack to, as tools/update-manifest.mjs
    /// writes it. Lines joined by "\n", hashes sorted and joined by ",".
    public static func releaseMessage(version: String, build: Int, sha256: String, size: Int, cdhashes: [String]) -> Data {
        Data(["clipway-mac-release-v1", version, String(build), sha256, String(size), cdhashes.sorted().joined(separator: ",")]
            .joined(separator: "\n").utf8)
    }

    // MARK: Checks on the downloaded zip

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Ed25519 signature of the whole zip, by the key whose public half is `publicKey`.
    public static func signatureValid(_ data: Data, signature: String, publicKey: String = Update.publicKey) -> Bool {
        guard let raw = Data(base64Encoded: publicKey), raw.count == 32,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              let sig = Data(base64Encoded: signature), sig.count == 64
        else { return false }
        return key.isValidSignature(sig, for: data)
    }

    /// The announced size, then the SHA-256, then the Ed25519 signature. nil when all pass.
    public static func check(_ data: Data, against release: Release, publicKey: String = Update.publicKey) -> Refusal? {
        guard data.count == release.size, data.count <= zipMax else { return .size }
        let digest = Data(SHA256.hash(data: data))
        guard let expected = Data(hexString: release.sha256), digest.count == expected.count,
              zip(digest, expected).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0
        else { return .checksum }
        guard signatureValid(data, signature: release.ed25519, publicKey: publicKey) else { return .signature }
        let message = releaseMessage(version: release.version, build: release.build, sha256: release.sha256, size: release.size,
                                     cdhashes: release.cdhashes)
        guard release.cdhashes.allSatisfy(isHex40),
              signatureValid(message, signature: release.releaseEd25519, publicKey: publicKey)
        else { return .signature }
        return nil
    }

    /// The code requirement of the unpacked app: the installed bundle id, and one of the announced
    /// code directory hashes. nil if an input is malformed.
    public static func codeRequirement(identifier: String, cdhashes: [String]) -> String? {
        guard !cdhashes.isEmpty, cdhashes.count <= cdhashesMax, cdhashes.allSatisfy(isHex40),
              !identifier.isEmpty, identifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") })
        else { return nil }
        return "identifier \"\(identifier)\" and (" + cdhashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ") + ")"
    }

    /// The app at `url` has a valid code signature (strict, every architecture, nested code such as
    /// the installer service included) and satisfies `codeRequirement`: its code is exactly the one
    /// the signed release announced, whatever an ad hoc signature would otherwise accept.
    public static func codeMatches(_ url: URL, identifier: String, cdhashes: [String]) -> Bool {
        guard let text = codeRequirement(identifier: identifier, cdhashes: cdhashes) else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess
    }

    /// What the unpacked app must be: the same bundle id as the installed one, the announced
    /// version and build, and a build higher than the installed one. nil when all pass.
    public static func checkBundle(newInfo: [String: Any], installedInfo: [String: Any], version: String, build: Int) -> Refusal? {
        guard let id = newInfo["CFBundleIdentifier"] as? String, id == installedInfo["CFBundleIdentifier"] as? String else { return .bundle }
        guard let newBuild = (newInfo["CFBundleVersion"] as? String).flatMap(Int.init),
              let oldBuild = (installedInfo["CFBundleVersion"] as? String).flatMap(Int.init),
              newBuild == build, newBuild > oldBuild,
              newInfo["CFBundleShortVersionString"] as? String == version
        else { return .version }
        return nil
    }
}

extension Update {
    /// The notes of a release (a section of CHANGELOG.md) without Markdown marks, cut to what an
    /// alert can show.
    public static func plainNotes(_ markdown: String, limit: Int = 700) -> String {
        let plain = markdown.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .split(separator: "\n", omittingEmptySubsequences: false).map { line in
                line.hasPrefix("- ") ? "• " + line.dropFirst(2) : Substring(line)
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count <= limit ? plain : plain.prefix(limit - 1).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// Where a manifest comes from, as "scheme://host[:port]": the zip must come from there too.
    public static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return nil }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
}

extension Data {
    /// Lowercase or uppercase hex, even length; nil otherwise.
    init?(hexString: String) {
        guard hexString.utf8.count % 2 == 0 else { return nil }
        var out = Data(capacity: hexString.utf8.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        self = out
    }
}

/// The installer service's interface (ClipwayUpdater.xpc). The app downloads and checks the zip,
/// then asks the service to install it; the service checks everything again on its own.
@objc public protocol UpdaterService {
    /// Installs the zip at `zipPath` in place of the app that embeds the service. `release` is the
    /// JSON of an `Update.Release`. Replies nil on success, or the message of the refusal.
    func install(zipPath: String, release: Data, reply: @escaping @Sendable (String?) -> Void)
}
