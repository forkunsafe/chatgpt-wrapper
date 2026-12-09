#!/bin/bash
source "$(dirname "$0")/common.sh"
source "$(dirname "$0")/progress.sh"
source "$(dirname "$0")/retention.sh"
platform
mode=${1:-install}; [[ "$mode" != --build-only ]] || mode=build-only
force=${2:-}
[[ -z "$force" || "$force" == --force ]] || fail 'Usage: update.sh [--force]'
echo "Official source: $(version)"
if [[ -d "$APP" ]]; then
 echo "Personal source: $(get "$APP" PersonalSourceShortVersionString || echo unknown) ($(get "$APP" PersonalSourceBundleVersion || echo unknown))"
else echo 'Personal app: not installed'; fi
[[ "$force" != --force ]] || echo 'Forced rebuild requested, even if versions match.'
if [[ "$mode" == update && -d "$APP" && "$force" != --force ]]; then
 if [[ $(get "$APP" PersonalSourceBundleVersion || true) == "$(get "$SOURCE" CFBundleVersion)" && $(get "$APP" PersonalSourceShortVersionString || true) == "$(get "$SOURCE" CFBundleShortVersionString)" && $(get "$APP" PersonalBuildSchema || true) == "$BUILD_SCHEMA" ]]; then
  echo 'Already up to date. Nothing changed. Use --force to rebuild.'; exit 0
 fi
fi
# --build-only stages without installing or accessing profile contents.
if [[ "$mode" != build-only ]]; then not_running; fi
command -v go >/dev/null || fail 'Go required at build time. Install from https://go.dev/dl/ then retry; nothing was installed.'
command -v xcrun >/dev/null || fail 'Apple Command Line Tools required: xcode-select --install'
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/chatgpt-personal.XXXXXXXX")
STAGE=$(cd "$STAGE" && pwd -P)
: > "$STAGE/.chatgpt-personal-build"
BUILD_PARENT=$(dirname "$STAGE")
progress_start 8 "$STAGE/build.log"
finish_build() {
 local status=$?
 progress_cleanup
 finish_build_workspace "$status" "$mode" "$STAGE" "$BUILD_PARENT"
}
trap finish_build EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
echo "Build log: $PROGRESS_LOG"
echo 'The build may take several minutes; the installed app is replaced only after verification.'
NEW="$STAGE/ChatGPT Personal.app"
ENGINE="$NEW/Contents/Helpers/ChatGPT Personal.app"
before="$(source_id)"
phase "Verify the official source signature"
run_logged /usr/bin/codesign --verify --deep --strict "$SOURCE"
phase "Copy the signed official app into the Personal launcher"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources" "$NEW/Contents/Helpers"
run_logged /usr/bin/ditto "$SOURCE" "$ENGINE"
original=$(get "$SOURCE" CFBundleExecutable)
[[ "$original" != */* && -n "$original" ]] || fail 'Unsupported source executable name'
phase "Build the native Personal launcher"
run_logged env CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 GOCACHE="$STAGE/go-cache" go -C "$ROOT/launcher" build -trimpath -ldflags "-s -w -X main.realName=$original" -o "$NEW/Contents/MacOS/PersonalLauncher" .
phase "Create independent launcher metadata"
cat > "$NEW/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.chatgpt-personal.launcher</string>
<key>CFBundleExecutable</key><string>PersonalLauncher</string>
<key>CFBundleName</key><string>ChatGPT Personal</string>
<key>CFBundleDisplayName</key><string>ChatGPT Personal</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Personal.icns</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
setkey "$NEW" CFBundleVersion "$(get "$SOURCE" CFBundleVersion)"
setkey "$NEW" CFBundleShortVersionString "$(get "$SOURCE" CFBundleShortVersionString)"
setkey "$NEW" PersonalSourceBundleVersion "$(get "$SOURCE" CFBundleVersion)"
setkey "$NEW" PersonalSourceShortVersionString "$(get "$SOURCE" CFBundleShortVersionString)"
setkey "$NEW" PersonalOriginalExecutable "$original"
setkey "$NEW" PersonalBuildSchema "$BUILD_SCHEMA"
setkey "$NEW" PersonalSourceInfoSHA256 "$(shasum -a 256 "$SOURCE/Contents/Info.plist" | awk '{print $1}')"
setkey "$NEW" PersonalSourceCDHash "$(codesign -dvvv "$SOURCE" 2>&1 | sed -n 's/^CDHash=//p')"
setkey "$NEW" PersonalEntitlementPolicy 'official signed app preserved; separate ad-hoc launcher'
phase "Generate the Personal icon and build its Finder helper"
icon=$(get "$SOURCE" CFBundleIconFile)
[[ "$icon" != */* && -n "$icon" ]] || fail 'Unsupported source icon resource'
[[ "$icon" == *.icns ]] || icon="$icon.icns"
if [[ -f "$ROOT/assets/Personal.icns" ]]; then
 ditto "$ROOT/assets/Personal.icns" "$NEW/Contents/Resources/Personal.icns"
else
 run_logged xcrun swiftc -module-cache-path "$STAGE/swift-cache" "$ROOT/assets/icon.swift" -o "$STAGE/icon-generator"
 "$STAGE/icon-generator" "$SOURCE/Contents/Resources/$icon" "$STAGE/Personal.iconset"
 run_logged iconutil -c icns "$STAGE/Personal.iconset" -o "$NEW/Contents/Resources/Personal.icns"
fi
run_logged xcrun swiftc -module-cache-path "$STAGE/swift-cache" "$ROOT/assets/set-icon.swift" -o "$STAGE/set-icon"
# Existing CLI sessions may retain this helper path after an app update.
if [[ -d "$ENGINE/Contents/Resources/cua_node" ]]; then
 ln -s '../Helpers/ChatGPT Personal.app/Contents/Resources/cua_node' "$NEW/Contents/Resources/cua_node"
fi
phase "Sign only the external launcher"
run_logged codesign --force --sign - "$NEW"
run_logged codesign --verify --deep --strict "$NEW"
phase "Assign the Personal Finder icon without re-signing ChatGPT"
# Finder stores the custom icon in an unsigned resource fork. Ordinary signature
# validation and Gatekeeper accept it; --strict additionally forbids this metadata.
run_logged "$STAGE/set-icon" "$ENGINE" "$NEW/Contents/Resources/Personal.icns"
[[ "$before" == "$(source_id)" ]] || fail 'Official source changed during build; retry'
phase "Verify signatures, source identity and launcher wiring"
run_logged "$ROOT/verify.sh" --app "$NEW" --staged
if [[ "$mode" == build-only ]]; then echo "Build successful in $((SECONDS - PROGRESS_STARTED))s. Verified staged bundle: $NEW"; echo "Installed app and personal data were not changed."; exit 0; fi
PERSONAL_BUILD_DRIVER=1 "$ROOT/lib/install-bundle.sh" "$NEW"
echo "Completed in $((SECONDS - PROGRESS_STARTED))s."
