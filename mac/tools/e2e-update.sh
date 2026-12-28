#!/usr/bin/env bash
# End-to-end test of the Mac app's automatic updates (docs/UPDATES.md), on this Mac, without
# clip.sidali.dev.
#
#   mac/tools/e2e-update.sh
#
# It builds the Debug app twice, the version of project.yml and the next one (build + 1), and tries
# updates on copies in a temporary folder. A server on this Mac plays the relay's two routes,
# /update.json and /download/<file>. The releases it offers are signed with a key made on the
# spot: Clipway's own update key is never read.
#
# The Debug build is its own app for macOS (dev.sidali.clipway.debug). A copy made here says in its
# Info.plist that it is a test: it trusts the test key, reads its manifest from the local server,
# opens no window, stays out of the Dock, and leaves the clipboard and the relay alone
# (Updater.test). It runs as a release does, in the sandbox and with the hardened runtime. A
# Clipway installed in /Applications is never touched, and keeps running: the last check says so.
#
# It checks:
#   1. The menu: Check for Updates… above About Clipway; the version an update brought, with
#      What's New…; Update to Clipway x.y.z… while an item is on its way, and nothing downloaded
#      meanwhile.
#   2. The request: no cookie, no cache, User-Agent Clipway-mac/<version>.
#   3. Automatic updates off: nothing is asked at launch. Check for Updates… asks all the same,
#      and says the answer: up to date, or that the server could not be reached.
#   4. A redirect is never followed, for update.json or for the zip.
#   5. Refused, each time with the alert that says why and the installed copy left as it was: a zip
#      signed by another key and a changed zip (by the app, then by the installer service alone), a
#      release whose signed code directory hashes are not the app's, an app that is not newer than
#      announced, a zip longer or shorter than announced. Refused when Clipway installs by itself:
#      no alert, the reason under the offer in the menu, and the zip not asked for a second time.
#      A zip that is not there: no alert either, and not asked for again at once.
#   6. The update from the menu, from Check for Updates… to Install: the copy becomes the new
#      build, file for file, the old version quits and the new one opens, behind the other apps,
#      and asks the server in its turn.
#   7. The update by itself: nothing while an item is on its way, nothing in the first seconds
#      after it arrived, then the same as 6 with no question and no alert.
#
# Nobody clicks: with --debug-update-install the app prints its alerts and answers them with their
# first button. --debug-busy plays an item on its way. What the alerts look like on screen is not
# checked here.
#
# Needs: Xcode, node.
set -euo pipefail
export LANG=en_US.UTF-8
cd "$(dirname "$0")/.."
ROOT="$(cd .. && pwd)"
SYSTEM_APP="/Applications/Clipway.app"

pass=0
fail=0
ok() { echo "  ok    $*"; pass=$((pass + 1)); }
ko() { echo "  FAIL  $*"; fail=$((fail + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else ko "$1: expected '$3', got '$2'"; fi; }

read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }
cdhash() { codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'; }
# The code directory hash of each architecture, joined by commas, as tools/release.sh reads them.
cdhashes() {
  local out="" arch
  for arch in $(lipo -archs "$1/Contents/MacOS/Clipway"); do
    out="${out:+$out,}$(codesign -dvvv --arch "$arch" "$1" 2>&1 | sed -n 's/^CDHash=//p')"
  done
  echo "$out"
}
# One line that changes if any file of the app does.
seal() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d' ' -f1); }
# The processes whose executable is exactly this file, one PID per line.
running() { ps -axww -o pid=,comm= | awk -v exe="$1" '{ pid = $1; sub(/^[ ]*[0-9]+[ ]+/, ""); if ($0 == exe) print pid }'; }

