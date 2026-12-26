#!/bin/bash
# Publish a pushed tag: build the app from it, then create the GitHub release
# with the notes for that version in CHANGELOG.md and the app attached.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { echo "Silvergrain: $*" >&2; exit 1; }
[[ $# == 1 && $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Usage: Scripts/release.sh v0.2.0"
version=${1#v}
if [[ -z ${ZIG:-} && -x .build/toolchain/bin/python-zig ]]; then
    export ZIG="$PWD/.build/toolchain/bin/python-zig"
fi
git fetch --quiet origin "refs/tags/$1:refs/tags/$1"

work=$(mktemp -d)
trap 'rm -R "$work"' EXIT
mkdir "$work/source" "$work/test"
git archive "$1" | tar -x -C "$work/source"
awk -v heading="## [$version]" '
    index($0, heading) == 1 { found = 1; next }
    found && (/^## / || /^\[[^]]*\]: /) { exit }
    found { print }' "$work/source/CHANGELOG.md" > "$work/notes.md"
grep -q '^- ' "$work/notes.md" || fail "CHANGELOG.md has no notes for $version"
cat >> "$work/notes.md" <<NOTES
### Install

Download \`Silvergrain-$version.zip\`, open it and move Silvergrain to Applications. The app isn't notarised by Apple yet, so macOS blocks it the first time. [How to open it](https://github.com/paulbalaji/silvergrain/blob/$1/README.md#install)
NOTES

"$work/source/Scripts/package.sh"
app="$work/source/.build/Silvergrain.app"
binary="$app/Contents/MacOS/Silvergrain"
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$version" ]] ||
    fail "The app does not report version $version"
# Don't publish paths from the Mac that built it.
if strings -a "$binary" | grep -F -e "$HOME" -e "$work"; then fail "The app contains a local path"; fi

zip="$work/Silvergrain-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
ditto -x -k "$zip" "$work/test"
codesign --verify --strict "$work/test/Silvergrain.app"
"$work/test/Silvergrain.app/Contents/MacOS/Silvergrain" --check-workspace
(cd "$work" && shasum -a 256 "Silvergrain-$version.zip" > "Silvergrain-$version.zip.sha256")
gh release create "$1" --verify-tag --title "Silvergrain $version" --notes-file "$work/notes.md" \
    "$zip" "$zip.sha256"
cat "$zip.sha256"
