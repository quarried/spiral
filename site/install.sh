#!/bin/sh
set -eu
origin=''
checksum=''
fail() { printf 'Spiral: %s\n' "$*" >&2; exit 1; }

links() {
    if [ "$system" = Darwin ]; then
        "$1" "$HOME/Applications/Spiral.app" "$app/Spiral.app"
    else
        "$1" "$share/applications/io.spiral.DiskUsage.desktop" "$app/spiral.desktop"
        "$1" "$share/icons/hicolor/scalable/apps/io.spiral.DiskUsage.svg" "$app/spiral.svg"
    fi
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
    ln -s "$2" "$1"
    touch "$work/added-${2##*/}"
}

remove_link() {
    if [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; then rm "$1"; fi
}

fetch() {
    case "$1" in
        https://*) protocol=https ;;
        http://localhost:*|http://127.0.0.1:*) protocol=http ;;
        *) fail "Expected an HTTPS installer URL." ;;
    esac
    curl -qfsSL --proto "=$protocol" --proto-redir "=$protocol" --connect-timeout 15 "$1" -o "$2"
}

undo_link() {
    if [ -f "$work/added-${2##*/}" ]; then remove_link "$1" "$2"; fi
}

cleanup() {
    if [ "$committed" = no ]; then links undo_link; fi
    if [ -d "$work/previous" ] && [ ! -e "$app" ]; then mv "$work/previous" "$app" || return 1; fi
    rm -rf "$work"
    rmdir "$lock"
}

install_app() {
    [ "$(id -u)" != 0 ] || fail "Run without sudo."
    mkdir -p "$share"
    lock="$share/.spiral-install.lock"
    mkdir "$lock" 2>/dev/null || fail "Another installation is running. Check $lock."
    work=$(mktemp -d "$share/.spiral.XXXXXXXX") || { rmdir "$lock"; exit 1; }
    committed=no
    trap cleanup EXIT
    trap 'exit 1' INT HUP TERM
    if [ -e "$app" ] || [ -L "$app" ]; then managed || fail "Unrecognized installation at $app"; fi
    links check_link
    src="$work/source"
    stage="$work/new"
    mkdir "$src" "$stage"
    if [ -n "$origin" ]; then
        echo 'Downloading Spiral…'
        fetch "${origin}source.tar.gz" "$work/source.tar.gz"
        if command -v sha256sum >/dev/null; then
            sum=$(sha256sum < "$work/source.tar.gz")
        else
            sum=$(shasum -a 256 < "$work/source.tar.gz")
        fi
        [ "${sum%% *}" = "$checksum" ] || fail "The source checksum changed. Run the installer again."
        tar -xzf "$work/source.tar.gz" -C "$src"
    else
        origin=$(cd "$(dirname "$0")/.." && pwd -P)
        cp -R "$origin/Makefile" "$origin/src" "$origin/assets" "$origin/site" "$src/"
    fi
    case "$system" in
        Darwin)
            sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)
            [ "${sdk%%.*}" -ge 26 ] 2>/dev/null || fail "Install Xcode 26 or its Command Line Tools." ;;
        Linux)
            pkg-config --exists gtk4 2>/dev/null || fail "Install pkg-config and the GTK 4 development files." ;;
        *) fail "Spiral runs on macOS and Linux." ;;
    esac
    echo 'Building Spiral…'
    make -s -C "$src" all
    if [ "$system" = Darwin ]; then
        codesign --verify --strict "$src/Spiral.app"
        mv "$src/Spiral.app" "$stage/"
    else
        mv "$src/spiral" "$stage/"
        cp "$src/assets/spiral.svg" "$stage/"
        sed '/^Exec=/d' "$src/assets/io.spiral.DiskUsage.desktop" > "$stage/spiral.desktop"
        printf 'Exec="%s/.local/bin/spiral" %%f\n' "$HOME" >> "$stage/spiral.desktop"
    fi
    install -m 755 "$src/site/install.sh" "$stage/cli"
    printf '%s\n' "$origin" > "$stage/source"
    make -s -C "$src" version > "$stage/version"
    echo io.spiral.DiskUsage > "$stage/.managed"
    links add_link
    if [ -d "$app" ]; then mv "$app" "$work/previous"; fi
    mv "$stage" "$app"
    committed=yes
    printf 'Installed Spiral %s.\n' "$(cat "$app/version")"
    if [ "$(command -v spiral || true)" = "$HOME/.local/bin/spiral" ]; then
        echo 'Run spiral to open it.'
    else
        echo 'Run ~/.local/bin/spiral to open it. Put ~/.local/bin first in your PATH to use spiral.'
    fi
}

managed() {
    [ ! -L "$app" ] && [ -f "$app/.managed" ] && [ "$(cat "$app/.managed")" = io.spiral.DiskUsage ]
}

main() {
    case "${HOME:-}" in /?*) ;; *) fail "Set HOME to your home directory." ;; esac
    system=$(uname -s)
    share="$HOME/.local/share"
    app="$share/spiral-app"
    if [ "${0##*/}" != spiral ]; then
        [ "$#" -eq 0 ] || fail "Usage: sh site/install.sh"
        install_app
        return
    fi
    managed || fail "Run the installer again."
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
                    fetch "$from" "$installer"
                    [ "$(head -n 1 "$installer")" = '#!/bin/sh' ] || fail "Installer unavailable."
                    sh "$installer" ;;
            esac ;;
        uninstall)
            lock="$share/.spiral-install.lock"
            mkdir "$lock" 2>/dev/null || fail "An installation is running."
            trap 'rmdir "$lock"' EXIT
            links remove_link
            rm -rf "$app"
            echo 'Removed Spiral. Settings and logs were kept.' ;;
        *)
            if [ "$#" -eq 1 ]; then
                [ -d "$1" ] || fail "No such folder: $1"
                set -- "$(cd "$1" && pwd -P)"
            fi
            if [ "$system" = Darwin ]; then
                exec open -a "$app/Spiral.app" "$@"
            else
                exec "$app/spiral" "$@"
            fi ;;
    esac
}
main "$@"
