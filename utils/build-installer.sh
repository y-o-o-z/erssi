#!/bin/sh
# Assemble shellter-install.sh from utils/installer/[0-9][0-9]-*.sh.
# Usage:
#   utils/build-installer.sh          # rebuild shellter-install.sh
#   utils/build-installer.sh --check  # verify shellter-install.sh matches modules
set -eu

mode=build
case "${1:-}" in
    "") ;;
    --check) mode=check ;;
    *)
        echo "usage: $0 [--check]" >&2
        exit 2
        ;;
esac

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
PARTS_DIR="$ROOT/utils/installer"
OUT="$ROOT/shellter-install.sh"

set -- "$PARTS_DIR"/[0-9][0-9]-*.sh
if [ ! -f "$1" ]; then
    echo "build-installer.sh: no module files in $PARTS_DIR" >&2
    exit 1
fi

if [ "$mode" = check ]; then
    if [ ! -f "$OUT" ]; then
        echo "build-installer.sh: $OUT is missing; run utils/build-installer.sh" >&2
        exit 1
    fi
    if ! cat "$@" | cmp -s - "$OUT"; then
        echo "build-installer.sh: $OUT is out of sync with utils/installer/*.sh; run utils/build-installer.sh" >&2
        exit 1
    fi
    exit 0
fi

tmp="$OUT.tmp.$$"
trap 'rm -f "$tmp"' EXIT
cat "$@" > "$tmp"
chmod 755 "$tmp"
mv -f "$tmp" "$OUT"
trap - EXIT
printf 'assembled %s from %d modules\n' "$OUT" "$#"
