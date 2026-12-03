#!/usr/bin/env bash
set -euo pipefail

DMG="${1:?DMG path is required}"
VERSION="${2:?Expected version is required}"
MOUNT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/silbar-verify.XXXXXX")"
MOUNTED=0
cleanup() {
  if [[ "$MOUNTED" == 1 ]]; then
    hdiutil detach "$MOUNT_DIR" >/dev/null || hdiutil detach "$MOUNT_DIR" -force >/dev/null || true
  fi
  rmdir "$MOUNT_DIR" || true
}
trap cleanup EXIT

hdiutil verify "$DMG" >/dev/null
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT_DIR" >/dev/null
MOUNTED=1
APP="$MOUNT_DIR/SilBar.app"
PLIST="$APP/Contents/Info.plist"
EXECUTABLE="$APP/Contents/MacOS/SilBar"

[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" == com.silfoxs.silbar ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")" == "$VERSION" ]]
ARCHS="$(/usr/bin/lipo -archs "$EXECUTABLE")"
case "$(basename "$DMG")" in
  "SilBar-$VERSION-arm64.dmg") [[ "$ARCHS" == arm64 ]] ;;
  "SilBar-$VERSION-x86_64.dmg") [[ "$ARCHS" == x86_64 ]] ;;
  "SilBar-$VERSION-universal.dmg") [[ "$ARCHS" == 'x86_64 arm64' || "$ARCHS" == 'arm64 x86_64' ]] ;;
  *) echo "Unexpected installer filename: $DMG" >&2; exit 1 ;;
esac

codesign --verify --deep --strict "$APP"
"$EXECUTABLE" --silbar-verify-launch &
APP_PID=$!
for _ in {1..40}; do
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    wait "$APP_PID"
    echo "Verified SilBar $VERSION ($ARCHS)"
    exit 0
  fi
  sleep 0.5
done
kill "$APP_PID" 2>/dev/null || true
echo 'SilBar did not finish launching within 20 seconds.' >&2
exit 1
