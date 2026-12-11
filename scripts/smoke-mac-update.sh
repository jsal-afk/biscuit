#!/bin/bash
# Build the AppKit fixture app for the current CPU. Never register global shortcuts,
# capture a real display, lock the Mac, or use the general pasteboard in this scenario.
set -euo pipefail
MODE="${1:---smoke-mac-update}"
case "$MODE" in --smoke-mac-update|--smoke-mac-parity) ;; *) printf 'Expected --smoke-mac-update or --smoke-mac-parity\n' >&2; exit 2 ;; esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${BISCUIT_SMOKE_CAPTURE_DISPLAY_ID:?Choose the active built-in QA display ID for native panels}"
work_root="${BISCUIT_SMOKE_WORK_ROOT:-${TMPDIR:-/tmp}}"
WORK="$(mktemp -d "${work_root%/}/biscuit-mac-update.XXXXXX")"
APP="$WORK/biscuit.app"
MACOS="$APP/Contents/MacOS"
RESOURCE="$APP/Contents/Resources"
SUITE="org.biscuit.smoke.update.${WORK##*.}"
CACHE="${BISCUIT_MODULE_CACHE_DIR:-$WORK/cache}"
mkdir -p "$MACOS" "$RESOURCE/Fixtures" "$CACHE" "$WORK/home"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/plutil -replace CFBundleIdentifier -string "$SUITE" "$APP/Contents/Info.plist"
cp -R "$ROOT"/Resources/*.lproj "$RESOURCE/"
cp -R "$ROOT/Tests/Fixtures/ImageEditor" "$RESOURCE/Fixtures/"
xcrun swiftc -swift-version 5 -Onone -whole-module-optimization -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -target "$(uname -m)-apple-macos14.0" -module-name Biscuit -module-cache-path "$CACHE" -D BISCUIT_SMOKE \
    "$ROOT"/Sources/Biscuit/*.swift "$ROOT"/Tests/*.swift -o "$MACOS/biscuit"
codesign --force --sign - --identifier "$SUITE" "$APP"
gui_tmp=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR)
# A background bootstrap cannot configure AppKit's file-panel service. Stay in this UID's Aqua session.
uid=$(/usr/bin/id -u)
if [[ "$(/usr/bin/stat -f '%u' /dev/console)" != "$uid" || "$(/bin/launchctl asuser "$uid" /bin/launchctl managername)" != Aqua ]]; then
    printf 'No same-user Aqua session available for guarded native fixtures.\n' >&2; exit 1
fi
printf 'Offline update smoke: %s\n' "$WORK"
JOURNEYS=(compatibility)
if [[ "$MODE" == --smoke-mac-parity ]]; then JOURNEYS+=(shared-settings edge spell-toast desktop clipboard menu-feedback capture editor); fi
failures=0
for journey in "${JOURNEYS[@]}"; do
    export BISCUIT_PARITY_JOURNEY="$journey" BISCUIT_PREFERENCES_SUITE="$SUITE.$journey"
    export BISCUIT_DATA_DIR="$WORK/data/$journey" BISCUIT_SMOKE_OUTPUT="$WORK/reports/$journey"
    case_home="$WORK/home/$journey"
    mkdir -p "$case_home" "$BISCUIT_DATA_DIR" "$BISCUIT_SMOKE_OUTPUT"
    # Separate AppKit process per journey. A system-owned sheet cannot strand the other checks.
    if ! TMPDIR="$gui_tmp" /bin/launchctl asuser "$uid" /usr/bin/env HOME="$case_home" CFFIXED_USER_HOME="$case_home" TMPDIR="$gui_tmp" \
        BISCUIT_SMOKE_CAPTURE_DISPLAY_ID="$BISCUIT_SMOKE_CAPTURE_DISPLAY_ID" BISCUIT_PARITY_JOURNEY="$journey" \
        BISCUIT_PREFERENCES_SUITE="$BISCUIT_PREFERENCES_SUITE" BISCUIT_DATA_DIR="$BISCUIT_DATA_DIR" BISCUIT_SMOKE_OUTPUT="$BISCUIT_SMOKE_OUTPUT" \
        /usr/bin/perl -e 'alarm 75; exec @ARGV' /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network* (local ip) (remote ip))' "$MACOS/biscuit" "$MODE" 2>&1 | tee "$BISCUIT_SMOKE_OUTPUT/journey.log" || [[ ! -f "$BISCUIT_SMOKE_OUTPUT/complete" ]]; then
        printf 'FAIL native %s\n' "$journey" >&2; failures=$((failures+1))
    fi
    HOME="$case_home" CFFIXED_USER_HOME="$case_home" defaults delete "$BISCUIT_PREFERENCES_SUITE" >/dev/null 2>&1 || true
done
if [[ "$failures" != 0 ]]; then printf '%d native journeys failed\n' "$failures" >&2; exit 1; fi
for journey in "${JOURNEYS[@]}"; do
    if [[ ! -f "$WORK/reports/$journey/complete" ]]; then printf 'Missing receipt: %s\n' "$journey" >&2; exit 1; fi
done
printf 'complete\n' > "$WORK/reports/complete"
if [[ "$MODE" == --smoke-mac-parity ]]; then printf 'BISCUIT_MAC_PARITY_PASS\n'; fi
