#!/bin/bash
source "$(dirname "$0")/lib/common.sh"
staged=false
if [[ ${1:-} == --app && $# -ge 2 ]]; then APP=$2; shift 2; fi
if [[ ${1:-} == --staged ]]; then staged=true; shift; fi
[[ $# == 0 ]] || fail 'Usage: verify.sh [--app PATH] [--staged]'
platform
[[ -d "$APP" ]] || fail "$APP missing"
[[ $(get "$APP" CFBundleName) == 'ChatGPT Personal' && $(get "$APP" CFBundleDisplayName) == 'ChatGPT Personal' ]] || fail 'Display name mismatch'
[[ $(get "$APP" CFBundleIdentifier) == local.chatgpt-personal.launcher ]] || fail 'Launcher bundle identifier mismatch'
[[ $(get "$APP" PersonalBuildSchema) == "$BUILD_SCHEMA" ]] || fail 'Old app layout; rebuild Personal'
[[ $(get "$APP" CFBundleIconFile) == Personal.icns && -s "$APP/Contents/Resources/Personal.icns" ]] || fail 'Personal icon missing'
[[ $(get "$APP" CFBundleExecutable) == PersonalLauncher && -x "$APP/Contents/MacOS/PersonalLauncher" ]] || fail 'Launcher missing'
ENGINE="$APP/Contents/Helpers/ChatGPT Personal.app"
real=$(get "$APP" PersonalOriginalExecutable)
[[ -n "$real" && "$real" != */* && -x "$ENGINE/Contents/MacOS/$real" ]] || fail 'Official nested executable missing'
[[ $(get "$ENGINE" CFBundleExecutable) == "$real" ]] || fail 'Official executable was renamed'
[[ $(get "$ENGINE" CFBundleIdentifier) == "$(get "$SOURCE" CFBundleIdentifier)" ]] || fail 'Official nested identifier changed'
[[ $(get "$APP" PersonalSourceBundleVersion) == "$(get "$ENGINE" CFBundleVersion)" && $(get "$APP" PersonalSourceShortVersionString) == "$(get "$ENGINE" CFBundleShortVersionString)" ]] || fail 'Nested source version mismatch'
[[ $(get "$APP" PersonalSourceInfoSHA256) == "$(shasum -a 256 "$ENGINE/Contents/Info.plist" | awk '{print $1}')" ]] || fail 'Official nested metadata changed'
expected_hash=$(get "$APP" PersonalSourceCDHash)
[[ -n "$expected_hash" && "$expected_hash" == "$(codesign -dvvv "$ENGINE" 2>&1 | sed -n 's/^CDHash=//p')" ]] || fail 'Official nested code signature changed'
# Ordinary validation permits Finder custom-icon resource forks; --strict forbids them.
# The nested main executable must still have a real Apple developer identity.
codesign --verify --deep "$APP"
codesign --verify --deep -R '=anchor apple generic' "$ENGINE"
if [[ -d "$ENGINE/Contents/Resources/cua_node" ]]; then
 [[ -L "$APP/Contents/Resources/cua_node" && $(readlink "$APP/Contents/Resources/cua_node") == '../Helpers/ChatGPT Personal.app/Contents/Resources/cua_node' ]] || fail 'Legacy Node helper compatibility path missing'
fi
launcher_entitlements=$(codesign -d --entitlements :- "$APP" 2>/dev/null)
[[ -z "$launcher_entitlements" ]] || fail 'Launcher unexpectedly has entitlements'
if [[ $(get "$APP" PersonalSourceBundleVersion) == "$(get "$SOURCE" CFBundleVersion)" ]]; then
 [[ "$expected_hash" == "$(codesign -dvvv "$SOURCE" 2>&1 | sed -n 's/^CDHash=//p')" ]] || fail 'Source CDHash mismatch'
 [[ $(get "$APP" PersonalSourceInfoSHA256) == "$(shasum -a 256 "$SOURCE/Contents/Info.plist" | awk '{print $1}')" ]] || fail 'Source metadata mismatch'
fi
codesign --verify --deep --strict "$SOURCE"
echo "Personal source: $(get "$APP" PersonalSourceShortVersionString) ($(get "$APP" PersonalSourceBundleVersion))"
echo "Official source: $(version)"
if ! $staged; then
 [[ -d "$CODEX" && -d "$PROFILE" ]] || fail 'Personal data directories missing'
 listing=$(processes)
 executables=$(ps -axww -o pid=,comm=)
 # Inspect only the preserved main executable, never dump unrelated command lines or environments.
 pids=$(printf '%s\n' "$executables" | awk -v main="$ENGINE/Contents/MacOS/$real" '{pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0==main) print pid}')
 if [[ -z "$pids" ]]; then echo 'Personal main process is not running; runtime environment check pending.'; else
  for pid in $pids; do
   commandline=$(ps -ww -p "$pid" -o command=)
   [[ "$commandline" == *"--user-data-dir=$PROFILE"* ]] || fail "PID $pid: personal argument missing"
   environment=$(ps eww -p "$pid" -o command=)
   [[ "$environment " == *" CODEX_HOME=$CODEX "* ]] || fail "PID $pid: CODEX_HOME not confirmed"
   [[ "$environment " == *" CODEX_ELECTRON_USER_DATA_PATH=$PROFILE "* ]] || fail "PID $pid: Electron personal profile not confirmed"
   echo "PID $pid: CODEX_HOME and both personal profile overrides verified"
  done
 fi
 # open inherits its caller's environment. An agent running in Personal can
 # accidentally launch the official app with Personal's CODEX_HOME too.
 official_pids=$(printf '%s\n' "$executables" | awk -v main="$SOURCE/Contents/MacOS/$(get "$SOURCE" CFBundleExecutable)" '{pid=$1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0==main) print pid}')
 for pid in $official_pids; do
  environment=$(ps eww -p "$pid" -o command=)
  [[ "$environment " != *" CODEX_HOME=$CODEX "* && "$environment " != *" CODEX_ELECTRON_USER_DATA_PATH=$PROFILE "* ]] || fail "Official PID $pid inherited Personal profile variables. Quit only the official app, then use: env -u CODEX_HOME -u CODEX_ELECTRON_USER_DATA_PATH -u ELECTRON_RUN_AS_NODE open /Applications/ChatGPT.app"
  echo "Official PID $pid: no Personal profile overrides"
 done
fi
echo 'Verification passed. Official signature valid; recorded official metadata checked when versions match.'
