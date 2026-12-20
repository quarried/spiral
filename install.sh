#!/bin/sh
set -eu
unset CDPATH
origin='https://disk.cesa.casa/'
checksum='fefb79620c0be1a176d24fbdb638cb00ffdccd71335155bc79c00c95734d456b'
fail() { printf 'Spiral: %s\n' "$*" >&2; exit 1; }

links() {
    "$1" "$HOME/Applications/Spiral.app" "$app/Spiral.app"
    "$1" "$HOME/.local/bin/spiral" "$app/cli"
}

check_link() {
    if [ -L "$1" ]; then
        [ "$(readlink "$1")" = "$2" ] || fail "Another installation owns $1"
    elif [ -e "$1" ]; then
        fail "Move $1 aside before installing."
    fi
}

add_link() {
    [ ! -L "$1" ] || return 0
    mkdir -p "$(dirname "$1")"
    touch "$work/added-${2##*/}"
    ln -s "$2" "$1"
}

remove_link() {
    if [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; then
        if [ "$restoring" = yes ]; then touch "$work/removed-${2##*/}"; fi
        rm "$1"
    fi
}

restore_link() {
    if [ -f "$work/removed-${2##*/}" ] && [ ! -e "$1" ] && [ ! -L "$1" ]; then
        ln -s "$2" "$1"
    fi
}

fetch() {
    case "$1" in
        https://*)
            curl -qfsSL --proto '=https' --proto-redir '=https' --tlsv1.2 --max-redirs 3 \
                --connect-timeout 15 --max-time 120 "$1" -o "$2" ;;
        http://localhost:*|http://127.0.0.1:*)
            # Keep local previews on loopback.
            authority=${1#http://}
            port=${authority%%/*}
            port=${port#*:}
            case "$port" in ''|*[!0-9]*) fail "Invalid local port." ;; esac
            curl -qfsSL --proto '=http' --noproxy '*' --resolve "localhost:$port:127.0.0.1" \
                --max-redirs 0 --connect-timeout 5 --max-time 30 "$1" -o "$2" ;;
        *) fail "Expected an HTTPS installer URL." ;;
    esac
}

undo_link() {
    if [ -f "$work/added-${2##*/}" ]; then remove_link "$1" "$2"; fi
}

managed() {
    [ -d "$1" ] && [ ! -L "$1" ] && [ ! -L "$1/.managed" ] && [ -f "$1/.managed" ] &&
        [ "$(cat "$1/.managed")" = io.spiral.DiskUsage ]
}

checksums() {
    shasum -a 256 cli source version .managed && find -s Spiral.app -type f -exec shasum -a 256 {} +
}

unmodified() {
    managed "$1" || return 1
    for entry in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        [ ! -L "$entry" ] || return 1
        [ -e "$entry" ] || continue
        case "${entry##*/}" in
            Spiral.app) [ -d "$entry" ] || return 1 ;;
            .managed|cli|source|version|.checksums) [ -f "$entry" ] || return 1 ;;
            *) return 1 ;;
        esac
    done
    codesign --verify --strict "$1/Spiral.app" 2>/dev/null || return 1
    [ -z "$(find "$1/Spiral.app" ! -type d ! -type f -print)" ] || return 1
    [ -f "$1/.checksums" ] && (cd "$1" && checksums) > "$work/verify" && cmp -s "$1/.checksums" "$work/verify"
}

cleanup() {
    if [ "$committed" = no ]; then links undo_link; fi
    if [ -e "$work/previous" ] || [ -L "$work/previous" ]; then
        if [ "$restoring" = yes ] && [ "$committed" = no ] && [ ! -e "$app" ] && [ ! -L "$app" ]; then
            mv "$work/previous" "$app" || return 1
            links restore_link
        elif ! unmodified "$work/previous"; then
            backup=$(mktemp -d "$share/spiral-backup.XXXXXXXX") || return 1
            mv "$work/previous" "$backup/spiral-app" || return 1
            printf 'Saved the previous installation and any extra files in %s\n' "$backup"
        fi
    fi
    rm -rf "$work"
}

begin_change() {
    lock="$share/.spiral-install.lock"
    if [ -L "$lock" ] || { [ -e "$lock" ] && [ ! -f "$lock" ]; }; then
        fail "Check the installation lock at $lock."
    fi
    # The open descriptor owns the lock. A leftover file after a crash is safe.
    exec 9<>"$lock"
    /usr/bin/lockf -s -t 0 9 || fail "Another installation is running. Check $lock."
    work=$(mktemp -d "$share/.spiral.XXXXXXXX")
    committed=no
    restoring=no
    trap cleanup EXIT
    trap 'exit 1' INT HUP TERM
}

