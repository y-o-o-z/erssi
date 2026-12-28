# ── versions and signatures ──────────────────────────────────────────
# "2026.10.0" vs "1.3.10", "1.3.10" vs "1.3.9": 0 when $1 is newer than $2
newer() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        n = split(a, x, "."); m = split(b, y, ".")
        for (i = 1; i <= (n > m ? n : m); i++) {
            if ((x[i] + 0) > (y[i] + 0)) exit 0
            if ((x[i] + 0) < (y[i] + 0)) exit 1
        }
        exit 1 }'
}
# signatures can be checked here: git 2.34+ and ssh-keygen
can_verify() {
    gv=$(git --version | sed -n 's/^git version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
    # shellcheck disable=SC2086 # "2 47" -> $1 $2
    set -- $gv
    [ -n "${2:-}" ] && { [ "$1" -gt 2 ] || { [ "$1" -eq 2 ] && [ "$2" -ge 34 ]; }; } && have ssh-keygen
}
# FETCH_HEAD in repository $1 is the annotated tag $2 with an SSH signature
# by RELEASE_SIGNER. FETCH_HEAD is read once: the tag object checked is the
# one built (TAG_OBJ). gpg and gpgsm are disabled - git picks the verifier
# from the signature, and an OpenPGP signature by any key in the user's
# keyring would otherwise pass.
signed_tag() {
    TAG_OBJ=$(git -C "$1" rev-parse --verify -q FETCH_HEAD) || return 1
    [ "$(git -C "$1" cat-file -t "$TAG_OBJ" 2>/dev/null)" = tag ] || return 1
    [ "$(git -C "$1" cat-file tag "$TAG_OBJ" | sed -n '1,/^$/s/^tag //p')" = "$2" ] || return 1
    # in the repository, not in $TMPDIR: a check stopped by a signal
    # leaves nothing behind once its temporary repository is removed
    signers="$(git -C "$1" rev-parse --absolute-git-dir)/erssi-allowed-signers" || return 1
    printf '%s\n' "$RELEASE_SIGNER" > "$signers" || return 1
    if git -C "$1" -c gpg.format=ssh -c gpg.ssh.allowedSignersFile="$signers" \
            -c gpg.program=false -c gpg.openpgp.program=false -c gpg.x509.program=false -c gpg.ssh.program=ssh-keygen \
            verify-tag --raw "$TAG_OBJ" 2>&1 |
            grep -qxF "Good \"git\" signature for ${RELEASE_SIGNER%% *} with ED25519 key $RELEASE_FINGERPRINT"; then
        rm -f "$signers"; return 0
    fi
    rm -f "$signers"; return 1
}
# --check needs the tag object and its commit, not the files: a filter
# (tree:0) leaves the trees and files out - a whole check (the tag list
# and one such fetch) is about 6 KB from GitHub instead of 3 MB; a
# server without filters sends everything, as without it.
# The tag and the commit are checked as in a full fetch. A filter needs a
# named remote marked as the promisor of the repository (the temporary
# one of --check): git refuses one for a plain path.
fetch_ref() {   # repository-dir ref
    if [ "${CHECK:-0}" = 1 ]; then
        git -C "$1" config core.repositoryformatversion 1 &&
            git -C "$1" config extensions.partialClone erssi &&
            git -C "$1" config remote.erssi.url "$REPO" &&
            git -C "$1" config remote.erssi.promisor true &&
            git -C "$1" config remote.erssi.partialclonefilter tree:0 || return
        git -C "$1" -c advice.detachedHead=false fetch -q --no-tags --depth 1 --filter=tree:0 erssi "$2" >> "${LOG:-/dev/null}" 2>&1
        return
    fi
    git -C "$1" -c advice.detachedHead=false fetch -q --depth 1 -- "$REPO" "$2" >> "${LOG:-/dev/null}" 2>&1
}
# What a release brings, from the message of its tag object $2 (verified,
# in the repository $1): the paragraph after the title line, up to the SSH
# signature, its words on at most 3 lines of at most 200 bytes (a longer
# text cut with "..."; a cut never splits a UTF-8 character), NUL bytes
# removed and other control characters as spaces. Nothing when the message
# has no such paragraph (the tags before 2026.10.9).
tag_summary() {
    git -C "$1" cat-file tag "$2" 2>/dev/null | LC_ALL=C tr -d '\000' |
        LC_ALL=C tr '\001-\011\013-\037\177' ' ' | LC_ALL=C awk '
        # an awk that counts bytes: the UTF-8 lead and continuation bytes
        BEGIN {
            bytes = length("\303\251") == 2
            for (i = 128; bytes && i < 256; i++) { c = sprintf("%c", i); if (i < 192) cont = cont c; else lead[c] = i < 224 ? 2 : i < 240 ? 3 : 4 }
        }
        # the first n bytes of s, without the start of a UTF-8 character
        # that does not fit whole (an awk that counts characters never
        # splits one)
        function cut(s, n,   t, k, b) {
            if (length(s) <= n) return s
            t = substr(s, 1, n)
            if (!bytes) return t
            for (k = 0; k < 3 && k < length(t) && index(cont, substr(t, length(t) - k, 1)); k++) ;
            b = substr(t, length(t) - k, 1)
            if ((b in lead) && k + 1 < lead[b]) t = substr(t, 1, length(t) - k - 1)
            return t
        }
        !body { if ($0 == "") body = 1; next }
        /^-----BEGIN SSH SIGNATURE-----/ { exit }
        !title { if (NF) title = 1; next }
        NF == 0 { if (n) exit; next }
        { for (i = 1; i <= NF; i++) w[++n] = $i }
        END {
            line = ""; lines = 0
            for (i = 1; i <= n && lines < 3; i++) {
                x = cut(w[i], 200)
                if (line == "") { line = x; continue }
                if (length(line) + 1 + length(x) <= 200) { line = line " " x; continue }
                if (lines == 2) break
                print line; lines++; line = x
            }
            if (line == "") exit
            if (i <= n) line = cut(line, 197) "..."
            print line
        }'
}
# the newest shellter-vX.Y.Z on $REPO newer than $2 with a valid signature,
# checked in the repository $1; unsigned ones are named and skipped. Prints
# the tag; none newer than $2: prints nothing (an up to date install). With
# the commit $3 that release $2 was installed from, the tag of $2 is checked
# too: release tags never move (a release made again is a new version), so
# one that now points to another commit - moved by mistake, or an older tag
# object served by a mirror to roll the install back - is reported and
# never installed. Codes: 1 no signed release, 2 $REPO cannot be reached,
# 3 a release cannot be downloaded (its name printed) - a failed download
# is not an unsigned release, and must not end as "up to date"; 4 nothing
# newer, but the tag of $2 points to another commit than $3 (said, the
# tag printed).
newest_signed() {
    refs=$(git ls-remote --tags --refs -- "$REPO" 'shellter-v*' 2>>"${LOG:-/dev/null}") || return 2
    tags=$(printf '%s\n' "$refs" |
        sed -n 's|.*refs/tags/\(shellter-v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$|\1|p' |
        sed 's/^shellter-v//' | sort -t. -k1,1nr -k2,2nr -k3,3nr)
    [ -n "$tags" ] || return 1
    tries=0
    for v in $tags; do
        if ! newer "$v" "$2"; then
            # older, or the installed release without a known commit
            newer "$2" "$v" || [ -z "${3:-}" ] && return 0
            fetch_ref "$1" "shellter-v$v" || { echo "shellter-v$v"; return 3; }
            if signed_tag "$1" "shellter-v$v"; then
                [ "$(git -C "$1" rev-parse "$TAG_OBJ^{commit}")" = "$3" ] && return 0
                warn "the release tag shellter-v$v now points to a different commit than the installed one - not updating; report it" >&2
                echo "shellter-v$v"; return 4
            fi
            warn "shellter-v$v is not signed by the erssi Shellter release key - skipped" >&2
            return 0
        fi
        fetch_ref "$1" "shellter-v$v" || { echo "shellter-v$v"; return 3; }
        if signed_tag "$1" "shellter-v$v"; then
            echo "shellter-v$v $TAG_OBJ"; return 0
        fi
        warn "shellter-v$v is not signed by the erssi Shellter release key - skipped" >&2
        tries=$((tries + 1))
        [ "$tries" -lt 5 ] || { warn "five unsigned newer tags - giving up (report it)" >&2; return 1; }
    done
    return 1
}
# ~/.local/bin/erssi -> $PREFIX/bin/erssi only for an install of the user's
# own in the home: never as root, never for a prefix outside the home, and
# never when ~/.local/bin is $PREFIX/bin (the link would replace the
# installed binary). Paths compared as resolved (pwd -P).
bin_link_wanted() {
    [ "$ROOT" = 0 ] || return 1
    p=$(cd "$PREFIX" 2>/dev/null && pwd -P) || return 1
    h=$(cd "$HOME" 2>/dev/null && pwd -P) || return 1
    case "$p" in "$h"/*) ;; *) return 1 ;; esac
    pb=$(cd "$PREFIX/bin" 2>/dev/null && pwd -P) || return 1
    lb=$(cd "$HOME/.local/bin" 2>/dev/null && pwd -P) || lb=""
    [ "$pb" != "$lb" ]
}
# The source directory, its venv and every directory above them must be
# the user's own: whoever can make, change or rename them runs code as this
# user (the venv's meson and ninja, the build files of the checkout), and
# --src is kept for every erssi --update.
# shellcheck disable=SC2012 # find -printf is not POSIX; ls -n is
mode_gid() { ls -ldn "$1" 2>/dev/null | awk '{print $1, $4}'; }
# group write by group $2 (mode $1) is the user's alone: the user's private
# group (the user's gid, named like the user, no other members) and no ACL
private_group() {
    case "$1" in *+) return 1 ;; esac
    [ "$2" = "$(id -g)" ] || return 1
    [ "$(id -gn)" = "$(id -un)" ] || return 1
    have getent || return 1
    members=$(getent group "$(id -gn)" | cut -d: -f4)
    [ -z "$members" ] || [ "$members" = "$(id -un)" ]
}
# an ACL ("+") outside Linux: FreeBSD and macOS (NFSv4/ZFS ACLs) can grant
# write without the mode bits showing it; on Linux the group bits are the
# ACL mask
untrusted_acl() {   # mode
    case "$1" in *+) [ "$(uname -s)" != Linux ] ;; *) return 1 ;; esac
}
# 0 when another user can write to $1
others_can_write() {
    pg=$(mode_gid "$1")
    [ -n "$pg" ] || return 0
    if untrusted_acl "${pg%% *}"; then return 0; fi
    case "${pg%% *}" in
        ????????w*) return 0 ;;
        ?????w*) if private_group "${pg%% *}" "${pg#* }"; then return 1; fi; return 0 ;;
    esac
    return 1
}
safe_dir() {   # dir - when it exists: the user's, and only the user can write to it
    mapped_self
    [ -e "$1" ] || [ -L "$1" ] || return 0
    [ ! -L "$1" ] || die "$1 is a symbolic link - use a directory of your own: ${CHK_OPT:---src} DIR"
    o=$(owner "$1")
    [ "$o" = "$(id -u)" ] || die "$1 belongs to another user (uid ${o:-unknown}) - use a directory of your own: ${CHK_OPT:---src} DIR"
    if others_can_write "$1"; then
        die "$1 can be changed by other users - use a directory of your own (${CHK_OPT:---src} DIR) or take their write access away"
    fi
}
# In a user namespace (a rootless container, bwrap, unshare) the files of
# every user it does not map, root's among them, show as the kernel's
# overflow uid (65534). SHELLTER_INSTALL_TRUST_OVERFLOW_UID=1 counts that
# uid as root's above the parent of --src - so the directories there of
# every unmapped user, not only root's, and of a user the namespace maps to
# that same uid (rootless podman maps its "nobody" to 65534); never for the
# parent, the source directory or its venv. Outside a user namespace, and
# without /proc (FreeBSD), it does nothing. SHELLTER_PROC (test-only, like
# SHELLTER_OS_RELEASE and SHELLTER_BASE_OPENSSL): a stand-in /proc.
in_userns() {   # 0 when /proc/self/uid_map is not the initial (identity) map
    um="${SHELLTER_PROC:-/proc}/self/uid_map"
    [ -r "$um" ] || return 1
    [ "$(awk '{$1 = $1; print}' "$um" 2>/dev/null)" != "0 0 4294967295" ]
}
overflow_uid() {   # the overflow uid inside a user namespace, else nothing
    in_userns || return 0
    ov=$(cat "${SHELLTER_PROC:-/proc}/sys/kernel/overflowuid" 2>/dev/null) || return 0
    case "$ov" in ''|*[!0-9]*|0) return 0 ;; esac
    printf '%s\n' "$ov"
}
# A namespace that does not map the user: id -u is the overflow uid as well,
# so every unmapped user's directory would pass as the user's own - refused
mapped_self() {
    ov=$(overflow_uid)
    [ -z "$ov" ] || [ "$(id -u)" != "$ov" ] ||
        die "your uid is not mapped in this user namespace (id -u is the overflow uid $ov, which the files of every unmapped user show as, so no directory can be told to be yours) - run the installer where your uid is mapped (e.g. unshare --map-current-user, podman --userns=keep-id)"
}
# $1, the resolved parent of the source directory, and every directory above
# it: the user's or root's, and nobody else can write to the parent; above
# it only a sticky directory of root's (/tmp) may be open to others
# (ssh StrictModes). Above the parent, the overflow uid counts as root's
# with SHELLTER_INSTALL_TRUST_OVERFLOW_UID=1 (see in_userns).
safe_path() {
    d=$1
    hint="choose a ${CHK_OPT:---src} under a directory only you can write"
    # as root: the directory is root's, but a group (Debian's staff on a
    # 2775 /usr/local) or everyone may write to it, and could change what
    # root runs
    [ "${ROOT:-0}" != 1 ] ||
        hint="choose a ${CHK_OPT:---src} under a directory only root can write, or take the others' write access away (Debian: /usr/local is group-writable for staff while /etc/staff-group-for-usr-local exists)"
    mapped_self
    ovf=$(overflow_uid)
    trust=""
    [ "${SHELLTER_INSTALL_TRUST_OVERFLOW_UID:-}" != 1 ] || trust=$ovf
    while :; do
        o=$(owner "$d")
        r=$o        # the owner as the rules below see it
        [ -z "$trust" ] || [ "$d" = "$1" ] || [ "$o" != "$trust" ] || r=0
        if [ "$o" != "$(id -u)" ] && [ "$r" != 0 ]; then
            if [ -n "$ovf" ] && [ "$o" = "$ovf" ]; then
                # a user namespace: root's directories show as this uid
                if [ "$d" = "$1" ]; then
                    die "$d belongs to another user (uid $o) - $hint (in this user namespace uid $o is every user outside it, root included; SHELLTER_INSTALL_TRUST_OVERFLOW_UID does not cover the parent of ${CHK_OPT:---src})"
                fi
                die "$d belongs to another user (uid $o) - $hint, or, as uid $o is every user outside this user namespace (root included), set SHELLTER_INSTALL_TRUST_OVERFLOW_UID=1 to count it as root's above the parent of ${CHK_OPT:---src}"
            fi
            die "$d belongs to another user (uid ${o:-unknown}) - $hint"
        fi
        if others_can_write "$d"; then
            # above the parent: a sticky directory of root's without an
            # untrusted ACL (/tmp) is fine
            pg=$(mode_gid "$d")
            m=${pg%% *}
            if [ "$d" = "$1" ] || [ "$r" != 0 ] || untrusted_acl "$m"; then
                die "$d is writable by other users - $hint"
            fi
            case "$m" in
                ?????????[tT]*) ;;
                *) die "$d is writable by other users - $hint" ;;
            esac
        fi
        [ "$d" != / ] || break
        d=$(dirname -- "$d")
    done
}
conf_get() {   # key -> value from shellter-install.conf (never run as shell)
    [ -f "$CONF" ] && sed -n "s/^$1=//p" "$CONF" | tail -n 1
    return 0
}
# The prefix holds the erssi the user runs and the installer that erssi
# --update runs, so whoever can change it runs code as this user, as with
# the source directory: the prefix must be the user's and only the user's
# to write (safe_dir), and its parent and every directory above it the
# user's or root's (safe_path). A prefix that does not exist yet: the
# nearest directory above it that does is checked as its parent.
safe_prefix() {
    CHK_OPT=--prefix
    sp=$PREFIX
    if [ -e "$sp" ] || [ -L "$sp" ]; then
        sp=$(cd -P -- "$sp" 2>/dev/null && pwd -P) || die "$PREFIX is not a directory - use --prefix DIR"
        safe_dir "$sp"
        sp=$(dirname -- "$sp")
    else
        while [ ! -e "$sp" ] && [ ! -L "$sp" ]; do sp=$(dirname -- "$sp"); done
        sp=$(cd -P -- "$sp" 2>/dev/null && pwd -P) || die "cannot open $sp"
    fi
    safe_path "$sp"
    CHK_OPT=--src
}

