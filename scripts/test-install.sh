#!/bin/zsh -f
# /bin/zsh -f scripts/test-install.sh ["/absolute/path/to/Waco.app"]
# Local fixtures only. No package installation, Launch Services or downloads.
set -euo pipefail
# A command can fail inside run_local. Keep the top-level EXIT trap active.
setopt POSIX_TRAPS
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077

fail() { print -ru2 -- "FAIL: $*"; exit 1; }
(( $# <= 1 )) || fail "Usage: $0 [Waco.app]"
readonly scripts_dir="${0:A:h}"
source_app="${1:-${scripts_dir:h}/dist/Waco.app}"
source_app="${source_app:A}"
readonly bundle_id=jp.huntersite.hsshot
readonly info="$source_app/Contents/Info.plist"
[[ -f "$info" && -x "$source_app/Contents/MacOS/HSShot" ]] || fail "Build Waco.app first"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$info")" == "$bundle_id" ]] || fail "Unexpected bundle ID"
readonly original_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")"
[[ "$original_version" == <->.<->.<-> ]] || fail "Expected version X.Y.Z"
readonly new_version="${original_version%.*}.$(( ${original_version##*.} + 1 ))"
readonly wrong_version="${original_version%.*}.$(( ${original_version##*.} + 2 ))"

readonly fixture="$(/usr/bin/mktemp -d /private/tmp/HSShot-install-test.XXXXXXXX)"
[[ "${fixture:h}" == /private/tmp && "${fixture:t}" == HSShot-install-test.* && -d "$fixture" && ! -L "$fixture" ]] ||
    fail "Invalid test directory"
