#!/bin/sh
set -eu
remote=$(git remote get-url --push origin)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
git init -q -b gh-pages "$stage"
if [ -n "$(git ls-remote --heads "$remote" refs/heads/gh-pages)" ]; then
    git -C "$stage" fetch -q --depth=1 "$remote" refs/heads/gh-pages
    git -C "$stage" reset -q --mixed FETCH_HEAD
fi
python3 -m zipfile -e "$1" "$stage"
git -C "$stage" add -Af .
if ! git -C "$stage" diff --cached --quiet; then
    git -C "$stage" commit -qm "Publish static site"
    git -C "$stage" push "$remote" HEAD:refs/heads/gh-pages
fi
