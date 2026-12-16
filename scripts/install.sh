#!/bin/zsh -f
# Waco's app-only installer. No package installer, Apple Events or privileged helper.
set -euo pipefail
# Keep EXIT cleanup active when errexit fires inside a zsh function.
setopt POSIX_TRAPS
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset DITTONORSRC UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT

usage() {
    print -r -- 'Waco をインストールします。起動中の Waco は先に ⌘Q で終了してください。

  /bin/zsh -f scripts/install.sh --local [--destination "/absolute/apps dir"]
  /bin/zsh -f scripts/install.sh --app "/absolute/Waco.app" [--destination "/absolute/apps dir"]
  /bin/zsh -f scripts/install.sh --zip "/absolute/Waco-X.Y.Z.zip" [--destination "/absolute/apps dir"]
  /bin/zsh -f scripts/install.sh --version X.Y.Z [--destination "/absolute/apps dir"]

--local    リポジトリの dist/Waco.app、同梱スクリプトの場合はそのアプリをコピー
--app      指定したアプリをコピー
--zip      隣の .zip.sha256 で ZIP を照合して展開
--version  GitHub Releases の指定バージョンの ZIP と .zip.sha256 を取得
--destination  インストール先のフォルダ（既定は /Applications）
旧版の HS Shot.app のみがある場合は、その場所で更新します。
--help     この説明を表示'
}

fail() { print -ru2 -- "Waco: $*"; exit 1; }

