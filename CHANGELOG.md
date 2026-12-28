# Changelog

Notes for people. The technical details live in the commit history and [docs/PROTOCOL.md](docs/PROTOCOL.md).

## 0.4.3

**New**

- On the Mac, updates install by themselves. Until now the menu only offered a new version, and a Mac whose menu nobody opens stayed on its old one. Clipway now downloads the new version, checks it as before, replaces itself and opens again, with no question, and without coming to the front. It waits until you are not using it: nothing being sent or received, no window or menu of Clipway open, and nothing copied or received for half a minute. Turn it off in Settings, Automatic updates: Clipway then looks for a new version only when you click Check for Updates, and installs it after a click.
- After an update, the Mac's menu names the new version once, with What's New.

**Improved**

- Check for Updates… in the Mac's menu says its answer: up to date, the new version with Install or Later, or that the server could not be reached. Before, it said nothing when there was nothing new.
- An update that cannot install by itself says why, under its offer in the menu, in Settings and in one notification: for example when Clipway sits in a folder it cannot write to.
- The Mac no longer follows a redirect when it checks for an update or downloads one, and never reads more than the announced size: nothing is asked of another address than clip.sidali.dev.
- Before the new version opens, the old one lets go of the clipboard and the relay, so that two versions never work at the same time.
- The privacy policy, What leaves your device and the threat model say that the Mac now downloads and installs a new version without a click, and what that changes: someone who had both Clipway's update key and its server could install code on a Mac without anybody clicking.
- The phone app is the same as 0.4.2, apart from its number and these texts.

**Known problems**

- 0.4.1 and 0.4.2 only offer updates: this one still needs a click in their menu (Update to Clipway 0.4.3…, then Install), or a download from the releases page. From 0.4.3 on, the next ones install by themselves.
- An update that is due while a window of Clipway stays open waits until the window is closed.

## Relay update (2026-12-20)

**Improved**

- The relay uses a fixed version of its WebSocket library (ws 8.23): a client could make it use more and more memory by flooding it with pings. The apps are unchanged.

## 0.4.2

**Improved**

- Safer updates on the Mac. The installer no longer reads the downloaded file twice: it checks the bytes once, keeps its own copy where the app cannot write, and unpacks that copy. It also checks that the new app's code is exactly the one Clipway's update key announced, not just any valid signature. Updating from 0.4.1 works as before.
- The relay can no longer be filled by one person. One address (or one IPv6 /64) keeps 36 MB of waiting items and 64 chains at most, its own oldest items making room first. When the relay is full, its oldest items make room instead of new ones being refused, and a new chain takes the place of the oldest one with no device connected. The relay keeps addresses in memory only, as a keyed hash that changes at each restart, and never logs them.
- On the phone, another app can no longer send to your Mac without you. When an app opens Clipway's share target or "Send to Mac" directly, instead of the system share menu, Clipway shows what would be sent, with Cancel and Send. Clipway in the share menu still sends with one tap. "Send to Mac" in the text selection menu now shows the text first too.
- The share target only reads files that another app shares, never Clipway's own files or `file://` addresses.

**Known problems**

- The update from 0.4.1 to 0.4.2 is installed by 0.4.1's installer; the new checks apply from 0.4.2 on.
- The new share confirmation is covered by unit tests, not yet tried on the Pixel with every app's share menu.

## 0.4.1

**New**

- Automatic updates, on both apps. Clipway checks clip.sidali.dev when it opens and once a day, without any identifier, and offers each new version: a banner on the phone's Home screen, a menu item on the Mac. Nothing installs before you choose Install. Turn it off in Settings, Automatic updates.
- On the phone, the new version is checked before Android installs it: same size and checksum as published, signed with the same key as the installed app, the one in SECURITY.md. Android always asks you to confirm. Obtainium keeps working as before.
- On the Mac, Clipway downloads the new version, checks its checksum and its signature with Clipway's update key, replaces itself in one step and opens again. A version that is not signed with that key is refused and the installed one keeps working.

**Improved**

- The Mac keeps the pairing across updates. The key and the history key are now sealed by the Mac's Secure Enclave instead of the Keychain, which tied them to each build and asked for your password, or lost the pairing, after an update. A copy of these files on another computer opens nothing.
- An item that the relay cannot take no longer blocks everything. Both apps check the size of every piece before sending it, and an item the relay keeps cutting the connection on now fails once, with a notification on the phone, instead of being sent again forever while nothing else gets through.
- What leaves your device and the privacy policy describe the update check.

