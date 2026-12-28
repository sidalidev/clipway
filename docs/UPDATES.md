# Automatic updates

Since 0.4.1 both apps update themselves, like Sonne and AImpire: one `update.json` is published with each release, the apps read it and check what they download. The phone installs after a tap on Install and Android's own confirmation. Since 0.4.3 the Mac installs by itself, when you are not using Clipway. No store, no account, no identifier.

## Where it is hosted

The reference relay serves the release files, read only, from a folder on its server (`CLIPWAY_RELEASES_DIR`, mounted on `/releases` in `deploy/docker-compose.yml`):

- `GET https://clip.sidali.dev/update.json`: the manifest below, re-read at each request, 64 KB at most, `Cache-Control: public, max-age=300`.
- `GET https://clip.sidali.dev/download/clipway-<x.y.z>.apk` and `/download/clipway-mac-<x.y.z>.zip`: nothing else. The name is checked strictly (`^clipway-(mac-)?\d{1,4}\.\d{1,4}\.\d{1,4}\.(apk|zip)$`, an APK only without `mac-`, a zip only with it), links and folders are refused, a published file never changes under the same name.

The apps always ask `clip.sidali.dev`, whatever relay they use for the clipboard. A self-hosted relay without `CLIPWAY_RELEASES_DIR` answers 404 to these routes, which is fine: they are not used by the apps then.

The same files are attached to the GitHub release `v<x.y.z>`, with their `.sha256` files: Obtainium keeps following the releases, and installs the same APK, signed with the same key, so both ways work side by side.

## update.json

```json
{
  "version": "0.4.1",
  "android": { "version": "0.4.1", "versionCode": 7, "url": "https://clip.sidali.dev/download/clipway-0.4.1.apk",
               "sha256": "<SHA-256 of the APK>", "size": 4321000, "certSha256": "<SHA-256 of the signing certificate>" },
  "mac": { "version": "0.4.1", "build": 7, "url": "https://clip.sidali.dev/download/clipway-mac-0.4.1.zip",
           "sha256": "<SHA-256 of the zip>", "size": 4100000, "ed25519": "<Ed25519 signature of the zip, base64>",
           "cdhashes": ["<code directory hash of the app, one per architecture, 40 hex>"],
           "releaseEd25519": "<Ed25519 signature of the release message, base64>",
           "minimumSystemVersion": "14.0" },
  "notes": "<the CHANGELOG.md section of the version>",
  "published": "2026-11-14T18:00:00.000Z"
}
```

Written by `tools/update-manifest.mjs`, called by `tools/release.sh`.

Since 0.4.2 the Mac entry also carries `cdhashes`, the code directory hashes of the app inside the zip (one per architecture, as `codesign -dvvv --arch <arch>` prints them), and `releaseEd25519`, the Ed25519 signature, by the same update key, of the release message: the UTF-8 lines `clipway-mac-release-v1`, version, build, SHA-256 of the zip, size of the zip, and the sorted hashes joined by commas, joined by `\n` (`Update.releaseMessage`, `releaseMessage` in the tool). 0.4.1 ignores both fields and keeps checking `ed25519`, so it updates to 0.4.2 as before; 0.4.2 and later need them.

## When the apps check

At launch (Mac: 3 seconds after; phone: when the app comes to the foreground, at most once a minute), then once a day (Mac: a timer; phone: the existing watchdog alarm, no new alarm or service), again an hour after a failure. Only when **Automatic updates** is on, which is the default (Mac: Settings; phone: Settings, Updates). "Check for updates" asks at once, also when the setting is off.

The request carries no identifier: no cookie, no device id, no chain id, no system profile; the User-Agent is `Clipway-mac/<version>` or `Clipway-Android/<version>`. The server sees the IP address, as for any request (the web server in front of clip.sidali.dev keeps it 7 days, PRIVACY.md). Since 0.4.3 the Mac follows no redirect, for `update.json` or for the zip, so nothing is ever asked of another host, and it reads an answer only up to the size it expects (64 KB for the manifest, the announced size for the zip).

A newer version (Android: higher `versionCode`; Mac: higher `build`, and a macOS at least `minimumSystemVersion`) shows a banner on the phone's Home screen, and nothing downloads there before Install. On the Mac it installs by itself, as the next section says.

## Mac: when the app installs

Since 0.4.3 a newer version installs by itself, with nothing on screen: no question, no window, nothing that comes to the front. Until 0.4.2 the menu only offered it, and a Mac whose owner never opens that menu stayed on its old version. Three things hold the update back (`Update.installsItself`, ClipwayCore):