cleanup() {
    local result=$?
    trap - EXIT
    trap '' HUP INT TERM
    set +e
    cd /
    if ! /bin/rm -R "$fixture" </dev/null || [[ -e "$fixture" || -L "$fixture" ]]; then
        fail "Test directory was not removed: $fixture"
    fi
    print -r -- "Removed test directory: $fixture"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
export HOME="$fixture/home" CFFIXED_USER_HOME="$fixture/home" TMPDIR="$fixture/tmp/" TMPPREFIX="$fixture/tmp/zsh"
/bin/mkdir -p "$HOME" "$TMPDIR"
cd "$fixture"

# Keep installer subprocesses confined even if argument parsing regresses.
run_local() {
    /usr/bin/sandbox-exec -D "ROOT=$fixture" -D "BLOCK=${denied_file:-$fixture/not-present}" -p '
        (version 1)
        (allow default)
        (deny network*)
        (deny file-read-data (literal (param "BLOCK")))
        (deny file-write* (require-not (require-any (subpath (param "ROOT")) (literal "/dev/null"))))
        (deny process-exec (literal "/usr/bin/open") (literal "/usr/sbin/installer") (literal "/usr/bin/sudo"))
    ' "$@" </dev/null
}

install_local() {
    local target_dir="$1"
    shift
    [[ "$target_dir" == "$fixture/"* && "${target_dir:A}" == "$fixture/"* ]] || fail "Unsafe destination"
    run_local /bin/zsh -f "$scripts_dir/install.sh" "$@" --destination "$target_dir"
}

verify_cleanup() {
    local -a leftovers
    leftovers=("$1"/.hs-shot-install.*(N))
    (( ${#leftovers[@]} == 0 )) || fail "Installer left a lock or working directory: ${leftovers[*]}"
}

reject() {
    local label="$1" target_dir="$2"
    shift
    if install_local "$@" > "$fixture/rejection.log" 2>&1; then
        /bin/cat "$fixture/rejection.log" >&2
        fail "$label was accepted"
    fi
    if /usr/bin/grep -Eiq 'sandbox-exec:|operation not permitted|curl:|https?://' "$fixture/rejection.log"; then
        /bin/cat "$fixture/rejection.log" >&2
        fail "$label reached the sandbox or attempted a download"
    fi
    verify_cleanup "$target_dir"
    print -r -- "Rejected: $label"
}

copy_bundle() {
    /bin/mkdir -p "${2:h}"
    /usr/bin/ditto --norsrc --noextattr --noqtn --noacl "$1" "$2"
}

verify_bundle() {
    [[ -d "$2" && ! -L "$2" ]] || fail "Missing or linked application: $2"
    /usr/bin/codesign --verify --deep --strict "$2"
    /usr/bin/diff -qr "$1" "$2" || fail "Unexpected bundle contents: $2"
}

readonly base="$fixture/original/Waco.app"
readonly update="$fixture/newer/Waco.app"
readonly broken="$fixture/broken/Waco.app"
readonly unrelated="$fixture/unrelated/Waco.app"
readonly destination="$fixture/Custom Applications"
readonly installed="$destination/Waco.app"
readonly archive="$fixture/Local Releases/Waco-$new_version.zip"
readonly check="$archive.sha256"

copy_bundle "$source_app" "$base"
verify_bundle "$source_app" "$base"

# Neither --local route should depend on the current working directory or
# move the source bundle. Older signed builds may lack the bundled script.
readonly checkout="$fixture/Local checkout"
readonly checkout_app="$checkout/dist/Waco.app"
readonly local_destination="$fixture/Local Applications"
/bin/mkdir -p "$checkout/scripts"
/bin/cp "$scripts_dir/install.sh" "$checkout/scripts/install.sh"
copy_bundle "$base" "$checkout_app"
run_local /bin/zsh -f "$checkout/scripts/install.sh" --local --destination "$local_destination"
verify_bundle "$base" "$checkout_app"
verify_bundle "$checkout_app" "$local_destination/Waco.app"
verify_cleanup "$local_destination"
readonly bundled="$fixture/Bundled/Waco.app"
readonly bundled_script="$bundled/Contents/Resources/install.sh"
copy_bundle "$base" "$bundled"
if [[ ! -f "$bundled_script" ]]; then
    /bin/cp "$scripts_dir/install.sh" "$bundled_script"
    run_local /usr/bin/codesign --force --sign - --timestamp=none --identifier "$bundle_id" "$bundled"
fi
/usr/bin/cmp "$scripts_dir/install.sh" "$bundled_script"
run_local /bin/zsh -f "$bundled_script" --local --destination "$local_destination"
verify_bundle "$bundled" "$local_destination/Waco.app"
verify_cleanup "$local_destination"
readonly legacy_source="$fixture/Legacy bundle/HS Shot.app"
copy_bundle "$bundled" "$legacy_source"
run_local /bin/zsh -f "$legacy_source/Contents/Resources/install.sh" --local --destination "$local_destination"
verify_bundle "$legacy_source" "$local_destination/Waco.app"
verify_cleanup "$local_destination"
print -r -- "Repository and bundled --local installations passed"

# Fail only the final validation, after the fully verified app was moved.
readonly rollback="$fixture/After failed validation"
denied_file="$rollback/Waco.app/Contents/Info.plist"
if install_local "$rollback" --app "$base" > "$fixture/rollback.log" 2>&1; then
    fail "Unexpected success despite blocked final validation"
fi
unset denied_file
/usr/bin/grep -q "インストール後の検証" "$fixture/rollback.log" || fail "Did not reach final validation"
[[ ! -e "$rollback/Waco.app" && ! -L "$rollback/Waco.app" ]] || fail "Failed installation was not rolled back"
verify_cleanup "$rollback"
print -r -- "Final verification failure restored empty destination"

copy_bundle "$base" "$update"
run_local /usr/bin/plutil -replace CFBundleShortVersionString -string "$new_version" "$update/Contents/Info.plist"
print -r -- "Upgrade fixture" > "$update/Contents/Resources/HSShot-Upgrade-Test.txt"
run_local /usr/bin/codesign --force --sign - --timestamp=none --identifier "$bundle_id" "$update"
/bin/mkdir -p "${archive:h}"
run_local /bin/zsh -f "$scripts_dir/build-zip.sh" "$update" "$archive"
[[ -s "$archive" && -s "$check" ]] || fail "Missing archive or checksum"
(cd "${archive:h}" && /usr/bin/shasum -a 256 "${archive:t}") > "$fixture/expected.sha256"
/usr/bin/cmp "$fixture/expected.sha256" "$check" || fail "Expected shasum -a 256 output with the ZIP basename"

# Both ZIP layouts must update an old installation in place. A mismatched
# root directory must be rejected even if the supplied digest is valid.
readonly legacy_dir="$fixture/Legacy Applications"
readonly legacy_app="$legacy_dir/HS Shot.app"
readonly legacy_zip="${archive:h}/HS-Shot-$new_version.zip"
copy_bundle "$base" "$legacy_app"
/bin/cp "$archive" "$legacy_zip"
(cd "${legacy_zip:h}" && /usr/bin/shasum -a 256 "${legacy_zip:t}") > "$legacy_zip.sha256"
reject "Waco payload under a legacy ZIP filename" "$legacy_dir" --zip "$legacy_zip"
verify_bundle "$base" "$legacy_app"
run_local /bin/zsh -f "$scripts_dir/build-zip.sh" --legacy "$update" "$legacy_zip"
install_local "$legacy_dir" --zip "$legacy_zip"
verify_bundle "$update" "$legacy_app"
install_local "$legacy_dir" --zip "$archive"
verify_bundle "$update" "$legacy_app"
[[ ! -e "$legacy_dir/Waco.app" ]] || fail "Unexpected duplicate installation"
verify_cleanup "$legacy_dir"
copy_bundle "$base" "$legacy_dir/Waco.app"
run_local /bin/zsh -f "$legacy_app/Contents/Resources/install.sh" --zip "$archive" --destination "$legacy_dir"
verify_bundle "$base" "$legacy_dir/Waco.app"
verify_bundle "$update" "$legacy_app"
verify_cleanup "$legacy_dir"
print -r -- "Legacy in-place updates passed"

install_local "$destination" --app "$base"
verify_bundle "$base" "$installed"
verify_cleanup "$destination"
print -r -- "Fresh app installation passed"

# Only the replacement has this resource. Deny reading it at the installed
# path to exercise rollback after an atomic swap of two valid signed apps.
denied_file="$installed/Contents/Resources/HSShot-Upgrade-Test.txt"
if install_local "$destination" --app "$update" > "$fixture/rollback.log" 2>&1; then
    fail "Unexpected upgrade despite blocked final validation"
fi
unset denied_file
/usr/bin/grep -q "インストール後の検証" "$fixture/rollback.log" || fail "Did not reach final upgrade validation"
verify_bundle "$base" "$installed"
verify_cleanup "$destination"
print -r -- "Final verification failure restored original signed bundle"

# For each negative case use a genuine upgrade and check the old bundle
# afterwards. A downgrade rejection must not mask broken ZIP validation.
printf '%064d  %s\n' 0 "${archive:t}" > "$check"
reject "wrong SHA-256" "$destination" --zip "$archive"
verify_bundle "$base" "$installed"
digest="$(/usr/bin/awk '{print $1}' "$fixture/expected.sha256")"
printf '%s  Waco-%s.zip\n' "$digest" "$wrong_version" > "$check"
reject "wrong filename in checksum" "$destination" --zip "$archive"
verify_bundle "$base" "$installed"
/bin/cp "$fixture/expected.sha256" "$check"
renamed="${archive:h}/Waco-$wrong_version.zip"
/bin/cp "$archive" "$renamed"
(cd "${renamed:h}" && /usr/bin/shasum -a 256 "${renamed:t}") > "$renamed.sha256"
reject "ZIP version differs from bundle version" "$destination" --zip "$renamed"
verify_bundle "$base" "$installed"

copy_bundle "$update" "$broken"
run_local /usr/bin/plutil -insert HSShotTestMutation -bool YES "$broken/Contents/Info.plist"
if /usr/bin/codesign --verify --deep --strict "$broken" 2>/dev/null; then
    fail "Invalid fixture still has a valid signature"
fi
reject "damaged signature" "$destination" --app "$broken"
verify_bundle "$base" "$installed"
broken_zip="${broken:h}/${archive:t}"
/usr/bin/ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$broken" "$broken_zip"
(cd "${broken_zip:h}" && /usr/bin/shasum -a 256 "${broken_zip:t}") > "$broken_zip.sha256"
reject "damaged signature despite a matching ZIP checksum" "$destination" --zip "$broken_zip"
verify_bundle "$base" "$installed"
reject "malformed release version" "$destination" --version '1.2.invalid'
verify_bundle "$base" "$installed"

# The app must exit before the installer tries to acquire its lock. Keep
# both the lock and the old executable open until the simulated app exits.
readonly automatic="$fixture/Automatic Applications"
readonly auto_app="$automatic/Waco.app"
copy_bundle "$bundled" "$auto_app"
readonly auto_id="$(/usr/bin/stat -f '%d:%i' "$auto_app")"
/bin/mkdir "$automatic/.hs-shot-install.lock"
(
    /bin/sleep 1
    /bin/rmdir "$automatic/.hs-shot-install.lock"
) 3<"$auto_app/Contents/MacOS/HSShot" &
launcher=$!
run_local /bin/zsh -f "$auto_app/Contents/Resources/install.sh" --zip "$archive" --destination "$automatic" \
    --after-exit "$launcher" "$digest" "$original_version" "$auto_id"
wait "$launcher"
verify_bundle "$update" "$auto_app"
verify_cleanup "$automatic"
[[ -s "$archive" && -s "$check" ]] || fail "Handoff inputs were deleted"
readonly updated_id="$(/usr/bin/stat -f '%d:%i' "$auto_app")"
reject "automatic reinstall" "$automatic" --zip "$archive" --after-exit "$launcher" "$digest" "$new_version" "$updated_id"
[[ "$(/usr/bin/stat -f '%d:%i' "$auto_app")" == "$updated_id" ]] || fail "Same version was replaced"

readonly installed_id="$(/usr/bin/stat -f '%d:%i' "$installed")"
handoff=(--after-exit "$launcher" "$digest" "$original_version" "$installed_id")
reject "automatic app copy" "$destination" --app "$update" "${handoff[@]}"
reject "automatic legacy ZIP" "$destination" --zip "$legacy_zip" "${handoff[@]}"
reject "automatic fresh install" "$rollback" --zip "$archive" "${handoff[@]}"
reject "invalid process ID" "$destination" --zip "$archive" --after-exit 0 "$digest" "$original_version" "$installed_id"
reject "stale identity" "$destination" --zip "$archive" --after-exit "$launcher" "$digest" "$original_version" "$auto_id"
reject "stale version" "$destination" --zip "$archive" --after-exit "$launcher" "$digest" 0.0.0 "$installed_id"
reject "wrong handoff SHA-256 with valid sidecar" "$destination" --zip "$archive" \
    --after-exit "$launcher" "$(printf '%064d' 0)" "$original_version" "$installed_id"
/usr/bin/grep -q "自動更新で確認した ZIP" "$fixture/rejection.log" || fail "Did not compare the staged digest"
reject "app reopened" "$destination" --zip "$archive" "${handoff[@]}" 3<"$installed/Contents/MacOS/HSShot"
/usr/bin/grep -q "起動中" "$fixture/rejection.log" || fail "Did not check for a relaunch"
reject "launcher still alive" "$destination" --zip "$archive" --after-exit "$$" "$digest" "$original_version" "$installed_id"
/usr/bin/grep -q "終了を確認できない" "$fixture/rejection.log" || fail "Did not reach the exit timeout"
[[ "$(/usr/bin/stat -f '%d:%i' "$installed")" == "$installed_id" ]] || fail "Rejected handoff replaced the app"
verify_bundle "$base" "$installed"
print -r -- "Automatic updates after exit passed"

install_local "$destination" --zip "$archive"
verify_bundle "$update" "$installed"
verify_cleanup "$destination"
reject "downgrade" "$destination" --app "$base"
verify_bundle "$update" "$installed"
print -r -- "ZIP upgrade and downgrade protection passed"

copy_bundle "$base" "$unrelated"
run_local /usr/bin/plutil -replace CFBundleIdentifier -string org.example.fixture "$unrelated/Contents/Info.plist"
run_local /usr/bin/codesign --force --sign - --timestamp=none --identifier org.example.fixture "$unrelated"
copy_bundle "$unrelated" "$fixture/Other/Waco.app"
reject "replacing an unrelated app" "$fixture/Other" --app "$update"
verify_bundle "$unrelated" "$fixture/Other/Waco.app"
copy_bundle "$unrelated" "$fixture/Unrelated Legacy/HS Shot.app"
reject "replacing an unrelated app with the old name" "$fixture/Unrelated Legacy" --app "$update"
verify_bundle "$unrelated" "$fixture/Unrelated Legacy/HS Shot.app"

copy_bundle "$base" "$fixture/Protected/Waco.app"
/bin/mkdir "$fixture/Linked App"
/bin/ln -s "$fixture/Protected/Waco.app" "$fixture/Linked App/Waco.app"
reject "linked app" "$fixture/Linked App" --app "$update"
[[ -L "$fixture/Linked App/Waco.app" ]] || fail "App link was replaced"
verify_bundle "$base" "$fixture/Protected/Waco.app"
/bin/ln -s "$fixture/Protected" "$fixture/Linked Directory"
reject "linked installation directory" "$fixture/Linked Directory" --zip "$archive"
[[ -L "$fixture/Linked Directory" ]] || fail "Directory link was replaced"
verify_bundle "$base" "$fixture/Protected/Waco.app"
verify_bundle "$source_app" "$base"
print -r -- "Local installation tests passed"