**Known problems**

- Updating from 0.4.0 is by hand, once: download 0.4.1 from the releases page (Obtainium on the phone). On the Mac, macOS then asks once to let 0.4.1 read the key kept by 0.4.0: choose Always Allow, for each of the two items.
- The relay's update files only exist once the reference relay is redeployed with its releases folder.
- The update was tested end to end on a Mac with two debug builds through a local relay, and on Android with unit tests; not yet on the Pixel.

## 0.4.0

**New**

- Images and files from anywhere. When your phone and your Mac are not on the same network, or the other one is offline, an image or a file of 6 MB at most now goes through the relay, end-to-end encrypted and cut in pieces of 64 KB, and waits there for your other device, 24 hours at most, like a text. A photo shared from the phone on mobile data reaches the Mac.
- Directly first. On the same network, images and files still go straight from one device to the other, and the relay only passes a short encrypted note. If the other device cannot fetch it, the app sends it through the relay instead, by itself.
- On the Mac, an image copied while the phone is offline is sent through the relay, and the phone gets it when it comes back.

**Improved**

- The relay only keeps an image or a file once all its pieces arrived: one left incomplete for 2 minutes, or cut off by a lost connection, is dropped. The queue of a chain grows from 6 MB to 9 MB, so that a 6 MB photo fits; items still wait 24 hours at most, in memory only, and the other quotas do not change.
- On Android, the share menu entry is now called Clipway, so it is easy to find next to the app's icon. The tile and the text selection menu keep "Send to Mac".
- What leaves your device, the privacy policy and the threat model say when images and files go through the relay, and what it can see: how many pieces they have, so roughly how large they are, never what is inside.
- The protocol (docs/PROTOCOL.md, section 15) and the shared test vectors describe these chunked items; the relay, the phone and the Mac are tested against the same vectors.

**Known problems**

- Clipway 0.3 apps cannot read images and files sent through a 0.4 relay. The relay asks them to update; update both apps. 0.4 apps keep working with a 0.3 relay, images and files then only go directly.
- Files over 6 MB still need the same network.
- Not yet tested between a real phone and a Mac through the relay.

## 0.3.0

**New**

- No media on our servers. The relay now carries texts only, 64 KB at most, and refuses anything else. Without accounts and with end-to-end encryption, nobody can check what travels, so Clipway will not be a way to pass pictures or files around.
- Images and files go straight from one device to the other over your local network, never through a server, encrypted with a key made for that one transfer. The relay only passes a short encrypted note that tells the other device where to fetch them.
- When the two devices are not on the same network, both say so plainly: "Not sent: not on the same network" on the sending side, "Couldn't receive photo.jpg from your Mac" with the reason on the other.
- A new look, the same as the icon: Clipway's own color, Lac, light and dark, instead of the wallpaper's colors. Flat, everything rounded. Titles in Bricolage Grotesque, text in Figtree.
- A new icon: two opposite arrows on lac, the same on the phone (with a themed version), in its notifications and tile, and on the Mac.

**Improved**

- What leaves your device, About, the privacy policy and the threat model say where images and files go, and what someone on the same network can see.
- On the Mac, an image copied while the phone is offline is not sent, and the menu says why: an offer lasts 2 minutes.
- On the Mac, the Debug build is its own app, so tests never touch your key.
- First release: a signed APK, kept up to date by Obtainium from the GitHub releases, and a zip of the Mac app (signed ad hoc, no automatic update yet).

**Known problems**

- The direct transfer was tested between the Mac and the Android emulator, and with the command line client, not yet between a real phone and a Mac on Wi-Fi.
- A guest or public Wi-Fi that isolates its clients, a VPN, or the phone on mobile data stops images and files. Texts still go through the relay.
- Clipway 0.2 apps cannot send images or files through this relay any more: update both apps.

## 0.2.2

**New**

- A switch to pause Clipway, on both devices: at the top of the Home screen on the phone, and at the top of the menu bar menu and of the History window on the Mac. One tap pauses, one tap turns it back on, and the state reads On or Paused.
- Paused means nothing runs: no connection to the relay, nothing sent automatically from the Mac, nothing received, no background notification on the phone. What the other device sends meanwhile waits on the relay for 24 hours at most. It stays paused after a restart until you turn it back on, and everything then starts again as before, without asking anything.
- On the phone, the Send to Mac tile says Paused while Clipway is paused. On the Mac, the menu bar icon shows a pause sign.

