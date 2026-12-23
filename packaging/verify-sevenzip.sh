#!/bin/bash
# Offline release check: use only bundled tools with Finder's reduced PATH.
set -euo pipefail
APP="$(cd "$1" && pwd)"
CLI="$APP/Contents/Resources/orzip"
TOOL="$APP/Contents/Resources/7zz"
FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/orzip-sevenzip.XXXXXX")"
trap 'rm -rf "$FIXTURE"' EXIT
printf 'Orzip bundled 7-Zip verification\n' > "$FIXTURE/payload.txt"
"$TOOL" a -t7z "$FIXTURE/plain.7z" "$FIXTURE/payload.txt" >/dev/null
"$TOOL" a -t7z -psecret -mhe=on "$FIXTURE/encrypted.7z" "$FIXTURE/payload.txt" >/dev/null
"$TOOL" a -txz "$FIXTURE/payload.txt.xz" "$FIXTURE/payload.txt" >/dev/null
for ARCHIVE in plain.7z encrypted.7z payload.txt.xz; do
    env -i PATH=/usr/bin:/bin "$CLI" list "$FIXTURE/$ARCHIVE" --password secret > "$FIXTURE/list.txt"
    env -i PATH=/usr/bin:/bin "$CLI" extract "$FIXTURE/$ARCHIVE" -o "$FIXTURE/out-$ARCHIVE" --password secret >/dev/null
    cmp "$FIXTURE/payload.txt" "$FIXTURE/out-$ARCHIVE/payload.txt"
done
if [[ -n "${2:-}" ]]; then
    env -i PATH=/usr/bin:/bin "$CLI" list "$2" > "$FIXTURE/rar-list.txt"
    env -i PATH=/usr/bin:/bin "$CLI" extract "$2" -o "$FIXTURE/rar-output" >/dev/null
    [[ -f "$FIXTURE/rar-output/test.txt" ]]
    printf 'RAR list/extract OK\n'
fi
codesign --verify --strict "$TOOL"
printf 'Bundled 7-Zip: plain/encrypted 7z and XZ round trips OK with clean environment\n'