mode=''
input=''
destination=/Applications
destination_set=0
after_pid=''
while (( $# )); do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --local|--app|--zip|--version)
            [[ -z "$mode" ]] || fail "インストール元は1つだけ指定してください。"
            mode="$1"
            if [[ "$mode" == --local ]]; then
                script_dir="${0:A:h}"
                if [[ "$script_dir" == */"Waco.app/Contents/Resources" ||
                      "$script_dir" == */"HS Shot.app/Contents/Resources" ]]; then
                    input="${script_dir:h:h}"
                else
                    input="${script_dir:h}/dist/Waco.app"
                fi
                mode=--app
            else
                (( $# >= 2 )) || fail "$1 の値が必要です。"
                input="$2"
                shift
            fi
            ;;
        --destination)
            (( $# >= 2 && !destination_set )) || fail "--destination には1つの絶対パスを指定してください。"
            destination="$2"
            destination_set=1
            shift
            ;;
        --after-exit)
            # Private handoff from Waco. Never fall back to a manual installation.
            (( $# >= 5 )) && [[ -z "$after_pid" && "$2" =~ '^[1-9][0-9]{0,8}$' && "$2" != 1 &&
                "$3" =~ '^[0-9a-f]{64}$' && "$5" =~ '^[0-9]+:[0-9]+$' ]] ||
                fail "自動更新の引き継ぎ情報が不正です。"
            after_pid="$2"
            expected_digest="$3"
            expected_version="$4"
            expected_id="$5"
            shift 4
            ;;
        *) fail "不明な引数です。--help を確認してください。" ;;
    esac
    shift
done
[[ -n "$mode" ]] || { usage >&2; exit 1; }

# Reject user-chosen symlinks, including parent components. macOS itself
# exposes temporary directories through the /tmp and /var aliases.
checked_path() {
    local value="$1" part
    [[ "$value" == /* && "$value/" != */../* && "$value" != *[[:cntrl:]]* ]] ||
        fail "絶対パスを指定してください。"
    part="${value:a}"
    while [[ "$part" != / ]]; do
        [[ ! -L "$part" || "$part" == /tmp || "$part" == /var ]] ||
            fail "シンボリックリンクは使用できません。$part"
        part="${part:h}"
    done
    print -r -- "${value:A}"
}

valid_version() {
    [[ "$1" =~ '^(0|[1-9][0-9]{0,8})(\.(0|[1-9][0-9]{0,8})){2}$' ]]
}

if [[ -n "$after_pid" ]]; then
    [[ "$mode" == --zip && "$destination_set" == 1 && "${input:t}" == Waco-*.zip ]] &&
        valid_version "$expected_version" || fail "自動更新には Waco の ZIP、保存先、現在のバージョンが必要です。"
    # The launcher can already have exited. Never hold the install lock
    # while waiting for it, and let the normal lsof checks catch a relaunch.
    for attempt in {1..100}; do
        kill -0 "$after_pid" 2>/dev/null || break
        /bin/sleep 0.1
    done
    if kill -0 "$after_pid" 2>/dev/null; then
        fail "Waco の終了を確認できないため、自動更新を中止しました。"
    fi
fi

verify_app() {
    local app="$1" plist="$1/Contents/Info.plist" executable="$1/Contents/MacOS/HSShot"
    local unexpected version
    [[ -d "$app" && ! -L "$app" && -f "$plist" && -f "$executable" && -x "$executable" ]] ||
        fail "Waco.app の構成を確認してください。$app"
    unexpected="$(/usr/bin/find -P "$app" ! -type f ! -type d -print)" || fail "アプリを確認できません。"
    [[ -z "$unexpected" ]] || fail "リンクまたは特殊なファイルが含まれています。"
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$plist")" == jp.huntersite.hsshot &&
       "$(/usr/bin/plutil -extract CFBundleExecutable raw -o - "$plist")" == HSShot ]] ||
        fail "Waco 以外のアプリは処理できません。$app"
    version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$plist")" ||
        fail "バージョンを読み取れません。"
    valid_version "$version" || fail "アプリのバージョンが不正です。"
    /usr/bin/codesign --verify --deep --strict -R='identifier "jp.huntersite.hsshot"' "$app" ||
        fail "コード署名を確認できません。$app"
    print -r -- "$version"
}

destination="$(checked_path "$destination")"
[[ "${destination:l}/" != *.app/* ]] || fail "アプリ内にはインストールできません。"
# Keep an existing legacy installation at its own path. If both names
# exist, only the legacy app's own update command targets the old name.
target="$destination/Waco.app"
legacy="$destination/HS Shot.app"
if [[ -z "$after_pid" && ( -e "$legacy" || -L "$legacy" ) &&
      ( ( ! -e "$target" && ! -L "$target" ) || "${0:A:h:h:h}" == "$legacy" ) ]]; then
    target="$legacy"
fi
prefix=Waco
archive_app=Waco.app
if [[ "$mode" == --app ]]; then
    input="$(checked_path "$input")"
    [[ "$input" == *.app && "$input" != "$target" && ! "$input" -ef "$target" &&
       "$input/" != "$target/"* ]] || fail "コピー元とインストール先には別の場所を指定してください。"
    requested="$(verify_app "$input")"
else
    if [[ "$mode" == --version ]]; then
        requested="$input"
    else
        original_zip="$input"
        input="$(checked_path "$input")"
        requested="${input:t}"
        if [[ "$requested" == HS-Shot-* ]]; then
            prefix=HS-Shot
            archive_app="HS Shot.app"
        fi
        requested="${requested#$prefix-}"
        requested="${requested%.zip}"
        [[ "${input:t}" == "$prefix-$requested.zip" && -f "$input" &&
           -f "$input.sha256" && ! -L "$input.sha256" ]] ||
            fail "Waco-X.Y.Z.zip と同じ場所に .zip.sha256 が必要です。"
    fi
    valid_version "$requested" || fail "バージョンを X.Y.Z 形式で指定してください。"
fi

if [[ -z "$after_pid" ]]; then
    /bin/mkdir -p "$destination" || fail "インストール先を作成できません。"
fi
[[ -d "$destination" && -w "$destination" && ! -L "$destination" ]] ||
    fail "書き込めるフォルダを --destination で指定してください。"

# Same-volume renamex_np provides an atomic swap on update, and a
# no-overwrite create on first install. JavaScript calls only this libc API.
atomic_move() {
    /usr/bin/osascript -l JavaScript -e '
ObjC.bindFunction("renamex_np", ["int", ["char *", "char *", "unsigned int"]])
function run(args) {
    const RENAME_SWAP = 2, RENAME_EXCL = 4, RENAME_NOFOLLOW_ANY = 16
    const flags = (args[2] === "swap" ? RENAME_SWAP : RENAME_EXCL) | RENAME_NOFOLLOW_ANY
    if ($.renamex_np(args[0], args[1], flags) !== 0) throw Error("Waco: renamex_np failed")
}' "$1" "$2" "$3"
}

identity() { /usr/bin/stat -f '%d:%i' "$1" 2>/dev/null; }
lock="$destination/.hs-shot-install.lock"
work=''
new_id=''
old_id=''
committed=0

cleanup() {
    local result=$?
    trap - EXIT
    trap '' HUP INT TERM
    set +e
    if [[ -n "$new_id" && "$committed" == 0 ]]; then
        # Compare identities, not just a flag: a signal may arrive during the swap.
        if [[ "$(identity "$target")" == "$new_id" ]]; then
            if [[ -n "$old_id" ]]; then
                atomic_move "$staged" "$target" swap
            else
                atomic_move "$target" "$staged" create
            fi
        fi
        if [[ "$(identity "$staged")" != "$new_id" ]]; then
            print -ru2 -- "自動復旧できませんでした。退避先を保持しました。$work"
            work=''
            result=1
        fi
    fi
    if [[ -n "$work" && -d "$work" && ! -L "$work" ]]; then
        /bin/rm -r -- "$work" </dev/null || print -ru2 -- "作業フォルダが残っています。$work"
    fi
    /bin/rmdir "$lock"
    exit "$result"
}

/bin/mkdir "$lock" || fail "別のインストールが実行中か、保存先に書き込めません。"
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
work="$(/usr/bin/mktemp -d "$destination/.hs-shot-install.XXXXXXXX")"
staged="$work/next/$archive_app"
/bin/mkdir "$work/next"

check_not_running() {
    if /usr/sbin/lsof -nP -t -- "$target/Contents/MacOS/HSShot" > /dev/null 2>"$work/lsof.log"; then
        fail "Waco が起動中です。⌘Q で終了してからやり直してください。"
    elif [[ $? != 1 || -s "$work/lsof.log" ]]; then
        fail "起動状態を確認できませんでした。"
    fi
}

if [[ -e "$target" || -L "$target" ]]; then
    old_id="$(identity "$target")"
    existing="$(verify_app "$target")"
    if [[ -n "$after_pid" ]]; then
        [[ "$old_id" == "$expected_id" && "$existing" == "$expected_version" ]] ||
            fail "更新待ちの間に Waco が変更されました。"
        [[ "$requested" != "$existing" ]] || fail "同じバージョンには自動更新できません。"
    fi
    autoload -Uz is-at-least
    is-at-least "$existing" "$requested" || fail "ダウングレードできません。現在 $existing / 指定 $requested"
    check_not_running
elif [[ -n "$after_pid" ]]; then
    fail "自動更新の対象となる Waco.app がありません。"
fi

download() {
    /usr/bin/curl -q --fail --silent --show-error --location --max-redirs 5 \
        --proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 180 \
        --max-filesize "$2" --output "$work/$1" \
        "https://github.com/kaiamucun/HS_Shot/releases/download/v$requested/$1"
}

if [[ "$mode" == --app ]]; then
    /usr/bin/ditto --qtn "$input" "$staged"
else
    filename="$prefix-$requested.zip"
    archive="$work/$filename"
    if [[ "$mode" == --version ]]; then
        download "$filename.sha256" 4096
        download "$filename" 536870912
        original_zip="$filename"
    else
        /usr/bin/ditto --qtn "$input.sha256" "$archive.sha256"
        /usr/bin/ditto --qtn "$input" "$archive"
    fi
    [[ "$(/usr/bin/stat -f %z "$archive.sha256")" -le 4096 ]] || fail "SHA-256 ファイルが大きすぎます。"
    # Never follow a path supplied by the checksum file.
    checksum="$(<"$archive.sha256")"
    digest="$(/usr/bin/shasum -a 256 < "$archive")"
    digest="${digest%% *}"
    [[ "$checksum" == "$digest  $filename" || "$checksum" == "$digest  $original_zip" ]] ||
        fail "SHA-256 またはファイル名が一致しません。"
    [[ -z "$after_pid" || "$digest" == "$expected_digest" ]] ||
        fail "自動更新で確認した ZIP の SHA-256 が一致しません。"

    # Reject unsafe paths and special entries before asking ditto to extract.
    /usr/bin/zipinfo -1 "$archive" | /usr/bin/awk -F/ -v app="$archive_app" '
        NF < 2 || ($1 != app && $1 != "__MACOSX") || /[[:cntrl:]\\]/ || seen[tolower($0)]++ { exit 1 }
        { for (i=1; i<=NF; i++) if ($i==".." || $i=="." || ($i=="" && i<NF)) exit 1 }
        END { if (!NR) exit 1 }
    ' || fail "ZIP のファイル名または構成が不正です。"
    /usr/bin/tar -tvf "$archive" | /usr/bin/awk '
        !/^[-d]/ || (size += $5) > 536870912 { exit 1 }
    ' || fail "ZIP にリンクや特殊なファイルが含まれているか、展開サイズが大きすぎます。"
    /usr/bin/ditto -x -k --qtn "$archive" "$work/next"
fi

[[ "$(verify_app "$staged")" == "$requested" ]] || fail "指定バージョンとアプリが一致しません。"
if [[ -n "$old_id" ]]; then
    [[ "$(identity "$target")" == "$old_id" && ! -L "$target" ]] || fail "インストール先が変更されています。"
    [[ -z "$after_pid" || "$(verify_app "$target")" == "$expected_version" ]] ||
        fail "インストール中に Waco が変更されました。"
    check_not_running
fi
new_id="$(identity "$staged")"
if [[ -n "$old_id" ]]; then
    atomic_move "$staged" "$target" swap
    [[ "$(identity "$staged")" == "$old_id" ]] || fail "更新対象のアプリが変更されました。"
else
    atomic_move "$staged" "$target" create
fi
[[ "$(identity "$target")" == "$new_id" && "$(verify_app "$target")" == "$requested" ]] ||
    fail "インストール後の検証に失敗しました。"
committed=1
print -r -- "Waco $requested をインストールしました。$target"