OLD="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION: "([^"]+)".*/\1/p' project.yml | head -1)"
OLD_BUILD="$(sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION: "([^"]+)".*/\1/p' project.yml | head -1)"
[[ "$OLD" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$OLD_BUILD" =~ ^[0-9]+$ ]] || { echo "project.yml: version or build not read"; exit 1; }
IFS=. read -r major minor patch <<< "$OLD"
NEW="$major.$minor.$((patch + 1))"
NEW_BUILD=$((OLD_BUILD + 1))

# What is installed in /Applications, to check at the end that nothing here touched it.
system_cdhash=""
system_pids=""
if [ -d "$SYSTEM_APP" ]; then
  system_cdhash="$(cdhash "$SYSTEM_APP")"
  system_pids="$(running "$SYSTEM_APP/Contents/MacOS/Clipway" | tr '\n' ' ')"
fi

# Everything happens in a new folder, removed at the end. Its real path: the processes are found by it.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/clipway-e2e-update.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
[[ "$WORK" == */clipway-e2e-update.* ]] || { echo "unexpected temporary folder: $WORK"; exit 1; }
INSTALLED="$WORK/installed/Clipway.app"
EXE="$INSTALLED/Contents/MacOS/Clipway"
mkdir -p "$WORK/installed" "$WORK/old" "$WORK/new" "$WORK/www" "$WORK/cases"
app_pid=""
server_pid=""
stop_app() {
  [ -n "$app_pid" ] && kill "$app_pid" 2>/dev/null && wait "$app_pid" 2>/dev/null || true
  app_pid=""
}
finished=""
cleanup() {
  stop_app
  # The version an update opened, if it is still there: only processes started from this folder.
  for pid in $(running "$EXE"); do kill "$pid" 2>/dev/null || true; done
  [ -n "$server_pid" ] && kill "$server_pid" 2>/dev/null && wait "$server_pid" 2>/dev/null || true
  if [ "$fail" != 0 ] || [ -z "$finished" ]; then
    cp "$WORK/app.log" "${TMPDIR:-/tmp}/clipway-e2e-update-app.log" 2>/dev/null || true
    cp "$WORK/requests.log" "${TMPDIR:-/tmp}/clipway-e2e-update-requests.log" 2>/dev/null || true
  fi
  rm -rf "$WORK"
  # A script that stops on an error would otherwise end with the status of this cleanup: success.
  [ -n "$finished" ] || { echo "The test stopped before its end."; exit 1; }
}
trap cleanup EXIT

# The server: the relay's two routes, files from $WORK/www, every request written down. It sets a
# cookie with each answer, which must never come back.
cat > "$WORK/server.mjs" <<'EOF'
import http from "node:http";
import { appendFileSync, existsSync, readFileSync } from "node:fs";
import path from "node:path";

const [root, log] = process.argv.slice(2);
const server = http.createServer((req, res) => {
  const h = req.headers;
  appendFileSync(log, JSON.stringify({ path: req.url, host: h.host ?? "", agent: h["user-agent"] ?? "", cookie: h.cookie ?? "",
    cache: h["cache-control"] ?? "", language: h["accept-language"] ?? "" }) + "\n");
  const cookie = { "Set-Cookie": "session=1; Path=/" };
  const moved = (to) => { res.writeHead(302, { Location: to, ...cookie }); res.end(); };
  const file = (name) => {
    const full = path.join(root, path.basename(name));
    if (!existsSync(full)) { res.writeHead(404, cookie); res.end(); return; }
    const body = readFileSync(full);
    res.writeHead(200, { "Content-Type": "application/octet-stream", "Content-Length": body.length, ...cookie });
    res.end(body);
  };
  // "elsewhere": update.json is answered with a redirect; "zip-elsewhere": the zip is. Both lead
  // to the right file, on this same server: a redirect is not followed even so.
  if (req.url === "/update.json") {
    if (existsSync(path.join(root, "elsewhere"))) moved("/moved/update.json"); else file("update.json");
  } else if (req.url.startsWith("/download/")) {
    if (existsSync(path.join(root, "zip-elsewhere"))) moved(`/moved/${path.basename(req.url)}`); else file(req.url);
  } else if (req.url.startsWith("/moved/")) file(req.url);
  else { res.writeHead(404); res.end(); }
});
server.listen(0, "127.0.0.1", () => console.log(server.address().port));
EOF
: > "$WORK/requests.log"
node "$WORK/server.mjs" "$WORK/www" "$WORK/requests.log" > "$WORK/port" &
server_pid=$!
for _ in $(seq 50); do [ -s "$WORK/port" ] && break; sleep 0.1; done
PORT="$(cat "$WORK/port")"
[[ "$PORT" =~ ^[0-9]+$ ]] || { echo "the local server did not start"; exit 1; }
ORIGIN="http://127.0.0.1:$PORT"
MANIFEST_URL="$ORIGIN/update.json"

# Two keys made for this run: the one the copies trust, and another one.
node -e '
const { generateKeyPairSync } = require("node:crypto");
const { writeFileSync } = require("node:fs");
for (const file of process.argv.slice(1)) {
  writeFileSync(file, generateKeyPairSync("ed25519").privateKey.export({ type: "pkcs8", format: "pem" }), { mode: 0o600 });
}' "$WORK/test-key.pem" "$WORK/other-key.pem"
public_of() {
  node -e 'import(process.argv[2]).then((m) => console.log(m.publicKeyBase64(require("node:fs").readFileSync(process.argv[1], "utf8"))))' \
    "$1" "$ROOT/tools/update-manifest.mjs"
}
TEST_PUBLIC="$(public_of "$WORK/test-key.pem")"
OTHER_PUBLIC="$(public_of "$WORK/other-key.pem")"

# A copy for the test: its Info.plist names the test key and the local manifest. The signature is
# made again, ad hoc, with the same entitlements, and with the hardened runtime a release has
# (Xcode leaves it out of ad hoc Debug builds), for the installer service too.
prepare() {
  /usr/libexec/PlistBuddy -c "Add :ClipwayUpdateTest dict" -c "Add :ClipwayUpdateTest:key string $TEST_PUBLIC" \
    -c "Add :ClipwayUpdateTest:manifest string $MANIFEST_URL" "$1/Contents/Info.plist"
  local code
  for code in "$1/Contents/XPCServices/ClipwayUpdater.xpc" "$1"; do
    codesign --force --sign - --options runtime --preserve-metadata=identifier,entitlements "$code" 2>/dev/null
    [[ "$(codesign -dvvv "$code" 2>&1 | sed -n 's/^CodeDirectory.*flags=//p')" == *runtime* ]] || { echo "no hardened runtime on $code"; exit 1; }
  done
  codesign --verify --deep --strict "$1"
  [[ "$(codesign -d --entitlements - --xml "$1" 2>/dev/null)" == *com.apple.security.app-sandbox* ]] || { echo "the copy lost its sandbox"; exit 1; }
}

# Built as one executable, without the separate library Xcode gives Debug builds: the hardened
# runtime would not load it.
echo "Building the Debug app twice: $OLD ($OLD_BUILD), then $NEW ($NEW_BUILD)"
./build.sh debug ENABLE_DEBUG_DYLIB=NO > /dev/null
ditto build/Clipway.app "$WORK/old/Clipway.app"
./build.sh debug ENABLE_DEBUG_DYLIB=NO MARKETING_VERSION="$NEW" CURRENT_PROJECT_VERSION="$NEW_BUILD" > /dev/null
ditto build/Clipway.app "$WORK/new/Clipway.app"
# mac/build is left as ./build.sh debug leaves it.
./build.sh debug > /dev/null
for pair in "old:$OLD:$OLD_BUILD" "new:$NEW:$NEW_BUILD"; do
  IFS=: read -r name version build <<< "$pair"
  app="$WORK/$name/Clipway.app"
  [ "$(read_plist "$app" CFBundleIdentifier)" = "dev.sidali.clipway.debug" ] || { echo "$name: not the Debug app"; exit 1; }
  [ "$(read_plist "$app" CFBundleShortVersionString) ($(read_plist "$app" CFBundleVersion))" = "$version ($build)" ] || { echo "$name: not $version ($build)"; exit 1; }
  prepare "$app"
done
OLD_HASHES="$(cdhashes "$WORK/old/Clipway.app")"
NEW_HASHES="$(cdhashes "$WORK/new/Clipway.app")"
[ "$OLD_HASHES" != "$NEW_HASHES" ] || { echo "the two builds have the same code directory hash"; exit 1; }
ditto "$WORK/old/Clipway.app" "$INSTALLED"
PRISTINE="$(seal "$INSTALLED")"

# The releases the server will offer, one folder each: update.json and the zip it names. The
# manifest also names an APK, which the Mac never asks for: any file does.
printf '**New**\n\n- A version made to test updates.\n' > "$WORK/notes.md"
release() { # release NAME ZIP VERSION BUILD CDHASHES KEY PUBLIC
  printf 'not an app' > "$WORK/cases/$1/clipway-$3.apk"
  node "$ROOT/tools/update-manifest.mjs" --version "$3" --out "$WORK/cases/$1" --notes "$WORK/notes.md" \
    --apk "$WORK/cases/$1/clipway-$3.apk" --version-code "$4" --cert-sha256 "$(printf 'ab%.0s' $(seq 32))" \
    --zip "$2" --mac-build "$4" --cdhashes "$5" --key "$6" --public-key "$7" --base "$ORIGIN" > /dev/null
}
mkdir -p "$WORK/cases/good" "$WORK/cases/otherkey" "$WORK/cases/wronghash" "$WORK/cases/older" "$WORK/cases/same"
ZIP="$WORK/cases/good/clipway-mac-$NEW.zip"
pack() { (cd "$WORK/$1" && ditto -c -k --keepParent Clipway.app "$2"); } # as tools/release.sh does
pack new "$ZIP"
release good "$ZIP" "$NEW" "$NEW_BUILD" "$NEW_HASHES" "$WORK/test-key.pem" "$TEST_PUBLIC"
# Signed by a key the copies do not trust.
release otherkey "$ZIP" "$NEW" "$NEW_BUILD" "$NEW_HASHES" "$WORK/other-key.pem" "$OTHER_PUBLIC"
# Rightly signed, but the code directory hashes announced are those of another app.
release wronghash "$ZIP" "$NEW" "$NEW_BUILD" "$OLD_HASHES" "$WORK/test-key.pem" "$TEST_PUBLIC"
# Rightly signed and announced as the new build, but the app inside is the installed one.
pack old "$WORK/cases/older/clipway-mac-$NEW.zip"
release older "$WORK/cases/older/clipway-mac-$NEW.zip" "$NEW" "$NEW_BUILD" "$OLD_HASHES" "$WORK/test-key.pem" "$TEST_PUBLIC"
# The build that is installed, announced again.
pack old "$WORK/cases/same/clipway-mac-$OLD.zip"
release same "$WORK/cases/same/clipway-mac-$OLD.zip" "$OLD" "$OLD_BUILD" "$OLD_HASHES" "$WORK/test-key.pem" "$TEST_PUBLIC"

serve() { # serve CASE [ZIP]: what the server answers from now on
  rm -f "$WORK/www/"*
  cp "$WORK/cases/$1/update.json" "$WORK/www/update.json"
  cp "${2:-$ZIP}" "$WORK/www/clipway-mac-$NEW.zip"
  : > "$WORK/requests.log"
}
start_app() {
  : > "$WORK/app.log"
  "$EXE" "$@" >> "$WORK/app.log" 2>&1 &
  app_pid=$!
}
wait_log() { # wait_log PATTERN SECONDS
  for _ in $(seq $(($2 * 10))); do grep -q -- "$1" "$WORK/app.log" 2>/dev/null && return 0; sleep 0.1; done
  return 1
}
# The menu printed after the last check, its items joined by "|".
menu_after_check() { sed -n '/clipway: update check/,$p' "$WORK/app.log" | sed -n 's/^clipway: menu: //p' | paste -sd '|' -; }
# The menu printed after an install that failed by itself.
menu_after_failure() { sed -n '/clipway: update failed/,$p' "$WORK/app.log" | sed -n 's/^clipway: menu: //p' | paste -sd '|' -; }
requests() { grep -c "\"path\":\"$1" "$WORK/requests.log" || true; }
# Whether the app in front of the others is the test copy.
in_front() { [[ "$(lsappinfo info -only bundlepath "$(lsappinfo front)" 2>/dev/null)" == *"$WORK"* ]]; }
untouched() { # untouched WHAT
  [ "$(seal "$INSTALLED")" = "$PRISTINE" ] && [ "$(ls -A "$WORK/installed")" = "Clipway.app" ] && codesign --verify --deep --strict "$INSTALLED" 2>/dev/null \
    && ok "$1: the installed copy is as it was, nothing left beside it" || ko "$1: the installed copy changed"
}
refused() { # refused WHAT MESSAGE ARGUMENTS...: asked from the menu, as Check for Updates… then Install
  local what="$1" message="$2"
  shift 2
  start_app --debug-update-install --debug-update-check "$@"
  wait_log "^clipway: alert: Update not installed | $message Clipway keeps working with the current version.$" 30 \
    && ok "$what: refused, and the alert says \"$message\"" \
    || ko "$what: not refused as expected ($(grep -E 'clipway: (update|alert)' "$WORK/app.log" | tail -1))"
  stop_app
  untouched "$what"
}
HEAD="Not paired|---|Pair a phone…|Join with 12 words…|Settings…|---"
TAIL="About Clipway|What leaves your device|---|Quit Clipway"

echo "Local server $ORIGIN, test copy $(read_plist "$INSTALLED" CFBundleShortVersionString) ($(read_plist "$INSTALLED" CFBundleVersion))"

# 1 and 2. Nothing newer: the menu, and what the request carries.
serve same
start_app --debug-menu
wait_log "clipway: update check: no newer version (HTTP 200)" 20 && ok "a build that is not newer is not offered" || ko "no answer to the check ($(tail -1 "$WORK/app.log"))"
sleep 0.5
stop_app
check "the menu: Check for Updates…, above About Clipway" "$(menu_after_check)" "$HEAD|Check for Updates…|$TAIL"
first="$(head -1 "$WORK/requests.log")"
check "the manifest is asked at the relay's route" "$(sed -E 's/.*"path":"([^"]*)".*/\1/' <<< "$first")" "/update.json"
check "User-Agent" "$(sed -E 's/.*"agent":"([^"]*)".*/\1/' <<< "$first")" "Clipway-mac/$OLD"
check "no cache" "$(sed -E 's/.*"cache":"([^"]*)".*/\1/' <<< "$first")" "no-cache"
check "the only language announced" "$(sed -E 's/.*"language":"([^"]*)".*/\1/' <<< "$first")" "en"
[ "$(requests /)" = 1 ] && ok "one request, and nothing else is asked" || ko "unexpected requests: $(cat "$WORK/requests.log")"
grep -q "clipway: link\|clipway: pasteboard" "$WORK/app.log" && ko "the test copy touched the relay or the clipboard" || ok "the test copy leaves the clipboard and the relay alone"

# 3. Automatic updates off (as the switch in Settings sets it): nothing is asked.
: > "$WORK/requests.log"
start_app -automaticUpdates NO --debug-menu
sleep 6
stop_app
[ ! -s "$WORK/requests.log" ] && ok "Automatic updates off: nothing asked at launch" || ko "a request was made with Automatic updates off"
start_app -automaticUpdates NO --debug-update-install --debug-update-check
wait_log "^clipway: alert: Clipway is up to date | Clipway $OLD is the newest version.$" 20 && [ "$(requests /)" = 1 ] \
  && ok "Check for Updates… asks all the same, and says that Clipway is up to date" || ko "no answer to Check for Updates… ($(tail -1 "$WORK/app.log"))"
stop_app

# 1, again. The version an update brought is named in the menu (said once: Updater.noticed).
start_app -updatedTo "$OLD" --debug-menu
wait_log "clipway: update check: no newer version (HTTP 200)" 20 || true
sleep 0.5
stop_app
check "after an update, the menu names the version and offers What's New…" "$(menu_after_check)" "$HEAD|Updated to Clipway $OLD|What's New…|Check for Updates…|$TAIL"

# 1, again. A newer version while an item is on its way: the menu offers it, and nothing is
# downloaded meanwhile.
serve good
start_app --debug-menu --debug-busy
wait_log "clipway: update check: $NEW ($NEW_BUILD) is available" 20 && ok "a newer build is found" || ko "the newer build was not found ($(tail -1 "$WORK/app.log"))"
sleep 12
stop_app
check "an item is on its way: the menu offers Update to Clipway ${NEW}…" "$(menu_after_check)" "$HEAD|Update to Clipway ${NEW}…|$TAIL"
[ "$(requests /download/)" = 0 ] && ! grep -q "^clipway: alert:" "$WORK/app.log" \
  && ok "nothing is downloaded and nothing is asked while an item is on its way" || ko "the zip was downloaded in the middle of something, or an alert came up"
untouched "a check in the middle of something"

# 4. A redirect is not followed, even to this same server.
serve good
touch "$WORK/www/elsewhere"
start_app
wait_log "clipway: update check failed" 20 && [ "$(requests /)" = 1 ] && ok "a redirect of update.json is not followed, and the check fails" \
  || ko "the redirect was followed, or the check did not fail ($(cat "$WORK/requests.log"))"
stop_app
start_app --debug-update-install --debug-update-check
wait_log "^clipway: alert: Couldn't check for updates | Clipway couldn't reach clip.sidali.dev. Check your connection and try again.$" 20 \
  && ok "Check for Updates… says that the server could not be reached" || ko "no alert for a check that failed ($(tail -1 "$WORK/app.log"))"
stop_app
serve good
touch "$WORK/www/zip-elsewhere"
start_app --debug-update-install --debug-update-check
wait_log "^clipway: alert: Update not installed | The download did not finish. Check your connection and try again. Clipway keeps working with the current version.$" 30 \
  && [ "$(requests /download/)" = 1 ] && [ "$(requests /moved/)" = 0 ] \
  && ok "a redirect of the zip is not followed, and the update is not installed" || ko "the zip's redirect was followed ($(cat "$WORK/requests.log"))"
stop_app
untouched "a zip behind a redirect"
grep -q '"cookie":"[^"]' "$WORK/requests.log" && ko "the cookie the server sets came back" || ok "the cookie the server sets never comes back"

# 5. Refusals.
serve otherkey
refused "a zip signed by another key" "The download is not signed with Clipway's key."
serve otherkey
refused "the same, the app's own check skipped (the installer service alone)" "The download is not signed with Clipway's key." --debug-update-skip-app-check
serve wronghash
refused "code directory hashes that are not the app's" "The new app's code signature is not valid."
serve older "$WORK/cases/older/clipway-mac-$NEW.zip"
refused "an app that is not newer than announced" "The download is not a newer version."
cp "$ZIP" "$WORK/changed.zip"
printf 'X' | dd of="$WORK/changed.zip" bs=1 seek=$(($(stat -f %z "$ZIP") / 2)) conv=notrunc 2>/dev/null
serve good "$WORK/changed.zip"
refused "a changed zip" "The download does not match the published checksum."
serve good "$WORK/changed.zip"
refused "the same, the app's own check skipped (the installer service alone)" "The download does not match the published checksum." --debug-update-skip-app-check
cat "$ZIP" "$WORK/notes.md" > "$WORK/longer.zip"
serve good "$WORK/longer.zip"
refused "a zip longer than announced" "The download does not have the announced size."
head -c $(($(stat -f %z "$ZIP") - 10)) "$ZIP" > "$WORK/shorter.zip"
serve good "$WORK/shorter.zip"
refused "a zip shorter than announced, the app's own check skipped (the installer service alone)" "The download does not have the announced size." --debug-update-skip-app-check

# 5, again. Refused when Clipway installs by itself: no alert, the reason in the menu.
serve otherkey
start_app --debug-menu
wait_log "^clipway: update failed: The download is not signed with Clipway's key.$" 30 \
  && ok "by itself, a zip signed by another key: refused" || ko "by itself: not refused as expected ($(grep -E 'clipway: (update|alert)' "$WORK/app.log" | tail -1))"
sleep 12
stop_app
grep -q "^clipway: alert:" "$WORK/app.log" && ko "by itself: an alert came up" || ok "by itself: no alert"
check "the menu keeps the offer, and says why under it" "$(menu_after_failure)" "$HEAD|Update to Clipway ${NEW}…|The download is not signed with Clipway's key.|$TAIL"
[ "$(requests /download/)" = 1 ] && ok "a refused zip is not asked for a second time" || ko "the zip was asked for $(requests /download/) times"
untouched "by itself, a zip signed by another key"

# 5, again. A zip that is not there, by itself: no alert, the offer stays, and no second try at once.
serve good
rm "$WORK/www/clipway-mac-$NEW.zip"
start_app --debug-menu
wait_log "^clipway: update failed: The download did not finish. Check your connection and try again.$" 30 \
  && ok "by itself, a zip that is not there: given up" || ko "by itself: no failure for a missing zip ($(grep -E 'clipway: (update|alert)' "$WORK/app.log" | tail -1))"
sleep 12
stop_app
check "the menu keeps the offer" "$(menu_after_failure)" "$HEAD|Update to Clipway ${NEW}…|$TAIL"
[ "$(requests /download/)" = 1 ] && ! grep -q "^clipway: alert:" "$WORK/app.log" \
  && ok "no alert, and it is not asked for again at once (an hour later)" || ko "the zip was asked for $(requests /download/) times, or an alert came up"

# What follows an install, by the menu or by itself: the old version quits, the copy is the new
# build, and the new version opens behind the other apps.
after_install() {
  local old_pid="$1" new_pid=""
  for _ in $(seq 100); do kill -0 "$old_pid" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$old_pid" 2>/dev/null && ko "the old version did not quit" || ok "the old version quit"
  wait "$old_pid" 2>/dev/null || true
  app_pid=""
  check "the copy is now" "$(read_plist "$INSTALLED" CFBundleShortVersionString) ($(read_plist "$INSTALLED" CFBundleVersion))" "$NEW ($NEW_BUILD)"
  check "its code directory hash is the announced one" "$(cdhashes "$INSTALLED")" "$NEW_HASHES"
  diff -r "$INSTALLED" "$WORK/new/Clipway.app" > /dev/null && codesign --verify --deep --strict "$INSTALLED" 2>/dev/null \
    && ok "it is the new build, file for file, and its signature is valid" || ko "the installed copy is not the new build"
  [ -z "$(xattr -r "$INSTALLED" 2>/dev/null | grep com.apple.quarantine || true)" ] && [ "$(ls -A "$WORK/installed")" = "Clipway.app" ] \
    && ok "not quarantined, and the old app is gone" || ko "quarantine, or something left beside the app: $(ls -A "$WORK/installed")"
  for _ in $(seq 100); do new_pid="$(running "$EXE" | grep -vx "$old_pid" | head -1 || true)"; [ -n "$new_pid" ] && break; sleep 0.1; done
  if [ -n "$new_pid" ]; then
    ok "the new version opened"
    for _ in $(seq 100); do grep -q "\"agent\":\"Clipway-mac/$NEW\"" "$WORK/requests.log" && break; sleep 0.1; done
    grep -q "\"path\":\"/update.json\".*\"agent\":\"Clipway-mac/$NEW\"" "$WORK/requests.log" \
      && ok "it is $NEW that runs: it asked the server in its turn" || ko "the new version made no check"
    in_front && ko "the new version came to the front" || ok "the new version did not come to the front"
    kill "$new_pid" 2>/dev/null || true
    for _ in $(seq 50); do kill -0 "$new_pid" 2>/dev/null || break; sleep 0.1; done
  else
    ko "the new version did not open"
  fi
}

# 6. The update, as from the menu: Check for Updates…, then Install.
serve good
start_app --debug-update-install --debug-update-check
wait_log "clipway: update installed, opening the new version" 60 && ok "from the menu: the update is installed" || ko "the update was not installed ($(grep -E 'clipway: (update|alert)' "$WORK/app.log" | tail -1))"
offer="$(grep "^clipway: alert: Clipway $NEW is available" "$WORK/app.log" || true)"
[[ "$offer" == *"• A version made to test updates."*"You have $OLD. Clipway checks the update's signature, replaces itself and opens again. Choose Later, and Clipway installs it by itself later on, when you are not using it. [Install, Later]" ]] \
  && ok "it was offered with its notes, Install or Later" || ko "unexpected offer: $offer"
after_install "$app_pid"

# 7. The update by itself. The old build again, and an item that is on its way for 10 seconds.
rm -rf "$INSTALLED"
ditto "$WORK/old/Clipway.app" "$INSTALLED"
serve good
start_app --debug-menu --debug-busy 10
wait_log "clipway: update check: $NEW ($NEW_BUILD) is available" 8 && sleep 2 && [ "$(requests /download/)" = 0 ] && ! grep -q "clipway: the test work is over" "$WORK/app.log" \
  && ok "by itself: found, and nothing downloaded while an item is on its way" || ko "by itself: the zip was downloaded in the middle of something, or the check was late ($(tail -1 "$WORK/app.log"))"
wait_log "clipway: the test work is over" 15 && sleep 15 && [ "$(requests /download/)" = 0 ] \
  && ok "by itself: not in the seconds after the item arrived, in case another follows" || ko "by itself: the zip was asked for at once"
wait_log "clipway: update installed, opening the new version" 60 \
  && ok "by itself: installed once Clipway has been left alone a little while" || ko "by itself: not installed ($(grep -E 'clipway: (update|alert|the test)' "$WORK/app.log" | tail -1))"
grep -q "^clipway: alert:" "$WORK/app.log" && ko "by itself: an alert came up" || ok "by itself: no question, no alert"
after_install "$app_pid"

# Whatever happened above, a Clipway installed in /Applications is as it was.
if [ -n "$system_cdhash" ]; then
  alive=1
  for pid in $system_pids; do kill -0 "$pid" 2>/dev/null || alive=0; done
  [ "$(cdhash "$SYSTEM_APP")" = "$system_cdhash" ] && [ "$alive" = 1 ] \
    && ok "the Clipway in /Applications was not touched${system_pids:+, and still runs}" || ko "the Clipway in /Applications changed or stopped"
fi

echo "$pass passed, $fail failed"
finished=1
[ "$fail" = 0 ]
