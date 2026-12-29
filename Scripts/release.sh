#!/bin/bash
# Release for take66.ai (Developer ID, outside the App Store): runs the tests, archives a Release build,
# exports it signed with Developer ID and the hardened runtime, notarizes and staples the
# app, then packages it in a notarized, stapled disk image (open it, drag the app to Applications) in dist/,
# with its SHA-256. Nothing is installed or launched, and nothing goes anywhere except Apple's notary service.
#
# It builds only a commit that is already public: this checkout must be clean, its origin must be the plug-in's public
# GitHub repository, and HEAD must be that repository's main. It builds a fresh copy of that commit, so nothing else in
# this folder (ignored files included) can get into the app. The app records that commit (About and Developer page).
#
# The build number is BuildNumber, as committed. Signing is automatic (Xcode's account), and notarization uses a
# notarytool keychain profile, made once in Terminal:
#   xcrun notarytool store-credentials YOUR_PROFILE --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
# Usage: Scripts/release.sh ["<scheme>"] [KEYCHAIN_PROFILE]   (defaults: Messages for GoBase, $NOTARY_PROFILE)
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
scheme="${1:-Messages for GoBase}"
team="${TEAM_ID:-5A3582GASE}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ -n "$(git status --porcelain)" ]]; then
  echo 'Commit your changes first, so the release matches a commit.' >&2; exit 2
fi
profile="${2:-${NOTARY_PROFILE:?Pass a notarytool keychain profile or set NOTARY_PROFILE}}"
case "$scheme" in   # the public repository each plug-in is released from (SOURCE_REPO="owner/name" overrides)
  "Messages for GoBase") repo="philipcoats/messages-for-gobase" ;;
  *) repo="" ;;
esac
repo="${SOURCE_REPO:-$repo}"
[[ -n "$repo" ]] || { echo "Set SOURCE_REPO for $scheme." >&2; exit 1; }
origin="$(git remote get-url origin 2>/dev/null || true)"
origin="${origin%.git}"
[[ "$origin" == "https://github.com/$repo" ]] || {
  echo "Releases are built from the public repository ($repo); this checkout's origin is ${origin:-not set}." >&2; exit 2; }
commit="$(git rev-parse HEAD)"
[[ "$(git ls-remote origin refs/heads/main | cut -f1)" == "$commit" ]] || {
  echo "Push first: HEAD ($commit) isn't the public repository's main." >&2; exit 2; }
work="$(mktemp -d /private/tmp/GoBasePlugins-release.XXXXXX)"   # outside iCloud Drive
mkdir "$work/source"
git archive "$commit" | tar -x -C "$work/source"
cd "$work/source"
number="$(cat BuildNumber)"
[[ "$number" =~ ^[0-9]+$ ]] || { echo "BuildNumber isn't a number." >&2; exit 2; }
signing=(-allowProvisioningUpdates GOBASE_SOURCE_COMMIT="$commit" GOBASE_SOURCE_URL="$origin/commit/$commit")
echo "$scheme, build $number. Staging: $work"

xcodebuild test -collect-test-diagnostics never -project GoBasePlugins.xcodeproj -scheme "$scheme Tests" -destination "platform=macOS" \
  -derivedDataPath "$work/test-dd" > "$work/test.log" 2>&1 || { tail -40 "$work/test.log" >&2; echo 'Tests failed.' >&2; exit 1; }
echo 'Tests passed.'

GOBASE_PLUGINS_BUILD_SH=xcodebuild xcodebuild archive -project GoBasePlugins.xcodeproj -scheme "$scheme" \
  -configuration Release -destination "generic/platform=macOS" -archivePath "$work/app.xcarchive" "${signing[@]}" \
  CURRENT_PROJECT_VERSION="$number" > "$work/archive.log" 2>&1 || { tail -60 "$work/archive.log" >&2; exit 1; }
