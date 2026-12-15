#!/bin/zsh -f
# Build the two distributable files and an offline index for this build.
set -euo pipefail
cd "${0:A:h:h}"
app="dist/HS Shot.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || exit 1
[[ -x "$app/Contents/Resources/install.sh" ]] && cmp scripts/install.sh "$app/Contents/Resources/install.sh" ||
    { print -ru2 -- "Rebuild with ./scripts/build-app.sh first."; exit 1; }
case "${1:-}" in
  "") ./scripts/build-zip.sh; ./scripts/build-dmg.sh ;;
  --page-only) ;;
  *) print -ru2 -- "Usage: $0 [--page-only]"; exit 1 ;;
esac

base="HS-Shot-$version"
video="$PWD/scripts/media/hs-shot-tour-v1.5.mp4"
[[ -s "$video" ]] || { print -ru2 -- "Missing video: $video"; exit 1; }
poster="$(base64 -i "${video:r}.jpg")"
icon="$(base64 -i .build/HSShot.iconset/icon_128x128.png)"
mascot="$(base64 -i "$app/Contents/Resources/ShotMascot.png")"
size="$(stat -f %z "dist/$base.dmg" | LC_ALL=C awk '{ printf "%.1f", $1/1000000 }')"
page="$(<scripts/download-page.html)"
cd dist
shasum -a 256 -c "$base.dmg.sha256" "$base.zip.sha256"
[[ ! -L "$base.html" ]] || exit 1

# Keep the page portable. Only the optional guide link goes to the web.
page="${page//@@VERSION@@/$version}"
page="${page//@@BASE@@/$base}"
page="${page//@@SIZE@@/$size}"
[[ "$page" == *@@VIDEO@@* ]] || { print -ru2 -- "Missing video slot"; exit 1; }
# Stream the MP4 into a single local page without passing it as a shell argument.
temporary="$(mktemp "./.$base.html.XXXXXXXX")"
trap '/bin/rm -f -- "$temporary"' EXIT
{
    before="${page%%@@VIDEO@@*}"
    before="${before//@@POSTER@@/$poster}"
    before="${before//@@MASCOT@@/$mascot}"
    print -rn -- "${before//@@ICON@@/$icon}"
    base64 -i "$video" | tr -d '\r\n'
    print -r -- "${page#*@@VIDEO@@}"
} > "$temporary"
chmod 644 "$temporary"
mv "$temporary" "$base.html"
print -r -- "Local downloads: $PWD/$base.html"
