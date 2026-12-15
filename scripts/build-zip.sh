#!/bin/zsh
set -euo pipefail
setopt POSIX_TRAPS

# Package the already tested app. Never rebuild, sign, or modify the source.
fail() { print -ru2 -- "$*"; exit 1; }
APP_NAME=Waco.app
PREFIX=Waco
if [[ "${1:-}" == --legacy ]]; then
    APP_NAME="HS Shot.app"
    PREFIX=HS-Shot
    shift
fi
(( $# <= 2 )) || fail "Usage: $0 [--legacy] [source.app [output.zip]]"
PROJECT_DIR="${0:A:h:h}"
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
    /usr/bin/codesign --verify --deep --strict -R='identifier "jp.huntersite.hsshot"' "$1"
}

APP_VERSION="$(read_field "$APP_DIR" CFBundleShortVersionString)"
[[ "$APP_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail "Invalid version: $APP_VERSION"
verify_app "$APP_DIR"

ZIP_PATH="${2:-$PROJECT_DIR/dist/$PREFIX-$APP_VERSION.zip}"
ZIP_NAME="${ZIP_PATH:t}"
OUTPUT_DIR="${ZIP_PATH:h:A}"
ZIP_PATH="$OUTPUT_DIR/$ZIP_NAME"
[[ "$ZIP_NAME" == *.zip && "$ZIP_NAME" != *$'\n'* ]] || fail "Expected a .zip output path"
[[ "$OUTPUT_DIR/" != *.app/* ]] || fail "Cannot write an archive inside an app bundle"
for output in "$ZIP_PATH" "$ZIP_PATH.sha256"; do
    [[ ! -d "$output" && ! -L "$output" ]] || fail "Invalid output path: $output"
done

mkdir -p "$OUTPUT_DIR"
WORK_DIR="$(mktemp -d "$OUTPUT_DIR/.hs-shot-zip.XXXXXX")"
trap '/bin/rm -r -- "$WORK_DIR"' EXIT

# Stage under the canonical name, excluding host-specific metadata and AppleDouble files.
STAGED_APP="$WORK_DIR/$APP_NAME"
ARCHIVE="$WORK_DIR/$ZIP_NAME"
ditto --norsrc --noextattr --noqtn --noacl "$APP_DIR" "$STAGED_APP"
ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$STAGED_APP" "$ARCHIVE"
zipinfo -1 "$ARCHIVE" | awk -F/ -v app="$APP_NAME" '
    NF < 2 || $1 != app { exit 1 }
    { for (i = 2; i <= NF; i++) if ($i == ".." || $i == "__MACOSX" || $i == ".DS_Store" || $i ~ /^[.]_/) exit 1 }
    END { if (!NR) exit 1 }
' || fail "Unexpected archive contents"

ditto -x -k --norsrc --noextattr --noqtn --noacl "$ARCHIVE" "$WORK_DIR/expanded"
UNPACKED_APP="$WORK_DIR/expanded/$APP_NAME"
verify_app "$UNPACKED_APP"
diff -qr "$APP_DIR" "$UNPACKED_APP"
(
    cd "$WORK_DIR"
    shasum -a 256 -- "$ZIP_NAME" > "$ZIP_NAME.sha256"
    shasum -a 256 -c -- "$ZIP_NAME.sha256"
)
mv "$ARCHIVE" "$ZIP_PATH"
mv "$ARCHIVE.sha256" "$ZIP_PATH.sha256"
print -r -- "Built Waco $APP_VERSION: $ZIP_PATH"
print -r -- "SHA-256: $ZIP_PATH.sha256"