## 0.2.1

**New**

- Permissions, on both devices: each one Clipway uses, with one sentence on why and which feature needs it, and its state. One tap turns it on, and when it is on, the same tap opens the exact page of the system settings where you can turn it off. On the phone: Notifications, Nearby devices, Camera and Background use, from Settings and from About. On the Mac: Bluetooth, Notifications and Open at login, in Settings.
- The state is read again each time you come back to Clipway, and a feature without its permission says calmly how to turn it back on. Clipway never asks twice in a row.

**Improved**

- On the Mac, Settings scrolls when the screen is short.

## 0.2.0

**New**

- Pair nearby: no QR code, no words to type. On the Mac, Pair a phone; on the phone next to it, Pair nearby. Both screens show the same 4-digit code: check it, press Pair on both, and the key goes to the phone over Bluetooth, encrypted. The QR code is still there (Show a code instead on the Mac, Scan a code instead on the phone), and the 12 words stay your backup.
- On the Mac, Show the key also offers Pair nearby, after Touch ID or your password, to add a phone later.
- On the Mac, Show in Dock (Settings, on by default): Clipway appears in the Dock and in Cmd Tab, and a click on its icon opens the history, or Pair a phone. Turn it off to keep Clipway in the menu bar only. It applies at once, no restart.
- On the phone (Android 13 and later), Pair nearby is the first choice when you pair. Nearby devices is asked at that tap, with one sentence on why, and Bluetooth is used only on that screen. Android 12 keeps Scan the code and the 12 words.

**Improved**

- What leaves your device says when Bluetooth is used: only while you pair, 2 minutes at most, and never for your location.
- On the phone, a nearby pairing then goes exactly like a scanned code: another relay is shown before joining, then Save to your password manager. Clear messages when Bluetooth is off, when Nearby devices is not allowed, when no Mac is found after 30 seconds, and when the Mac cancels.

**Known problems**

- Pair nearby has not been tried yet between a real phone and a Mac. Its exchange is checked without Bluetooth, against the test vectors shared by the apps.
- The first Pair nearby on the Mac asks to allow Bluetooth for Clipway.
- Android: Pair nearby was tried only on the emulator, which finds no Mac over Bluetooth, and with a Mac played inside a debug build.
- Everything listed under 0.1.0 still applies.

## 0.1.0

**New**

- Copy on your Mac, paste on your phone: texts and images reach the phone's clipboard a second later, with a quiet "Copied from your Mac".
- Send from your phone in one gesture: the Send to Mac tile in Quick Settings, Send to Mac in the text selection menu, or the share menu. Texts and images go to the Mac's clipboard.
- Files both ways, up to 25 MB each, into Downloads/Clipway: Send a file or drop on the menu bar icon on the Mac, the share menu on the phone.
- No account: your key is 12 words. The Mac shows them as a QR code that the phone scans. Save them in your password manager (Android 14 and later), print a rescue kit, or show them again behind Touch ID or the phone's lock.
- What password managers mark as secret on the Mac, and what Android marks as sensitive, is never sent.
- History of the last 50 items on each device, encrypted, with Undo, and an export to a ZIP file that opens without Clipway.
- Erase everything, on either device: the key, the history and the settings, and what waits on the relay.
- The relay: passes encrypted items between your devices, keeps them up to 24 hours in memory for a device that is offline, logs no address and no content, and runs anywhere with Docker.

**Known problems**

- The reference relay clip.sidali.dev is not online yet. Until it is, run a relay on your Mac and use the Debug build of the Mac app (see the README).
- On the phone, items not yet stored by the relay are kept in memory: if Android stops Clipway first, they stay "Sending" in history and you send them again.
- With more than one phone or Mac on the same key, a device that is offline can miss an item another device already received.
- Mac: the app is signed ad hoc (no Apple Developer ID). macOS warns the first time you open it, and after each update it asks once to let the new version read the key in the Keychain.
- No automatic updates yet, on either app.
- Not yet tested on a physical phone: scanning the code with the camera, saving the words to Proton Pass, and a full day on battery.
