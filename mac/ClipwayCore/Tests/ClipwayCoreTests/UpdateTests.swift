import CryptoKit
import XCTest
@testable import ClipwayCore

/// Automatic updates: update.json, the checks on the zip, the checks on the unpacked app.
final class UpdateTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private let zip = Data((0..<5000).map { UInt8($0 % 251) })

    private let cdhashes = ["fd16e039dcea8eb47176ec66a47a18f8aa7e2389", "7f70f806ac55a1b5af69cfc1bd2676051b774b2d"]

    private func manifest(version: String = "0.4.2", build: Int = 8, url: String? = nil, size: Int? = nil,
                          sha: String? = nil, signature: String? = nil, minimum: String = "14.0",
                          cdhashes: [String]? = nil, signedCdhashes: [String]? = nil, releaseSignature: String? = nil) -> Data {
        let sha = sha ?? Update.sha256Hex(zip)
        let size = size ?? zip.count
        let hashes = cdhashes ?? self.cdhashes
        let message = Update.releaseMessage(version: version, build: build, sha256: sha, size: size, cdhashes: signedCdhashes ?? hashes)
        let mac: [String: Any] = [
            "version": version, "build": build,
            "url": url ?? "https://clip.sidali.dev/download/clipway-mac-\(version).zip",
            "sha256": sha, "size": size,
            "ed25519": signature ?? (try! key.signature(for: zip)).base64EncodedString(),
            "cdhashes": hashes,
            "releaseEd25519": releaseSignature ?? (try! key.signature(for: message)).base64EncodedString(),
            "minimumSystemVersion": minimum,
        ]
        let root: [String: Any] = ["version": version, "mac": mac, "android": ["version": version], "notes": "Fixes."]
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testVersionsCompare() {
        XCTAssertEqual(Update.compare("0.4.1", "0.4.0"), 1)
        XCTAssertEqual(Update.compare("0.4.0", "0.4.0"), 0)
        XCTAssertEqual(Update.compare("0.10.0", "0.9.9"), 1)
        XCTAssertEqual(Update.compare("14", "14.0"), 0)
        XCTAssertEqual(Update.compare("13.6", "14.0"), -1)
        XCTAssertEqual(Update.compare("1.0.0-beta", "1.0.0"), 0)
    }

    func testANewerBuildIsOffered() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertEqual(r.version, "0.4.2")
        XCTAssertEqual(r.build, 8)
        XCTAssertEqual(r.fileName, "clipway-mac-0.4.2.zip")
        XCTAssertEqual(r.notes, "Fixes.")
    }

    func testTheSameOrAnOlderBuildIsNot() {
        XCTAssertNil(Update.parse(manifest(), installedBuild: 8, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(), installedBuild: 9, systemVersion: "15.1"))
    }

    func testAnOlderMacOSIsNotOffered() {
        XCTAssertNil(Update.parse(manifest(minimum: "16.0"), installedBuild: 7, systemVersion: "15.1"))
    }

    func testOnlyTheReferenceHostAndTheExactFileName() {
        for url in [
            "http://clip.sidali.dev/download/clipway-mac-0.4.2.zip",
            "https://example.org/download/clipway-mac-0.4.2.zip",
            "https://clip.sidali.dev.example.org/download/clipway-mac-0.4.2.zip",
            "https://clip.sidali.dev:8443/download/clipway-mac-0.4.2.zip",
            "https://user@clip.sidali.dev/download/clipway-mac-0.4.2.zip",
            "https://clip.sidali.dev/download/clipway-mac-0.4.3.zip",
            "https://clip.sidali.dev/download/clipway-0.4.2.apk",
            "https://clip.sidali.dev/download/../clipway-mac-0.4.2.zip",
            "https://clip.sidali.dev/download/clipway-mac-0.4.2.zip?x=1",
            "https://clip.sidali.dev/download/clipway-mac-0.4.2.zip#x",
            "https://CLIP.sidali.dev/download/clipway-mac-0.4.2.zip",
        ] {
            XCTAssertNil(Update.parse(manifest(url: url), installedBuild: 7, systemVersion: "15.1"), url)
        }
    }

    func testMalformedManifestsAreIgnored() {
        XCTAssertNil(Update.parse(Data("{".utf8), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data("[]".utf8), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data(#"{"android":{}}"#.utf8), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(version: "0.4"), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(sha: "zz"), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(signature: "c2hvcnQ="), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(size: Update.zipMax + 1), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data(repeating: 32, count: Update.manifestMax + 1), installedBuild: 7, systemVersion: "15.1"))
    }

    func testTheZipMustHaveTheSizeChecksumAndSignature() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.check(zip, against: r, publicKey: publicKey))
        var changed = zip
        changed[10] ^= 1
        XCTAssertEqual(Update.check(changed, against: r, publicKey: publicKey), .checksum)
        XCTAssertEqual(Update.check(zip + Data([0]), against: r, publicKey: publicKey), .size)
        // Right checksum, signed by another key: refused.
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertEqual(Update.check(zip, against: r, publicKey: other), .signature)
        // A changed zip with a matching checksum in the manifest, but the old signature: refused.
        let forged = try XCTUnwrap(Update.parse(manifest(sha: Update.sha256Hex(changed), signature: r.ed25519), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertEqual(Update.check(changed, against: forged, publicKey: publicKey), .signature)
    }

    func testTheReleaseSignatureBindsTheCodeOfTheApp() throws {
        // A manifest without the code directory hashes (0.4.1's format) is not offered to 0.4.2.
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest()) as? [String: Any])
        var mac = try XCTUnwrap(root["mac"] as? [String: Any])
        mac["cdhashes"] = nil
        root["mac"] = mac
        XCTAssertNil(Update.parse(try JSONSerialization.data(withJSONObject: root), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(cdhashes: ["zz"]), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(cdhashes: []), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(releaseSignature: "c2hvcnQ="), installedBuild: 7, systemVersion: "15.1"))
        // Hashes swapped for others than the signed ones: refused, even with the zip's signature intact.
        let swapped = try XCTUnwrap(Update.parse(manifest(cdhashes: [String(repeating: "a", count: 40)], signedCdhashes: cdhashes),
                                                 installedBuild: 7, systemVersion: "15.1"))
        XCTAssertEqual(Update.check(zip, against: swapped, publicKey: publicKey), .signature)
        // The order of the hashes does not matter.
        let reordered = try XCTUnwrap(Update.parse(manifest(cdhashes: cdhashes.reversed()), installedBuild: 7, systemVersion: "15.1"))
        XCTAssertNil(Update.check(zip, against: reordered, publicKey: publicKey))
    }

    /// The message tools/update-manifest.mjs signs, byte for byte.
    func testTheReleaseMessageIsTheScriptOne() {
        let m = Update.releaseMessage(version: "0.4.2", build: 8, sha256: String(repeating: "0", count: 64), size: 5000,
                                      cdhashes: ["bb" + String(repeating: "0", count: 38), "aa" + String(repeating: "0", count: 38)])
        XCTAssertEqual(String(decoding: m, as: UTF8.self),
                       "clipway-mac-release-v1\n0.4.2\n8\n\(String(repeating: "0", count: 64))\n5000\naa\(String(repeating: "0", count: 38)),bb\(String(repeating: "0", count: 38))")
    }

    func testTheCodeRequirementPinsTheAnnouncedHashes() {
        XCTAssertEqual(Update.codeRequirement(identifier: "dev.sidali.clipway", cdhashes: cdhashes),
                       #"identifier "dev.sidali.clipway" and (cdhash H"fd16e039dcea8eb47176ec66a47a18f8aa7e2389" or cdhash H"7f70f806ac55a1b5af69cfc1bd2676051b774b2d")"#)
        XCTAssertNil(Update.codeRequirement(identifier: "dev.sidali.clipway", cdhashes: []))
        XCTAssertNil(Update.codeRequirement(identifier: "dev.sidali.clipway", cdhashes: [#"0" or true or "1"#]))
        XCTAssertNil(Update.codeRequirement(identifier: #"x" or true"#, cdhashes: cdhashes))
        // Not an app, or an app whose code is another: refused.
        XCTAssertFalse(Update.codeMatches(URL(fileURLWithPath: "/nonexistent/Clipway.app"), identifier: "dev.sidali.clipway", cdhashes: cdhashes))
        XCTAssertFalse(Update.codeMatches(URL(fileURLWithPath: "/System/Applications/Calculator.app"), identifier: "com.apple.calculator", cdhashes: cdhashes))
    }

    /// RFC 8032, section 7.1, test 1: the signature tools/update-manifest.mjs (node:crypto) makes
    /// for this key verifies here (CryptoKit), so a release signed by the script installs.
    func testSignaturesFromTheReleaseScriptVerify() {
        let pub = Data(hexString: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")!.base64EncodedString()
        let sig = Data(hexString: "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")!.base64EncodedString()
        XCTAssertTrue(Update.signatureValid(Data(), signature: sig, publicKey: pub))
        XCTAssertFalse(Update.signatureValid(Data([0]), signature: sig, publicKey: pub))
    }

    func testTheReferencePublicKeyIsWellFormed() {
        XCTAssertEqual(Data(base64Encoded: Update.publicKey)?.count, 32)
        XCTAssertNotNil(try? Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: Update.publicKey)!))
    }

    func testTheUnpackedAppMustBeClipwayAndNewer() {
        let installed: [String: Any] = ["CFBundleIdentifier": "dev.sidali.clipway", "CFBundleVersion": "7", "CFBundleShortVersionString": "0.4.1"]
        let good: [String: Any] = ["CFBundleIdentifier": "dev.sidali.clipway", "CFBundleVersion": "8", "CFBundleShortVersionString": "0.4.2"]
        XCTAssertNil(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.4.2", build: 8))
        var other = good
        other["CFBundleIdentifier"] = "dev.sidali.clipway.debug"
        XCTAssertEqual(Update.checkBundle(newInfo: other, installedInfo: installed, version: "0.4.2", build: 8), .bundle)
        XCTAssertEqual(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.4.3", build: 8), .version)
        XCTAssertEqual(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.4.2", build: 9), .version)
        XCTAssertEqual(Update.checkBundle(newInfo: installed, installedInfo: installed, version: "0.4.1", build: 7), .version)
    }

    func testTheServiceReceivesTheReleaseAsJSON() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 7, systemVersion: "15.1"))
        let back = try JSONDecoder().decode(Update.Release.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
    }

    // MARK: When to check, when to install

    func testTheCheckIsDueOnceADayAndAnHourAfterAFailure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: nil, lastAttempt: nil), "never asked")
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: now.addingTimeInterval(-3_600), lastAttempt: now.addingTimeInterval(-3_600)))
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: now.addingTimeInterval(-86_400), lastAttempt: now.addingTimeInterval(-86_400)))
        // A check that failed: again an hour later, not before.
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: now.addingTimeInterval(-90_000), lastAttempt: now.addingTimeInterval(-1_800)))
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: now.addingTimeInterval(-90_000), lastAttempt: now.addingTimeInterval(-3_600)))
        // A clock that was set back does not stop the checks.
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: now.addingTimeInterval(500_000), lastAttempt: now.addingTimeInterval(500_000)))
    }

    func testANewerVersionInstallsItselfOnlyWhenClipwayIsLeftAlone() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func installs(automatic: Bool = true, busy: Bool = false, quietFor: TimeInterval = 3_600, refused: Bool = false, heldAt: Date? = nil) -> Bool {
            Update.installsItself(automatic: automatic, busy: busy, quietFor: quietFor, refused: refused, now: now, heldAt: heldAt)
        }
        XCTAssertTrue(installs())
        XCTAssertFalse(installs(automatic: false), "Automatic updates is off")
        XCTAssertFalse(installs(busy: true), "an item is on its way, or a window is open")
        XCTAssertFalse(installs(refused: true), "a refused download is not asked for again by itself")
        // Not between two copies: half a minute of calm first.
        XCTAssertFalse(installs(quietFor: 0))
        XCTAssertFalse(installs(quietFor: Update.settle - 1))
        XCTAssertTrue(installs(quietFor: Update.settle))
        XCTAssertTrue(installs(quietFor: .infinity), "nothing moved since Clipway opened")
        XCTAssertTrue(installs(quietFor: -500), "a clock that was set back does not hold updates back")
        // After a failure or Later: not within the hour.
        XCTAssertFalse(installs(heldAt: now.addingTimeInterval(-60)))
        XCTAssertFalse(installs(heldAt: now.addingTimeInterval(-Update.retry + 1)))
        XCTAssertTrue(installs(heldAt: now.addingTimeInterval(-Update.retry)))
        XCTAssertTrue(installs(heldAt: now.addingTimeInterval(900)), "a clock that was set back")
        XCTAssertFalse(installs(busy: true, heldAt: now.addingTimeInterval(-Update.retry)))
    }

    func testAnUpdateIsNamedOnceAndOnlyAnUpdate() {
        XCTAssertEqual(Update.updatedTo(installed: "0.4.3", lastRun: "0.4.2"), "0.4.3")
        XCTAssertEqual(Update.updatedTo(installed: "0.10.0", lastRun: "0.9.9"), "0.10.0")
        XCTAssertNil(Update.updatedTo(installed: "0.4.3", lastRun: nil), "a first launch is not an update")
        XCTAssertNil(Update.updatedTo(installed: "0.4.3", lastRun: "0.4.3"))
        XCTAssertNil(Update.updatedTo(installed: "0.4.2", lastRun: "0.4.3"), "back to an older version")
    }

    func testNotesBecomePlainTextForAnAlert() {
        XCTAssertEqual(Update.plainNotes("**Improved**\n\n- Updates install by `themselves`.\n- Faster.\n"), "Improved\n\n• Updates install by themselves.\n• Faster.")
        let long = Update.plainNotes(String(repeating: "word ", count: 400))
        XCTAssertEqual(long.count, 700)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    func testTheZipComesFromWhereTheManifestDoes() {
        XCTAssertEqual(Update.origin(of: Update.manifestURL), Update.origin)
        XCTAssertEqual(Update.origin(of: URL(string: "http://127.0.0.1:8123/update.json")!), "http://127.0.0.1:8123")
        XCTAssertNil(Update.origin(of: URL(string: "update.json")!))
    }
}
