#!/bin/sh
# utils/publish-site.sh: verify a release directory and print or check
# erssi.shellter.me checksums & version strings against SHA256SUMS.
# Usage:
#   utils/publish-site.sh <TAG> <RELEASE_DIR> <PAGES_DIR>
set -eu

if [ $# -ne 3 ]; then
    echo "usage: $0 <TAG> <RELEASE_DIR> <PAGES_DIR>" >&2
    exit 2
fi

TAG=$1
VER=${TAG#shellter-v}
REL_DIR=$2
PAGES_DIR=$3

[ -f "$REL_DIR/SHA256SUMS" ] || { echo "missing $REL_DIR/SHA256SUMS" >&2; exit 1; }
[ -f "$PAGES_DIR/index.html" ] || { echo "missing $PAGES_DIR/index.html" >&2; exit 1; }
[ -f "$PAGES_DIR/pl/index.html" ] || { echo "missing $PAGES_DIR/pl/index.html" >&2; exit 1; }

fail=0
for page in index.html pl/index.html start/index.html pl/start/index.html; do
    if [ -f "$PAGES_DIR/$page" ]; then
        if ! grep -q "$VER" "$PAGES_DIR/$page"; then
            printf 'FAIL: %s does not mention %s\n' "$page" "$VER" >&2
            fail=1
        fi
    fi
done

while IFS= read -r line; do
    sum=${line%%  *}
    file=${line#*  }
    if [ -z "$sum" ] || [ -z "$file" ]; then
        continue
    fi
    for page in index.html pl/index.html; do
        if ! grep -q "$sum" "$PAGES_DIR/$page"; then
            printf 'FAIL: %s missing sha256 %s (%s)\n' "$page" "$sum" "$file" >&2
            fail=1
        fi
    done
done < "$REL_DIR/SHA256SUMS"

if [ "$fail" -ne 0 ]; then
    exit 1
fi
printf 'publish-site: %s matches %s across EN/PL/start pages\n' "$PAGES_DIR" "$TAG"
