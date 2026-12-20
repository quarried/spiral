#!/bin/sh
set -eu
unset CDPATH
root=$(pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/spiral-install.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/test home"
app="$HOME/.local/share/spiral-app"
cli="$HOME/.local/bin/spiral"
launch="$HOME/Applications/Spiral.app"
mkdir -p "$HOME" "$tmp/bin" "$tmp/other/site"
export CDPATH="$tmp/other"

sh site/install.sh
test "$(cat "$app/source")" = "$root"
test "$("$cli" --version)" = "Spiral $(make -s version)"
test "$(readlink "$launch")" = "$app/Spiral.app"
(cd "$app" && shasum -a 256 -c .checksums)

# Capture the CLI argument without opening a window.
cat > "$tmp/bin/open" <<'EOF'
#!/bin/sh
printf '%s\n' "$3"
EOF
chmod +x "$tmp/bin/open"
test "$(PATH="$tmp/bin:$PATH" "$cli" site)" = "$root/site"
mkdir "$tmp/-"
(cd "$tmp" && test "$(PATH="$tmp/bin:$PATH" "$cli" -)" = "$(pwd -P)/-")

# Fail on the second unlink and check that rollback restores the first.
cat > "$tmp/bin/rm" <<'EOF'
#!/bin/sh
if [ "$1" = "$HOME/.local/bin/spiral" ]; then exit 1; fi
exec /bin/rm "$@"
EOF
chmod +x "$tmp/bin/rm"
if PATH="$tmp/bin:$PATH" "$cli" uninstall; then exit 1; fi
test -x "$cli"
test -x "$launch/Contents/MacOS/spiral"

printf 'custom\n' > "$app/Spiral.app/Contents/Resources/extra"
codesign --force --sign - "$app/Spiral.app"
"$cli" update
test ! -f "$app/Spiral.app/Contents/Resources/extra"
test "$(cat "$HOME"/.local/share/spiral-backup.*/spiral-app/Spiral.app/Contents/Resources/extra)" = custom
"$cli" uninstall
test ! -e "$app"
test ! -L "$cli"
test ! -L "$launch"
set -- "$HOME"/.local/share/spiral-backup.*
test "$#" = 1
echo "Installer tests passed"
