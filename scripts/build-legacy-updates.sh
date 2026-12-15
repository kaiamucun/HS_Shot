#!/bin/zsh -f
# Pre-Waco clients require HS-Shot-X.Y.Z and an HS Shot.app payload.
# Both packagers expand and compare their output to the signed Waco bundle.
set -euo pipefail
cd "${0:A:h:h}"
app="dist/Waco.app"
info="$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw "$info")"
[[ "$(plutil -extract CFBundleName raw "$info")" == Waco &&
   "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] ||
    { print -ru2 -- "Build Waco.app before packaging legacy updates."; exit 1; }
./scripts/build-pkg.sh --legacy "$app"
./scripts/build-zip.sh --legacy "$app"
cd dist
shasum -a 256 -c "HS-Shot-$version.pkg.sha256" "HS-Shot-$version.zip.sha256"
