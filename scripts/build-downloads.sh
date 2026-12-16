#!/bin/zsh -f
# Build current and backward-compatible downloads and an offline index for this build.
set -euo pipefail
cd "${0:A:h:h}"
app="dist/Waco.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 1
[[ -x "$app/Contents/Resources/install.sh" ]] && cmp scripts/install.sh "$app/Contents/Resources/install.sh" ||
    { print -ru2 -- "Rebuild with ./scripts/build-app.sh first."; exit 1; }
case "${1:-}" in
  ""|--release)
    ./scripts/build-zip.sh
    ./scripts/build-dmg.sh
    ./scripts/build-pkg.sh
    ./scripts/build-legacy-updates.sh
    if [[ "${1:-}" == --release ]]; then
        swift scripts/sign-update.swift "dist/Waco-$version.zip"
    fi
    ;;
  --page-only) ;;
  *) print -ru2 -- "Usage: $0 [--release|--page-only]"; exit 1 ;;
esac

base="Waco-$version"
video="$PWD/scripts/media/hs-shot-tour-v1.5.mp4"
[[ -s "$video" ]] || { print -ru2 -- "Missing video: $video"; exit 1; }
icon="$PWD/.build/HSShot.iconset/icon_128x128.png"
mascot="$PWD/$app/Contents/Resources/ShotMascot.png"
size="$(stat -f %z "dist/$base.dmg" | LC_ALL=C awk '{ printf "%.1f", $1/1000000 }')"
page="$(<scripts/download-page.html)"
cd dist
shasum -a 256 -c "$base.dmg.sha256" "$base.zip.sha256"
[[ ! -L "$base.html" ]] || exit 1

# Keep the page portable. Only the optional guide link goes to the web.
page="${page//@@VERSION@@/$version}"
page="${page//@@BASE@@/$base}"
page="${page//@@SIZE@@/$size}"
# Stream the artwork and video in template order. Keep large base64 strings out
# of shell substitutions, especially when embedding the high-resolution mascot.
function embedMedia {
    local slot="@@$1@@"
    [[ "$page" == *"$slot"* ]] || { print -ru2 -- "Missing media slot: $slot"; exit 1; }
    print -rn -- "${page%%"$slot"*}"
    base64 -i "$2" | tr -d '\r\n'
    page="${page#*"$slot"}"
}
temporary="$(mktemp "./.$base.html.XXXXXXXX")"
trap '/bin/rm -f -- "$temporary"' EXIT
{
    embedMedia ICON "$icon"
    embedMedia MASCOT "$mascot"
    embedMedia POSTER "${video:r}.jpg"
    embedMedia VIDEO "$video"
    print -r -- "$page"
} > "$temporary"
chmod 644 "$temporary"
mv "$temporary" "$base.html"
print -r -- "Local downloads: $PWD/$base.html"