- **Clipway is in the middle of something.** An item that the relay has not stored yet, an image or a file being prepared, offered, fetched or put back together, or a window, the menu or a panel of Clipway open. An update would cut it short, so it waits.
- **Something moved less than 30 seconds ago**: an item sent or received, a copy seen, a window or the menu closed. The update never lands between two copies. What starts while the zip is on its way holds it back too: the zip is dropped, and asked for again later.
- **Automatic updates is off.** Nothing is asked of the server and nothing installs. **Check for Updates** still asks, and offers what it finds.

Meanwhile the menu offers **Update to Clipway x.y.z…** and Settings **Install x.y.z…** to whoever wants it at once: what is new, then Install or Later. Later puts it off for an hour at least. **Check for Updates…** in the menu says its answer in an alert: up to date, the newer version, or that the server could not be reached.

Before the new version opens, the old one lets go of the clipboard, the relay and the local network, so that two versions never work at the same time. What the relay receives meanwhile waits there for the new version, a second or two. The new version opens behind the other apps.

The first time the menu opens after an update, it names the version that is now installed, with **What's New…**, which opens the changelog kept in the app. It is said once. To know that an update happened, the app keeps the version it last ran.

An install that fails by itself shows no alert. A download that did not finish is tried again an hour later. One that a check refused (below) is not asked for again by itself until Clipway is opened again: the menu and Settings keep the offer and say why, and one notification says so, once per version, because there is then something to do (move Clipway to Applications, or download the new version by hand).

## Android: checks and installation

Same as Sonne's built-in update (`Updater.kt`, `UpdateCheck.kt`).

1. `url` must be exactly `https://clip.sidali.dev/download/clipway-<version>.apk`.
2. Download into the app's cache with OkHttp (no redirect followed), never more than the announced size.
3. Size and SHA-256 equal to the manifest's.
4. `getPackageArchiveInfo`: package `dev.sidali.clipway`, `versionCode` equal to the manifest's.
5. Signing certificates (`GET_SIGNING_CERTIFICATES`, `apkContentsSigners`): exactly those of the installed app, containing `certSha256`, and in release builds the certificate compiled in the app (`BuildConfig.UPDATE_CERT_SHA256`, the one in SECURITY.md, `0b48d179…a38e`). A hacked server or manifest is not enough: the signing key would be needed, and it never leaves the publisher's computer.
6. `PackageInstaller` session, `MODE_FULL_INSTALL`, `setRequireUserAction(USER_ACTION_REQUIRED)`: the system confirmation is always shown. Permission `REQUEST_INSTALL_PACKAGES`; if "Install unknown apps" is off for Clipway, the banner says so and opens the setting (GrapheneOS asks the same way). After the installation, `MY_PACKAGE_REPLACED` restarts the connection; key, history and settings stay.

Any failure deletes the file and says why in the banner (network, checksum, certificate, storage); the installed app keeps working.

## Mac: checks and installation

The Mac app is signed ad hoc (no Apple Developer ID) and sandboxed. A sandboxed app cannot replace itself, and everything it writes is quarantined, so the solution of AImpire (download, check the SHA-256, show the zip in the Finder) would leave the replacement to the person. Sparkle was considered: with an ad hoc signature its framework cannot be loaded under the hardened runtime without turning library validation off. Clipway does the third way, with no third-party code: an atomic replacement checked by SHA-256 and by an Ed25519 signature.