publish() {
    # Keep both launch links valid throughout an update. A failed swap leaves
    # the previous installation in place, including on unsupported volumes.
    xcrun clang -x c -o "$work/publish" - <<'END_PUBLISH'
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) return 1;
    if (renamex_np(argv[1], argv[2], argc == 4 ? RENAME_SWAP : RENAME_EXCL) == 0) return 0;
    perror("Spiral could not publish the installation");
    return 1;
}
END_PUBLISH
    if [ -d "$app" ]; then
        managed "$app" || fail "The installation changed at $app"
        mv "$stage" "$work/previous"
        "$work/publish" "$work/previous" "$app" swap
    else
        "$work/publish" "$stage" "$app"
    fi
    committed=yes
}

install_app() {
    [ "$(id -u)" != 0 ] || fail "Run without sudo."
    sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)
    [ "${sdk%%.*}" -ge 26 ] 2>/dev/null || fail "Install Xcode 26 or its Command Line Tools."
    mkdir -p "$share"
    begin_change
    if [ -e "$app" ] || [ -L "$app" ]; then managed "$app" || fail "Unrecognized installation at $app"; fi
    links check_link
    src="$work/source"
    stage="$work/new"
    mkdir "$src" "$stage"
    if [ -n "$origin" ]; then
        echo 'Downloading Spiral…'
        fetch "${origin}source.tar.gz" "$work/source.tar.gz"
        sum=$(shasum -a 256 < "$work/source.tar.gz")
        [ "${sum%% *}" = "$checksum" ] || fail "The source checksum changed. Run the installer again."
        tar -xzf "$work/source.tar.gz" -C "$src"
    else
        origin=$(cd "$(dirname "$0")/.." && pwd -P)
        cp -R "$origin/Makefile" "$origin/src" "$origin/assets" "$origin/site" "$src/"
    fi
    echo 'Building Spiral…'
    make -s -j 4 -C "$src" all
    codesign --verify --strict "$src/Spiral.app"
    mv "$src/Spiral.app" "$stage/"
    install -m 755 "$src/site/install.sh" "$stage/cli"
    printf '%s\n' "$origin" > "$stage/source"
    make -s -C "$src" version > "$stage/version"
    echo io.spiral.DiskUsage > "$stage/.managed"
    (cd "$stage" && checksums > .checksums)
    if [ -e "$app" ] || [ -L "$app" ]; then managed "$app" || fail "The installation changed at $app"; fi
    links check_link
    links add_link
    publish
    printf 'Installed Spiral %s.\n' "$(cat "$app/version")"
    if [ "$(command -v spiral || true)" = "$HOME/.local/bin/spiral" ]; then
        echo 'Run spiral to open it.'
    else
        echo 'Run ~/.local/bin/spiral to open it. Put ~/.local/bin first in your PATH to use spiral.'
    fi
}

main() {
    case "${HOME:-}" in /?*) ;; *) fail "Set HOME to your home directory." ;; esac
    [ "$(uname -s)" = Darwin ] || fail "Spiral requires macOS."
    share="$HOME/.local/share"
    app="$share/spiral-app"
    if [ "${0##*/}" != spiral ]; then
        [ "$#" -eq 0 ] || fail "Usage: sh site/install.sh"
        install_app
        return
    fi
    managed "$app" || fail "Run the installer again."
    [ "$#" -le 1 ] || fail "Usage: spiral [folder | update | uninstall | --version]"
    case "${1:-}" in
        -h|--help|help) echo 'Usage: spiral [folder | update | uninstall | --version]' ;;
        -v|--version) printf 'Spiral %s\n' "$(cat "$app/version")" ;;
        update)
            from=$(cat "$app/source")
            case "$from" in
                /*) exec sh "$from/site/install.sh" ;;
                *)
                    installer=$(mktemp)
                    trap 'rm -f "$installer"' EXIT
                    fetch "${from%/}/install.sh" "$installer"
                    [ "$(head -n 1 "$installer")" = '#!/bin/sh' ] || fail "Installer unavailable."
                    sh "$installer" ;;
            esac ;;
        uninstall)
            begin_change
            restoring=yes
            managed "$app" || fail "The installation changed at $app"
            mv "$app" "$work/previous"
            links remove_link
            committed=yes
            echo 'Removed Spiral. Settings and logs were kept.' ;;
        *)
            if [ "$#" -eq 1 ]; then
                [ -d "$1" ] || fail "No such folder: $1"
                case "$1" in /*) folder=$1 ;; *) folder=./$1 ;; esac
                folder=$(cd -P -- "$folder" && printf '%s.' "$PWD")
                set -- "${folder%.}"
            fi
            exec open -a "$app/Spiral.app" "$@" ;;
    esac
}
main "$@"
