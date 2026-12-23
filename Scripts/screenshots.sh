#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/.build/sample-landscapes"
mkdir -p "$cache"
samples=()
while IFS=$'\t' read -r digest url name; do
    file="$cache/$name"
    if [[ ! -f "$file" ]]; then
        curl --fail --location --retry 3 --silent --show-error --user-agent 'Silvergrain/1.0 (https://github.com/paulbalaji/silvergrain)' \
            "$url" -o "$file.part"
        mv "$file.part" "$file"
    fi
    printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c -
    samples+=("$file")
done < Scripts/samples.tsv
exec Scripts/zig.sh screenshots -- "$PWD/website/screenshots" "${samples[@]}"