1. `url` must be exactly `https://clip.sidali.dev/download/clipway-mac-<version>.zip` (`Update.parse`, ClipwayCore).
2. The app downloads the zip, never more than its announced size, and checks the size, the SHA-256 and the **Ed25519 signature of the whole zip** against the public key compiled in the app (`Update.publicKey`), then writes it into its container. The private key is `~/.clipway/update-ed25519.pem` on the publisher's computer, mode 600, never in the repository or on the server.
3. The app hands the zip to **ClipwayUpdater.xpc**, an XPC service embedded in Clipway.app, reachable only by it, outside the sandbox and without any entitlement. It trusts nothing the app says, and never reads twice a file the app can write: it reads the zip once (no link followed, a regular file of the announced size, not memory-mapped), checks those bytes again (size, SHA-256, the signature of the zip and of the release), writes those same bytes into a folder of its own (mode 700, in its temporary folder, out of the app's reach), and unpacks that copy with `ditto` (without quarantine) into a hidden folder next to Clipway.app (mode 700). It then checks that the folder holds only `Clipway.app`, that its bundle id is the installed one's, that its version and build are the announced ones and its build is higher (no downgrade), and that its code signature is valid and is exactly the announced one: strict validation of every architecture and of the nested code, against the requirement `identifier "<installed bundle id>" and (cdhash H"<hash>" or ...)` built from the signed `cdhashes` (Security framework, `SecStaticCodeCheckValidityWithErrors`). An ad hoc signature proves nothing by itself; the pinned hashes do. Then it swaps the two apps in **one atomic rename** (`renamex_np`, `RENAME_SWAP`) and deletes the old one. Any failure leaves the installed app untouched.
4. The app lets go of the clipboard and the relay, opens the new version behind the other apps, and quits. The old version quits whether the new one opened or not, after three tries a second apart: its files are no longer there.

If Clipway.app sits in a folder the person cannot write to, the update says so: move Clipway to Applications, or download the zip by hand.

## Keeping the pairing across updates (Mac)

Until 0.4.0 the Mac kept the key in the login Keychain. macOS ties such an item to the code directory hash of the app that created it, and every ad hoc build has another hash: a new version could not read the key without the user's password, and lost the pairing (seen from 0.3.0 to 0.4.0).

Since 0.4.1 the chain key and the history key are sealed to a P-256 key of the Mac's **Secure Enclave** (`KeySeal`, ClipwayCore: ECDH with an ephemeral key, HKDF-SHA256, AES-256-GCM), in `Application Support/Clipway/keys` inside the app's container, files readable by the user only. The enclave key is kept as the enclave's own wrapped blob: only this Mac's Secure Enclave can use it, whatever the app's signature, so every version opens the key, and a copy of the files on another computer (a backup, a disk) opens nothing. The key is never written in clear. Another app needs macOS's permission to read Clipway's container. Erase everything deletes the sealed files and the enclave key.

Moving from 0.4.0: on its first launch, 0.4.1 reads the two Keychain items (macOS asks once per item to let the new version use them: choose Always Allow), seals them and deletes the Keychain items when macOS lets it. A Mac without a Secure Enclave keeps using the Keychain, and asks again after each update.

Tested with two successive builds of different code directory hashes: the first pairs (key sealed, no Keychain item, the 12 words and the pairing code found nowhere in the container), the update installs the second, which opens paired, with no prompt.

## Publishing a release

```bash
tools/release.sh                 # builds, tests, signs; everything in build/release/<version>/
CLIPWAY_VPS=user@host CLIPWAY_RELEASES_DIR=/path/to/releases tools/publish.sh <version>
```

`tools/release.sh` checks that the versions agree, runs the relay, ClipwayCore and Android tests, builds the signed APK (JDK of Android Studio: Homebrew's breaks Gradle) and checks its certificate, runs `.github/checks.sh`, builds the Mac app and its zip, signs the zip and writes `update.json`. `tools/publish.sh` copies the files then `update.json` to the server (each by a rename, so the manifest never points to a missing file), checks them online, and creates the GitHub release.

## Tests

- Relay: `relay/test/update.test.js` (routes, strict names, links, folders, broken manifests), `relay/test/update-manifest.test.js` (the Ed25519 signature with RFC 8032 test 1, the command line).
- Mac: `UpdateTests` (manifest, host, versions, size, checksum, signature, the RFC 8032 vector signed by Node and checked by CryptoKit, the unpacked app, when a check is due, when a newer version installs by itself, the version named after an update), `SyncEngineTests` and `DirectTests` (what counts as an item on its way), `KeySealTests`.
- Android: `UpdateCheckTest` (manifest, host, checksum, certificates, the pinned certificate equal to SECURITY.md's).
- End to end on the Mac: `mac/tools/e2e-update.sh`. It builds the Debug app twice (the version of `project.yml` and the next one), signs test releases with a key made on the spot, and tries them on copies in a temporary folder against a server on this Mac, in the sandbox and with the hardened runtime, without anybody clicking. It checks the menu, what the request carries, that no redirect is followed, every refusal (another key, a changed, longer or shorter zip, code directory hashes that are not the app's, an app that is not newer; by the app, and by the installer service alone), an update asked from the menu, and an update by itself: nothing while an item is on its way, nothing in the seconds after, then installed with no alert, the new version opened behind the other apps. A Clipway installed in /Applications is not touched. Debug builds only, never in a release: `--debug-update-install` (alerts printed and answered), `--debug-update-check`, `--debug-update-skip-app-check`, `--debug-busy [seconds]`, `--debug-menu`, and the `ClipwayUpdateTest` entry of a test copy's Info.plist (its key and its manifest on 127.0.0.1).
- Against clip.sidali.dev itself, on 28 Dec 2026: a release build of 0.4.3's code, numbered 0.4.1 and run from a temporary folder, became the published 0.4.2 by itself in 6 seconds, with the same code directory hash as the published app, and without coming to the front. After 0.4.3 was published, the same code numbered 0.4.2 and put in /Applications on a paired Mac became the published 0.4.3 by itself, in 6 seconds too, with nothing left beside it and the pairing kept. Not checked: that Open at login is still on after an update.
- Not tried by a script: what the alerts look like on screen, a window or the menu open at the moment an update is due (the rule is tested, the windows are not), and the notification of a refusal.
