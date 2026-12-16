#!/bin/zsh
set -euo pipefail
setopt POSIX_TRAPS

# Package a previously tested build without rebuilding, signing, or opening it.
fail() { print -ru2 -- "$*"; exit 1; }
(( $# <= 2 )) || fail "Usage: $0 [source.app [output.dmg]]"
PROJECT_DIR="${0:A:h:h}"
GUIDE_SOURCE="$PROJECT_DIR/docs/first-open.txt"
GUIDE_NAME="はじめに - Getting Started.txt"
[[ -f "$GUIDE_SOURCE" && -s "$GUIDE_SOURCE" ]] || fail "Missing setup guide: $GUIDE_SOURCE"
APP_DIR="${1:-$PROJECT_DIR/dist/Waco.app}"
APP_DIR="${APP_DIR:A}"
[[ "$APP_DIR" == *.app && -f "$APP_DIR/Contents/Info.plist" ]] ||
    fail "App not found: $APP_DIR. Build it first with ./scripts/build-app.sh"

read_field() {
    /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"
}

verify_app() {
    [[ "$(read_field "$1" CFBundleIdentifier)" == jp.huntersite.hsshot ]] ||
        fail "Unexpected bundle identifier: $1"
    [[ "$(read_field "$1" CFBundleExecutable)" == HSShot && -x "$1/Contents/MacOS/HSShot" ]] ||
        fail "Missing or invalid executable: $1"
    [[ "$(read_field "$1" CFBundleShortVersionString)" == "$APP_VERSION" ]] ||
        fail "Unexpected app version: $1"
    if [[ -e "$1/Contents/Resources/install.sh" ]]; then
        [[ -x "$1/Contents/Resources/install.sh" && ! -L "$1/Contents/Resources/install.sh" ]] ||
            fail "Invalid bundled installer: $1"
    fi
    # Use an explicit exit on errors inside functions: zsh errexit can bypass
    # the top-level EXIT trap if it aborts from inside a function.
    /usr/bin/codesign --verify --deep --strict -R='identifier "jp.huntersite.hsshot"' "$1" ||
        fail "Invalid signature: $1"
}

APP_VERSION="$(read_field "$APP_DIR" CFBundleShortVersionString)"
[[ "$APP_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "Invalid version: $APP_VERSION"
verify_app "$APP_DIR"

DMG_PATH="${2:-$PROJECT_DIR/dist/Waco-$APP_VERSION.dmg}"
DMG_NAME="${DMG_PATH:t}"
OUTPUT_DIR="${DMG_PATH:h:A}"
DMG_PATH="$OUTPUT_DIR/$DMG_NAME"
[[ "$DMG_NAME" == *.dmg && "$DMG_NAME" != *$'\n'* ]] || fail "Expected a .dmg output path"
[[ "$OUTPUT_DIR/" != *.app/* ]] || fail "Cannot write a disk image inside an app bundle"
for output in "$DMG_PATH" "$DMG_PATH.sha256"; do
    [[ ! -d "$output" && ! -L "$output" ]] || fail "Invalid output path: $output"
done

# The mount point is NEVER inside WORK_DIR. Only rmdir may remove the empty
# mount point after a successful detach. Never eject by volume name or force.
MOUNT_POINT=""
unmount_image() {
    [[ -n "$MOUNT_POINT" ]] || return 0
    if [[ -d "$MOUNT_POINT" ]]; then
        local device parent
        device="$(stat -f %d "$MOUNT_POINT")" || return 1
        parent="$(stat -f %d "${MOUNT_POINT:h}")" || return 1
        if [[ "$device" != "$parent" ]]; then
            hdiutil detach -quiet "$MOUNT_POINT" || return 1
        fi
        if [[ -d "$MOUNT_POINT" ]]; then rmdir "$MOUNT_POINT" || return 1; fi
    fi
    MOUNT_POINT=""
}
cleanup() {
    if ! unmount_image; then
        print -ru2 -- "Cannot detach $MOUNT_POINT. Leaving the mount and $WORK_DIR intact."
        return 1
    fi
    /bin/rm -r -- "$WORK_DIR"
}

mkdir -p "$OUTPUT_DIR"
# DiskImages uses a separate helper. Build its backing store in private
# temporary storage, even when the checkout is inside Desktop or iCloud.
WORK_DIR="$(mktemp -d /private/tmp/hs-shot-dmg.XXXXXXXX)"
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
ROOT="$WORK_DIR/root"
ARCHIVE="$WORK_DIR/out/$DMG_NAME"
mkdir "$ROOT" "$WORK_DIR/out"
ditto --norsrc --noextattr --noqtn --noacl "$APP_DIR" "$ROOT/Waco.app"
ln -s /Applications "$ROOT/Applications"
cp -X "$GUIDE_SOURCE" "$ROOT/$GUIDE_NAME"
cp -X "$ROOT/Waco.app/Contents/Resources/AppIcon.icns" "$ROOT/.VolumeIcon.icns"

# Encode the folder directly. makehybrid can inject FinderInfo into sealed
# resources, and this path does not require a writable verification mount.
hdiutil create -quiet -srcfolder "$ROOT" -fs HFS+ -volname "Waco" -nospotlight \
    -format UDZO -imagekey zlib-level=9 "$ARCHIVE"
hdiutil verify -quiet "$ARCHIVE"
[[ "$(hdiutil imageinfo -format "$ARCHIVE")" == UDZO ]] || fail "Unexpected image format"

MOUNT_POINT="$(mktemp -d /private/tmp/hs-shot-verify.XXXXXX)"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mount required -mountpoint "$MOUNT_POINT" "$ARCHIVE"
diskutil info -plist "$MOUNT_POINT" > "$WORK_DIR/volume.plist"
volume_field() { plutil -extract "$1" raw -o - "$WORK_DIR/volume.plist"; }
[[ "$(volume_field MountPoint)" == "$MOUNT_POINT" && "$(volume_field VolumeName)" == "Waco" &&
   "$(volume_field WritableVolume)" == false ]] || fail "Expected a read-only Waco volume"
[[ -L "$MOUNT_POINT/Applications" && "$(readlink "$MOUNT_POINT/Applications")" == /Applications ]] ||
    fail "Invalid Applications link"
cmp "$GUIDE_SOURCE" "$MOUNT_POINT/$GUIDE_NAME" || fail "Missing or modified setup guide"
cmp "$ROOT/.VolumeIcon.icns" "$MOUNT_POINT/.VolumeIcon.icns"
verify_app "$MOUNT_POINT/Waco.app"
diff -qr "$APP_DIR" "$MOUNT_POINT/Waco.app"
unmount_image || fail "Unable to detach verification mount: $MOUNT_POINT"

(
    cd "$WORK_DIR/out"
    shasum -a 256 -- "$DMG_NAME" > "$DMG_NAME.sha256"
    shasum -a 256 -c -- "$DMG_NAME.sha256"
)
mv "$ARCHIVE" "$DMG_PATH"
mv "$ARCHIVE.sha256" "$DMG_PATH.sha256"
print -r -- "Built Waco $APP_VERSION: $DMG_PATH"
print -r -- "SHA-256: $DMG_PATH.sha256"
