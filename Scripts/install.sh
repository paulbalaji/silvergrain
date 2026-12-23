#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "Silvergrain: $*" >&2; exit 1; }
[[ $# == 0 ]] || fail "Usage: Scripts/install.sh"
dest=${SILVERGRAIN_INSTALL_DIR-/Applications}
[[ $dest == /* && -d $dest && ! -L $dest && -w $dest ]] || fail "Choose a writable, non-symlink directory: $dest"
app="$dest/Silvergrain.app"

verify() {
    local bundle=$1
    [[ -d $bundle && ! -L $bundle && ! -L $bundle/Contents &&
       ! -L $bundle/Contents/Info.plist && ! -L $bundle/Contents/MacOS &&
       ! -L $bundle/Contents/MacOS/Silvergrain && -x $bundle/Contents/MacOS/Silvergrain ]] &&
        [[ $(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist") == com.paulbalaji.Silvergrain &&
           $(plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist") == Silvergrain ]] &&
        codesign --verify --strict -R='identifier "com.paulbalaji.Silvergrain"' "$bundle"
}

# Atomic same-volume swap leaves the old bundle at the staging path. A first
# install uses EXCL so an app that appeared during the build is never replaced.
publish() {
    swift - "$1" "$2" "$3" <<'SWIFT'
import Darwin
let args = CommandLine.arguments
let flags = args[3] == "swap" ? RENAME_SWAP : RENAME_EXCL
if renamex_np(args[1], args[2], UInt32(flags)) != 0 {
    perror("Silvergrain install")
    exit(1)
}
SWIFT
}

mode=create
if [[ -e $app || -L $app ]]; then
    verify "$app" || fail "Refusing to replace $app. Expected a signed Silvergrain app."
    mode=swap
    previous=$(stat -f '%d:%i' "$app")
fi

Scripts/package.sh
stage=$(mktemp -d "$dest/.Silvergrain-install.XXXXXXXX")
candidate="$stage/Silvergrain.app"
cleanup() {
    if [[ ${pending:-} == yes && $(stat -f '%d:%i' "$candidate" 2>/dev/null) != "$incoming" ]]; then
        [[ $(stat -f '%d:%i' "$app" 2>/dev/null) == "$incoming" ]] ||
            fail "Destination changed. Staging directory preserved at $stage"
        publish "$app" "$candidate" "$mode" || fail "Rollback failed. Staging directory preserved at $stage"
    fi
    rm -R "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

ditto .build/Silvergrain.app "$candidate"
verify "$candidate" || fail "Staged app failed signature or bundle validation."
"$candidate/Contents/MacOS/Silvergrain" --check-workspace
incoming=$(stat -f '%d:%i' "$candidate")
pending=yes
publish "$candidate" "$app" "$mode"
if [[ $mode == swap ]]; then
    if [[ $(stat -f '%d:%i' "$candidate") != "$previous" ]] || ! verify "$candidate"; then
        fail "Destination changed while building, restoring it."
    fi
fi
verify "$app" || fail "Installed app failed verification, rolling back."
pending=no
echo "Installed $app"