xcodebuild -exportArchive -archivePath "$work/app.xcarchive" -exportOptionsPlist Distribution/ExportOptions-DeveloperID.plist \
  -exportPath "$work/export" -allowProvisioningUpdates > "$work/export.log" 2>&1 || { tail -60 "$work/export.log" >&2; exit 1; }

app="$(find "$work/export" -maxdepth 1 -name '*.app' | head -1)"
[[ -d "$app" ]] || { echo 'No app in the export.' >&2; exit 1; }
appname="$(basename "$app" .app)"
codesign --verify --deep --strict "$app"
details="$(codesign -dvv "$app" 2>&1)"
[[ "$details" == *'Authority=Developer ID Application:'* && "$details" == *'runtime'* && "$details" == *'Timestamp='* ]] || {
  echo 'The app must be signed with Developer ID Application, the hardened runtime and a secure timestamp.' >&2; exit 1; }
# The signed entitlements, team and bundle ID, read from the signature itself. A failed read stops the release.
codesign -d --entitlements "$work/entitlements.plist" --xml "$app" 2>/dev/null || { echo 'Couldn’t read the signed entitlements.' >&2; exit 1; }
case "$scheme" in   # the bundle ID each plug-in must have (BUNDLE_ID overrides)
  "Messages for GoBase") expected_id="ai.take66.gobase.messages" ;;
  *) expected_id="" ;;
esac
expected_id="${BUNDLE_ID:-$expected_id}"
[[ -n "$expected_id" ]] || { echo "Set BUNDLE_ID for $scheme." >&2; exit 1; }
/usr/bin/python3 -I Scripts/check-signature.py --self-test > /dev/null || { echo 'The signature check failed its own test.' >&2; exit 1; }
/usr/bin/python3 -I Scripts/check-signature.py "$work/entitlements.plist" "$app/Contents/Info.plist" "$details" \
  "$team" "$expected_id" || exit 1
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :GoBaseSourceCommit' "$app/Contents/Info.plist")" == "$commit" ]] || {
  echo "The app doesn't record the commit it was built from." >&2; exit 1; }

notarize() {   # notarize FILE: submits, waits, fails unless Accepted
  xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format json > "$work/notary.json"
  /usr/bin/python3 -I - "$work/notary.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
if r.get('status') != 'Accepted':
    raise SystemExit('Not accepted by notarization: ' + str(r.get('status')) + '. Run xcrun notarytool log ' + str(r.get('id')))
PY
}

echo 'Notarizing the app (usually a few minutes)…'
ditto -c -k --keepParent --norsrc --noextattr "$app" "$work/upload.zip"
notarize "$work/upload.zip"
xcrun stapler staple "$app" > /dev/null
spctl --assess --type execute --verbose=2 "$app"

minos="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app/Contents/Info.plist")"
name="${appname// /}-$version-$number"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/$appname.app"
ln -s /Applications "$work/dmg/Applications"
dmg="$work/$name.dmg"
hdiutil create -volname "$appname" -srcfolder "$work/dmg" -fs HFS+ -format UDZO -ov "$dmg" > "$work/dmg.log" 2>&1 || {
  cat "$work/dmg.log" >&2; exit 1; }
identity="$(printf '%s\n' "$details" | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -1)"
codesign --force --sign "$identity" --timestamp "$dmg"
echo 'Notarizing the disk image…'
notarize "$dmg"
xcrun stapler staple "$dmg" > /dev/null
xcrun stapler validate "$dmg" > /dev/null
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

cd "$root"
mkdir -p dist
cp "$dmg" "dist/$name.dmg"
(cd dist && shasum -a 256 "$name.dmg" > "$name-SHA256.txt")
dsyms="$work/app.xcarchive/dSYMs"
[[ -d "$dsyms" ]] && ditto -c -k --keepParent --norsrc --noextattr "$dsyms" "dist/$name-dSYMs.zip"
rm -rf "$work"   # kept only when a step fails, to read its logs
echo "Release: $root/dist/$name.dmg ($appname $version, build $number, macOS $minos or later)"
cat "dist/$name-SHA256.txt"
echo "Built from $origin/commit/$commit"
