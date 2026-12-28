# ── binary packages ──────────────────────────────────────────────────
# A release can carry ready-made packages, one per platform:
# erssi-<version>-<platform>.tar.xz with one top directory holding the
# install tree and a MANIFEST, listed in SHA256SUMS, which the release key
# signs (SHA256SUMS.sig, namespace erssi-release). The installer unpacks one
# into <prefix>/releases/<version> and switches the link <prefix>/current to
# it; <prefix>/previous is the release --rollback returns to.

# the platform of the packages, <os><major>-<arch> (debian13-amd64,
# freebsd14-amd64); 1 when it cannot be told
platform_id() {
    case "$(uname -m 2>/dev/null)" in
        x86_64|amd64) arch=amd64 ;;
        aarch64|arm64) arch=arm64 ;;
        *) return 1 ;;
    esac
    case "$(uname -s 2>/dev/null)" in
        Linux)
            f=${SHELLTER_OS_RELEASE:-/etc/os-release}
            [ -r "$f" ] || return 1
            os=$(sed -n 's/^ID=//p' "$f" | tr -d "\"'" | tail -n 1)
            major=$(sed -n 's/^VERSION_ID=//p' "$f" | tr -d "\"'" | tail -n 1) ;;
        FreeBSD)
            os=freebsd
            major=$(freebsd-version -u 2>/dev/null) ;;
        *) return 1 ;;
    esac
    major=${major%%[!0-9]*}
    case "$os" in ''|*[!a-z0-9]*) return 1 ;; esac
    [ -n "$major" ] || return 1
    printf '%s%s-%s\n' "$os" "$major" "$arch"
}
perl_version() {   # 5.40.1 for the perl in PATH, nothing without one
    pv=$(perl -e 'print $^V' 2>/dev/null) || return 0
    pv=${pv#v}
    case "$pv" in ''|*[!0-9.]*) return 0 ;; esac
    printf '%s\n' "$pv"
}
sha256_of() {   # file -> its sha256, in hex
    if have sha256sum; then sha256sum < "$1" | awk '{print $1}'
    elif have sha256; then sha256 -q < "$1"
    elif have shasum; then shasum -a 256 < "$1" | awk '{print $1}'
    fi
}
# tar -J needs xz, except bsdtar (FreeBSD), which has it built in
can_unxz() { have xz || tar --version 2>/dev/null | grep -q bsdtar; }
# asset $1 of the release $2 into the file $3, from BINARY_BASE: an https
# (or a given http) URL, a file:// URL or a directory
download() {
    case "$BINARY_BASE" in
        http://*|https://*)
            p='=https'
            case "$BINARY_BASE" in http://*) p='=http,https' ;; esac
            if have curl; then
                run_logged curl -fsSL --proto "$p" --proto-redir "$p" --connect-timeout 15 --max-time 300 --retry 2 --retry-delay 2 -o "$3" "$BINARY_BASE/$2/$1"
            elif have fetch; then
                run_logged fetch -T 30 -q -o "$3" "$BINARY_BASE/$2/$1"
            else
                if [ "$p" = '=https' ]; then
                    run_logged wget --https-only --timeout=30 --tries=3 -qO "$3" "$BINARY_BASE/$2/$1"
                else
                    run_logged wget --timeout=30 --tries=3 -qO "$3" "$BINARY_BASE/$2/$1"
                fi
            fi ;;
        file://*) run_logged cp "${BINARY_BASE#file://}/$2/$1" "$3" ;;
        *) run_logged cp "$BINARY_BASE/$2/$1" "$3" ;;
    esac
}
# ssh-keygen here can check SSH signatures: it verifies PROBE_SIG (an old
# one, before OpenSSH 8.1, has no -Y and cannot)
can_check_sig() {
    have ssh-keygen || return 1
    pd=$(mktemp -d) || return 1
    printf 'probe namespaces="erssi-probe" %s\n' "$PROBE_KEY" > "$pd/signers"
    printf '%s\n' "$PROBE_SIG" > "$pd/sig"
    pr=0
    printf 'erssi ssh-keygen -Y probe\n' |
        ssh-keygen -Y verify -f "$pd/signers" -I probe -n erssi-probe -s "$pd/sig" > /dev/null 2>&1 || pr=1
    rm -rf "$pd"
    return "$pr"
}
# SHA256SUMS in the directory $1 carries a valid SSH signature
# (SHA256SUMS.sig) by the release key for erssi releases: RELEASE_SIGNER
# with the namespace erssi-release instead of git's, and the fingerprint
# RELEASE_FINGERPRINT
verify_sums() {
    signer=$(printf '%s\n' "$RELEASE_SIGNER" | sed 's/^\([^ ]*\) namespaces="git" /\1 namespaces="erssi-release" /')
    case "$signer" in *' namespaces="erssi-release" '*) ;; *) return 1 ;; esac
    printf '%s\n' "$signer" > "$1/allowed_signers" || return 1
    out=$(ssh-keygen -Y verify -f "$1/allowed_signers" -I "${RELEASE_SIGNER%% *}" -n erssi-release \
            -s "$1/SHA256SUMS.sig" < "$1/SHA256SUMS" 2>&1) || { printf '%s\n' "$out" >> "$LOG"; return 1; }
    printf '%s\n' "$out" >> "$LOG"
    printf '%s\n' "$out" | grep -qxF "Good \"erssi-release\" signature for ${RELEASE_SIGNER%% *} with ED25519 key $RELEASE_FINGERPRINT"
}
# the sha256 that SHA256SUMS ($1) gives for the file $2, if it names it once
sum_of() {
    awk -v n="$2" 'NF == 2 && ($2 == n || $2 == "*" n) && length($1) == 64 && $1 !~ /[^0-9a-f]/ { c++; s = $1 }
        END { if (c == 1) print s }' "$1"
}
# the value of key $2 in MANIFEST $1 (key=value lines, never run as shell);
# 1 unless the key is there exactly once
mf() {
    awk -v k="$2" 'index($0, k "=") == 1 { c++; v = substr($0, length(k) + 2) }
        END { if (c != 1) exit 1; print v }' "$1"
}
# the shared libraries that the programs and modules of the tree $1 need
# and this system lacks (ldd; nothing without ldd - starting the packaged
# erssi then shows it)
missing_libs() {
    have ldd || return 0
    { printf '%s\n' "$1/bin/erssi"; find "$1/lib" -type f -name '*.so*' 2>/dev/null; } |
        while IFS= read -r f; do ldd "$f" 2>/dev/null; done |
        awk '/not found/ { print $1 }' | sort -u | tr '\n' ' ' | sed 's/ $//'
}
lib_package() {   # platform soname -> the package that has it, if known
    # Debian 13 and Ubuntu 24.04 renamed the libraries of the 64-bit
    # time_t transition (libssl3t64); Debian 12 has the old names, and
    # Debian kept libperl5.40 while Ubuntu has libperl5.38t64
    case "$1" in
        debian12-*) t="" pt="" ;;
        debian*) t=t64 pt="" ;;
        ubuntu*) t=t64 pt=t64 ;;
        *) t="" pt="" ;;
    esac
    case "$1:$2" in
        debian*:libglib-2.0.so.*|debian*:libgio-2.0.so.*|debian*:libgmodule-2.0.so.*|debian*:libgobject-2.0.so.*|\
        ubuntu*:libglib-2.0.so.*|ubuntu*:libgio-2.0.so.*|ubuntu*:libgmodule-2.0.so.*|ubuntu*:libgobject-2.0.so.*)
            echo "libglib2.0-0$t" ;;
        debian*:libssl.so.3|debian*:libcrypto.so.3|ubuntu*:libssl.so.3|ubuntu*:libcrypto.so.3) echo "libssl3$t" ;;
        debian*:libperl.so.*|ubuntu*:libperl.so.*) echo "libperl${2#libperl.so.}$pt" ;;
        debian*:libncursesw.so.6|ubuntu*:libncursesw.so.6) echo libncursesw6 ;;
        debian*:libtinfo.so.6|ubuntu*:libtinfo.so.6) echo libtinfo6 ;;
        debian*:libotr.so.5|ubuntu*:libotr.so.5) echo "libotr5$t" ;;
        debian*:libgcrypt.so.20|ubuntu*:libgcrypt.so.20) echo libgcrypt20 ;;
        debian*:libgpg-error.so.0|ubuntu*:libgpg-error.so.0) echo libgpg-error0 ;;
        debian*:libcurl.so.4|ubuntu*:libcurl.so.4) echo "libcurl4$t" ;;
        debian*:libchafa.so.0|ubuntu*:libchafa.so.0) echo "libchafa0$t" ;;
        debian*:libutf8proc.so.*|ubuntu*:libutf8proc.so.*) echo "libutf8proc${2#libutf8proc.so.}" ;;
        debian*:libsodium.so.23|ubuntu*:libsodium.so.23) echo libsodium23 ;;
        debian*:libz.so.1|ubuntu*:libz.so.1) echo zlib1g ;;
        freebsd*:libglib-2.0.so.*|freebsd*:libgio-2.0.so.*|freebsd*:libgmodule-2.0.so.*|freebsd*:libgobject-2.0.so.*)
            echo glib ;;
        freebsd*:libintl.so.*) echo gettext-runtime ;;
        freebsd*:libiconv.so.*) echo libiconv ;;
        freebsd*:libpcre2-8.so.*) echo pcre2 ;;
        freebsd*:libperl.so.*) echo perl5 ;;
        freebsd*:libotr.so.*) echo libotr ;;
        freebsd*:libgcrypt.so.*) echo libgcrypt ;;
        freebsd*:libgpg-error.so.*) echo libgpg-error ;;
        freebsd*:libcurl.so.*) echo curl ;;
        freebsd*:libchafa.so.*) echo chafa ;;
        freebsd*:libutf8proc.so.*) echo utf8proc ;;
        freebsd*:libsodium.so.*) echo libsodium ;;
    esac
}
# what installs the libraries $2... on platform $1: the command, as root
# the package manager's own, else what to ask the administrator for
lib_hint() {
    pl=$1; shift
    pk="" unknown=""
    for l in "$@"; do
        p=$(lib_package "$pl" "$l")
        if [ -n "$p" ]; then pk="$pk $p"; else unknown="$unknown $l"; fi
    done
    pk=$(printf '%s\n' "$pk" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/ $//')
    if [ -n "$pk" ]; then
        # shellcheck disable=SC2086 # package list
        if [ "$ROOT" = 1 ] && [ -n "$PM" ]; then pm_install_cmd $pk; else pm_hint $pk; fi
    fi
    [ -z "$unknown" ] || echo "the package that has${unknown} (no package known here)"
}
# the release the link $PREFIX/$1 (current, previous) points to:
# releases/<version> -> <version>; nothing when it is not such a link
link_release() {
    [ -L "$PREFIX/$1" ] || return 0
    l=$(readlink "$PREFIX/$1") || return 0
    case "$l" in releases/*) l=${l#releases/} ;; *) return 0 ;; esac
    case "$l" in ''|*[!0-9.]*) return 0 ;; esac
    printf '%s\n' "$l"
}
# the link $1 -> $2, replaced in one step: a new link renamed over the old
# one (rename(2) replaces a link itself; mv would move the new link into
# the directory the old one points to). perl is there: erssi needs it.
switch_link() {
    t="$1.new$$"
    rm -f "$t" && ln -s "$2" "$t" &&
        perl -e 'rename($ARGV[0], $ARGV[1]) or die "rename $ARGV[1]: $!\n"' "$t" "$1" 2>> "$LOG" && return 0
    rm -f "$t"
    return 1
}
# releases beyond KEEP (at least 1) old ones go, newest kept first; the one in use
# always stays, and the one --rollback returns to counts first
prune_releases() {
    RELS="$PREFIX/releases"
    # what a prune stopped half-way left (renamed, so never reused)
    for s in "$RELS"/.pruning-*; do
        [ ! -e "$s" ] || rm -rf "$s"
    done
    cur=$(link_release current) prev=$(link_release previous) kept=0
    [ -z "$prev" ] || [ "$prev" = "$cur" ] || kept=1
    for v in $(for d in "$RELS"/*; do
            d=${d##*/}
            case "$d" in [0-9]*) case "$d" in *[!0-9.]*) ;; *) echo "$d" ;; esac ;; esac
        done | sort -t. -k1,1nr -k2,2nr -k3,3nr); do
        if [ "$v" = "$cur" ] || [ "$v" = "$prev" ]; then continue; fi
        if [ "$kept" -lt "$KEEP" ]; then kept=$((kept + 1)); continue; fi
        # renamed out of the version names first: an rm -rf stopped
        # half-way must not leave a tree that a later install of that
        # version takes for the whole release (its MANIFEST still there)
        mv "${RELS:?}/$v" "$RELS/.pruning-$v" 2>/dev/null && rm -rf "$RELS/.pruning-$v"
    done
    # what an interrupted install left behind (the lock keeps out another)
    for s in "$RELS"/.stage.*; do
        [ "$s" = "${STAGE:-}" ] || rm -rf "$s"
    done
}

# ~/.local/bin/erssi -> $PREFIX/bin/erssi (bin_link_wanted); LINKED=1 when made
link_bin() {
    LINKED=0
    bin_link_wanted || return 0
    mkdir -p "$HOME/.local/bin"
    l="$HOME/.local/bin/erssi"
    # a link (ours from before, or to anywhere) is replaced; a file or a
    # directory of the user's own there is kept
    if [ -L "$l" ] || [ ! -e "$l" ]; then
        rm -f "$l"
        ln -s "$PREFIX/bin/erssi" "$l"
        LINKED=1
    else
        warn "$(tilde "$l") exists and is not a link - kept; this erssi is $(tilde "$PREFIX/bin/erssi")"
    fi
}
# The source build's cleanup on exit: a binary install's bin/erssi link,
# removed for the build's erssi, goes back when the install did not put an
# erssi there (it failed, or Ctrl-C stopped it), so the prefix keeps a
# working erssi and erssi --update; then the locks go.
src_cleanup() {
    if [ -n "${OLD_LINK:-}" ] && [ ! -e "$PREFIX/bin/erssi" ] && [ ! -L "$PREFIX/bin/erssi" ]; then
        ln -s "$OLD_LINK" "$PREFIX/bin/erssi" 2>/dev/null || true
    fi
    [ -z "${PREFIX_LOCKED:-}" ] || lock_drop "$PREFIX/.install.lock"
    [ -z "${SRC_LOCKED:-}" ] || lock_drop "$SRC.lock"
}
# The paths (relative to the prefix) on stdin added to FILES, the record
# of what this installer's installs put into the prefix, which --uninstall
# removes, and nothing else that shares the prefix
files_add() {
    if ! {
        echo "# written by shellter-install.sh - what its installs put here (--uninstall)"
        { [ ! -f "$FILES" ] || grep -v '^#' "$FILES"; cat; } | awk 'NF' | LC_ALL=C sort -u
    } > "$FILES.tmp" || ! mv "$FILES.tmp" "$FILES"; then
        rm -f "$FILES.tmp"
        warn "cannot write $(tilde "$FILES") - --uninstall will not know what this install put there"
    fi
}
# What a source install put into the prefix, from meson's install log: the
# files, and the directories it made (only those it made), also kept
# after a switch to a binary install
record_files() {
    ml="$SRC/Build/meson-logs/install-log.txt"
    if [ ! -f "$ml" ]; then
        warn "meson wrote no install log - --uninstall will not know what this install put into $(tilde "$PREFIX")"
        return 0
    fi
    awk -v p="$PREFIX/" 'index($0, p) == 1 { print substr($0, length(p) + 1) }' "$ml" | files_add
}
# mkdir -p of the directories $@ (relative to the prefix, names without
# spaces), noting in MADE every level of them that was not there yet:
# --uninstall removes only directories an install made
mkdir_made() {
    for md in "$@"; do
        mp=""
        for c in $(printf '%s\n' "$md" | tr '/' ' '); do
            mp=${mp:+$mp/}$c
            [ -e "$PREFIX/$mp" ] || [ -L "$PREFIX/$mp" ] || MADE="$MADE
$mp"
        done
        mkdir -p "$PREFIX/$md" || return 1
    done
}
# ~/.local/share/man/man1/erssi.1 -> the installed man page, beside the
# ~/.local/bin/erssi link (only when link_bin made that one): man finds
# pages in ../share/man of the directories in PATH, and the prefix's own
# share/man is in none of them. A binary install's page is reached through
# current, so the link stays right across updates and --rollback. A file
# of the user's there, or a link into somewhere else, is kept.
man_page() {   # METHOD -> the installed erssi.1 to link to, if there is one
    if [ "$1" = binary ]; then
        [ ! -f "$PREFIX/current/share/man/man1/erssi.1" ] || printf '%s\n' "$PREFIX/current/share/man/man1/erssi.1"
    else
        [ ! -f "$PREFIX/share/man/man1/erssi.1" ] || printf '%s\n' "$PREFIX/share/man/man1/erssi.1"
    fi
}
man_link_ours() {   # 0 when $1 is a link into this prefix
    [ -L "$1" ] || return 1
    case "$(readlink "$1")" in "$PREFIX"/*) return 0 ;; esac
    return 1
}
link_man() {   # METHOD
    [ "$LINKED" = 1 ] || return 0
    ml="$HOME/.local/share/man/man1/erssi.1"
    mt=$(man_page "$1")
    if [ -z "$mt" ]; then
        # this release has no page: a link of ours to an older one goes
        if man_link_ours "$ml"; then rm -f "$ml"; fi
        return 0
    fi
    if [ -L "$ml" ] && ! man_link_ours "$ml"; then
        warn "$(tilde "$ml") links elsewhere - kept; this erssi's manual is $(tilde "$mt")"
        return 0
    fi
    if [ -e "$ml" ] && [ ! -L "$ml" ]; then
        warn "$(tilde "$ml") exists and is not a link - kept; this erssi's manual is $(tilde "$mt")"
        return 0
    fi
    [ "$(readlink "$ml" 2>/dev/null)" = "$mt" ] && return 0
    if ! { mkdir -p "${ml%/*}" && switch_link "$ml" "$mt"; }; then
        warn "cannot link $(tilde "$ml") - man erssi will not find the manual"
    fi
}
# The irssi.1 that installs before erssi.1 put into share/man/man1 (in the
# record): gone once the release in use has erssi.1, so that man finds
# one manual, and out of the record. Only the file erssi put there: a
# regular file still inside the prefix - not a link, nor one reached
# through share/man linked to a shared man tree, where it is another
# program's irssi.1 - which stays, and only the record line goes.
drop_old_man() {   # METHOD
    [ -f "$FILES" ] && grep -qx 'share/man/man1/irssi.1' "$FILES" || return 0
    [ -n "$(man_page "$1")" ] || return 0
    om="$PREFIX/share/man/man1/irssi.1"
    RP=$(cd -P -- "$PREFIX" 2>/dev/null && pwd -P) || RP=""
    if [ -n "$RP" ] && [ -f "$om" ] && [ ! -L "$om" ] && in_prefix share/man/man1/irssi.1; then
        rm -f "$om"
    fi
    if ! { grep -vx 'share/man/man1/irssi.1' "$FILES" > "$FILES.tmp" && mv "$FILES.tmp" "$FILES"; }; then
        rm -f "$FILES.tmp"
    fi
}
write_conf() {   # METHOD (binary|source)
    {
        echo "# written by shellter-install.sh - the settings erssi --update uses"
        echo "METHOD=$1"
        echo "REF=$REF"
        echo "VERSION=$VERSION"
        echo "COMMIT=$HEAD_SHA"
        [ "$1" != binary ] || echo "PLATFORM=$PLATFORM"
        echo "SRC=$SRC"
        echo "REPO=$REPO"
        echo "TESTS=$RUN_TESTS"
        echo "CLEAN=$CLEAN"
        echo "USE=$USE_SAVED"
        echo "KEEP=$KEEP"
        [ -z "$BINARY_BASE_GIVEN" ] || echo "BINARY_BASE=$BINARY_BASE_GIVEN"
    } > "$CONF.tmp" && chmod 600 "$CONF.tmp" && mv "$CONF.tmp" "$CONF"
}
summary() {
    IN_PATH=1
    if [ "$LINKED" = 1 ]; then
        # shellcheck disable=SC2088 # shown, not run
        case ":$PATH:" in
            *":$HOME/.local/bin:"*) RUN=erssi ;;
            *) RUN="~/.local/bin/erssi"; IN_PATH=0 ;;
        esac
    else
        case ":$PATH:" in
            *":$PREFIX/bin:"*) RUN=erssi ;;
            *) RUN=$(tilde "$PREFIX/bin/erssi"); IN_PATH=0 ;;
        esac
    fi
    printf '\n'
    if [ -n "$INSTALLED" ] && [ "$INSTALLED" != "$VERSION" ]; then
        printf '  %s%sUpdated: %s %s %s%s  %s(%s)%s\n\n' "$B" "$G" "$INSTALLED" "$S_ARROW" "$VERSION" "$N" "$D" "$(elapsed $(($(now) - T_START)))" "$N"
        field "running" "in a running erssi, /upgrade loads $VERSION (TLS connections reconnect once)"
    else
        printf '  %s%serssi Shellter Edition %s is installed%s  %s(%s)%s\n\n' "$B" "$G" "$VERSION" "$N" "$D" "$(elapsed $(($(now) - T_START)))" "$N"
        field "start" "$RUN   (inside tmux, so it keeps running when you log out)"
        field "connect" "/connect IRCnet"
    fi
    field "update" "erssi --update"
    if [ "$IN_PATH" = 0 ] && [ "$LINKED" = 1 ]; then
        # shellcheck disable=SC2088 # shown, not run
        field "path" "~/.local/bin is not in PATH - add to ~/.profile: export PATH=\"\$HOME/.local/bin:\$PATH\""
    elif [ "$IN_PATH" = 0 ]; then
        field "path" "$(tilde "$PREFIX/bin") is not in PATH"
    fi
    field "log" "$(tilde "$LOG")"
    printf '\n'
}

# ── the binary path ──────────────────────────────────────────────────
# A release with a package for this platform is installed from it: no
# build tools, no build. binary_install returns when there is none, or this
# system cannot use it, and the source build runs instead (with --binary
# the installer stops there). A package whose signature, checksum or
# MANIFEST does not verify stops the installer with nothing changed.
bin_cleanup() {
    # an install stopped between moving a release of the same version aside
    # and moving the new one in (Ctrl-C, a failed rename): the old one goes
    # back, or previous would point to nothing and --rollback lose it
    if [ -n "${STAGE:-}" ] && [ -n "${ASIDE:-}" ] && [ -d "$STAGE/old" ] &&
            [ ! -e "$ASIDE" ] && [ ! -L "$ASIDE" ]; then
        mv "$STAGE/old" "$ASIDE" 2>/dev/null || true
    fi
    [ -z "${STAGE:-}" ] || rm -rf "$STAGE"
    [ -z "${BWORK:-}" ] || rm -rf "$BWORK"
    [ -z "${BLOCK:-}" ] || lock_drop "$BLOCK"
    [ -z "${BLOG:-}" ] || rm -f "$BLOG"
    STAGE="" BWORK="" BLOCK="" BLOG=""
}
# 0 when the packages at base $1 may have one for platform $2: the
# releases have packages for Debian, Ubuntu and FreeBSD only; a
# --binary-base of one's own may have any
may_have_package() {
    [ "$1" = "$BINARY_BASE_DEFAULT" ] || return 0
    case "$2" in debian*|ubuntu*|freebsd*) return 0 ;; esac
    return 1
}
# the package that has the tool $1 for the package manager $PM, if known
tool_pkg() {
    case "$PM:$1" in
        apt:ssh-keygen) echo openssh-client ;;
        dnf:ssh-keygen|zypper:ssh-keygen) echo openssh-clients ;;
        apk:ssh-keygen|pacman:ssh-keygen) echo openssh ;;
        pkg:*|*:) ;;
        apt:xz) echo xz-utils ;;
        *:xz) echo xz ;;
        *:sha256sum) echo coreutils ;;
        *:perl|*:curl) echo "$1" ;;
    esac
}
binary_fallback() {   # why
    bin_cleanup
    # the releases directory this run made, if it holds nothing
    [ "$DRY_RUN" = 1 ] || rmdir "$PREFIX/releases" 2>/dev/null || true
    trap - EXIT
    [ "$USE" != binary ] || die "no binary install (--binary): $1"
    if [ "$IN_STEP" = 1 ]; then skip_ "$1"; else warn "$1"; fi
    warn "building from source instead, in $(tilde "$SRC")"
    [ -z "${BIN_TOOL_PKG:-}" ] || warn "for the ready-made package instead: $(pm_hint "$BIN_TOOL_PKG"), then run this installer again"
    SRC_NAMED=1
    printf '\n'
    STEP=0 STEPS=6
}
binary_install() {
    # silently the source build: what has no packages (a branch or a
    # commit, a repository of one's own without --binary-base)
    case "$REF" in
        ''|shellter-v*) ;;
        *) [ "$USE" != binary ] || die "--binary installs releases only, not --ref $REF"; return 0 ;;
    esac
    if [ -z "$BINARY_BASE" ]; then
        [ "$USE" != binary ] || die "--binary: $REPO has no binary packages here - give --binary-base URL"
        return 0
    fi
    PLATFORM=$(platform_id) || PLATFORM=""
    PERL_V=$(perl_version)
    why="" BIN_TOOL=""
    if [ -z "$PLATFORM" ]; then why="no binary package: the platform cannot be told"
    elif [ -z "$PERL_V" ]; then why="no binary package without perl" BIN_TOOL=perl
    elif ! have ssh-keygen; then why="no ssh-keygen to check the signature of a binary package" BIN_TOOL=ssh-keygen
    elif ! can_check_sig; then why="this ssh-keygen cannot check SSH signatures (OpenSSH 8.1 or newer is needed) - no binary package"
    elif ! have sha256sum && ! have sha256 && ! have shasum; then why="no sha256sum to check a binary package" BIN_TOOL=sha256sum
    elif ! can_unxz; then why="no xz to unpack a binary package" BIN_TOOL=xz
    else
        case "$BINARY_BASE" in
            http*) have curl || have fetch || have wget || why="neither curl, fetch nor wget to download a binary package" BIN_TOOL=curl ;;
        esac
    fi
    # what would let this installer take the package of the release (if
    # there is one for the platform) instead of building it: one small
    # package, named with the build's own list when that stops for packages
    may_have_package "$BINARY_BASE" "$PLATFORM" || BIN_TOOL=""
    BIN_TOOL_PKG=$(tool_pkg "$BIN_TOOL")
    if [ -n "$why" ]; then binary_fallback "$why"; return 0; fi

    trap 'bin_cleanup' EXIT
    if [ "$DRY_RUN" = 1 ]; then
        BLOG=$(mktemp) || die "cannot create a temporary file"
        LOG=$BLOG
    else
        mkdir -p "$PREFIX" 2>/dev/null; [ -w "$PREFIX" ] || die "cannot write to $PREFIX"
        # one installer at a time on this prefix
        lock_take "$PREFIX/.install.lock" ||
            die "$(lock_busy "$PREFIX/.install.lock" "$PREFIX")"
        BLOCK="$PREFIX/.install.lock"
        mkdir -p "$STATE"
        LOG="$STATE/install.log"
        rm -f "$LOG"
        ( umask 077; : > "$LOG" )
    fi
    STEP=0 STEPS=5
    step "Checking the system"
    done_ "$PLATFORM $S_SEP perl $PERL_V"

    TAG_COMMIT=""
    if [ "$UPDATE" = 1 ]; then
        # the newest signed release tag newer than the installed one, as for
        # the source build; the package must then name its commit
        BWORK=$(mktemp -d) || die "cannot create a temporary directory"
        git init -q "$BWORK" || die "cannot create a temporary git repository"
        find_update "$BWORK"
        # the source build takes this tag object if it comes to that
        FOUND_UPDATE=1
        TAG_COMMIT=$(git -C "$BWORK" rev-parse "$TAG_OBJ^{commit}") || die "cannot read $REF"
    else
        step "Choosing the release"
        [ -n "$REF" ] || REF=$(printf '%s\n' "$RELEASES" | awk 'NF >= 2 {r = $1} END {print r}')
        [ -n "$REF" ] || die "no release recorded in this installer - use --ref"
        done_ "$REF"
    fi
    V=${REF#shellter-v}
    case "$V" in
        [0-9]*.[0-9]*.[0-9]*) case "$V" in *[!0-9.]*|*..*|*.) die "not a release name: $REF" ;; esac ;;
        *) die "not a release name: $REF" ;;
    esac
    PIN=$(printf '%s\n' "$RELEASES" | awk -v r="$REF" '$1 == r {print $2}')
    if [ -n "$PIN" ] && [ -n "$TAG_COMMIT" ] && [ "$TAG_COMMIT" != "$PIN" ]; then
        die "$REF points to $TAG_COMMIT, but this installer expects $PIN - refusing to install (download the installer again, or report it)"
    fi
    EXPECT=${PIN:-$TAG_COMMIT}

    step "Downloading"
    ASSET="erssi-$V-$PLATFORM.tar.xz"
    if [ "$DRY_RUN" = 1 ]; then
        STAGE=$(mktemp -d) || die "cannot create a temporary directory"
    else
        mkdir_made releases || die "cannot create $PREFIX/releases"
        STAGE=$(mktemp -d "$PREFIX/releases/.stage.XXXXXX") || die "cannot create a directory in $PREFIX/releases"
    fi
    if ! download SHA256SUMS "$REF" "$STAGE/SHA256SUMS" || ! download SHA256SUMS.sig "$REF" "$STAGE/SHA256SUMS.sig"; then
        binary_fallback "no binary packages found for $REF"; return 0
    fi
    # not signed yet: only enough to tell there is no package for this
    # platform, and build from source (which blocking the download would
    # do as well); nothing else in it counts before the signature
    if [ -z "$(sum_of "$STAGE/SHA256SUMS" "$ASSET")" ]; then
        binary_fallback "no package for $PLATFORM in $REF"; return 0
    fi
    verify_sums "$STAGE" ||
        die "the SHA256SUMS of $REF does not carry a valid signature by the erssi Shellter release key - refusing to install, nothing was changed (report it)"
    want=$(sum_of "$STAGE/SHA256SUMS" "$ASSET")
    # listed but not there (not uploaded yet, a network error): no
    # package, as for a missing line; one that arrives must match
    if ! download "$ASSET" "$REF" "$STAGE/$ASSET"; then
        binary_fallback "$ASSET is listed in the signed SHA256SUMS but cannot be downloaded"; return 0
    fi
    got=$(sha256_of "$STAGE/$ASSET")
    [ "$got" = "$want" ] ||
        die "$ASSET does not match the signed SHA256SUMS - refusing to install, nothing was changed (report it)"
    done_ "$ASSET $S_SEP signed $S_SEP sha256 verified"

    step "Checking the package"
    TOP="erssi-$V-$PLATFORM"
    LC_ALL=C tar -tJf "$STAGE/$ASSET" > "$STAGE/list" 2>> "$LOG" || die "cannot read $ASSET"
    # every name below the one top directory (a leading ./ aside), none
    # going up
    awk -v t="$TOP" '{ sub(/^\.\//, "") } $0 == "" || $0 == "." { next }
        $0 != t && $0 != t "/" && index($0, t "/") != 1 { bad = 1 }
        /(^|\/)\.\.(\/|$)/ { bad = 1 } END { exit bad }' "$STAGE/list" ||
        die "$ASSET holds files outside $TOP/ - refusing to install, nothing was changed (report it)"
    # a hard link only to a file of the package
    LC_ALL=C tar -tvJf "$STAGE/$ASSET" 2>> "$LOG" | awk -v t="$TOP" '/^h/ {
            i = index($0, " link to "); if (!i) { bad = 1; next }
            x = substr($0, i + 9); sub(/^\.\//, "", x)
            if (index(x, t "/") != 1 || x ~ /(^|\/)\.\.(\/|$)/) bad = 1 }
        END { exit bad }' ||
        die "$ASSET holds a hard link to a file outside $TOP/ - refusing to install, nothing was changed (report it)"
    mkdir "$STAGE/u" || die "cannot create a directory in $STAGE"
    # owners and modes are the installing user's (and umask's), not the
    # archive's: as root, tar would otherwise restore them
    run_logged tar --no-same-owner --no-same-permissions -xJf "$STAGE/$ASSET" -C "$STAGE/u" ||
        die_log "unpacking $ASSET failed"
    # a symbolic link only within the package: its target neither absolute
    # nor with a .. anywhere. Read as text, one link at a time, a chain
    # (a -> ., b -> a/.., c -> b/..) would get out; without / and .. no
    # link or chain of links can leave the tree.
    find "$STAGE/u" -type l | while IFS= read -r l; do
            printf '%s\n' "$(readlink "$l")"
        done | awk '$0 == "" || substr($0, 1, 1) == "/" || $0 ~ /(^|\/)\.\.(\/|$)/ { bad = 1 }
        END { exit bad }' ||
        die "$ASSET holds a symbolic link whose target is absolute or has a .. in it - refusing to install, nothing was changed (report it)"
    T="$STAGE/u/$TOP"
    [ -f "$T/MANIFEST" ] || die "$ASSET has no MANIFEST - refusing to install, nothing was changed (report it)"
    for k in version tag platform commit; do
        case "$k" in
            version) w=$V ;; tag) w=$REF ;; platform) w=$PLATFORM ;; commit) w=$EXPECT ;;
        esac
        g=$(mf "$T/MANIFEST" "$k") || g=""
        if [ "$k" = commit ] && [ -z "$w" ]; then
            # a release this installer does not record: the signature
            # vouches for the package, and the commit is at least one
            case "$g" in *[!0-9a-f]*) g="" ;; esac
            [ ${#g} -eq 40 ] && continue
            w="a full commit SHA"
        fi
        [ "$g" = "$w" ] ||
            die "the MANIFEST of $ASSET says $k=${g:-(none)}, not $w - refusing to install, nothing was changed (report it)"
    done
    HEAD_SHA=$(mf "$T/MANIFEST" commit)
    mp=$(mf "$T/MANIFEST" perl_version) || mp=""
    if [ "$mp" != "$PERL_V" ]; then
        binary_fallback "the package is built for perl ${mp:-(none)}, this system has perl $PERL_V"; return 0
    fi
    if [ ! -f "$T/bin/erssi" ] || [ ! -x "$T/bin/erssi" ]; then
        die "$ASSET has no bin/erssi - refusing to install, nothing was changed (report it)"
    fi
    miss=$(missing_libs "$T")
    if [ -n "$miss" ]; then
        # shellcheck disable=SC2086 # library list
        hint=$(lib_hint "$PLATFORM" $miss)
        warn "libraries missing: $miss"
        printf '%s\n' "$hint" | while IFS= read -r h; do warn "install: $h"; done
        binary_fallback "the package needs libraries this system lacks"; return 0
    fi
    # the packaged erssi starts here and is the release it claims to be
    if ! rv=$("$T/bin/erssi" --version 2>> "$LOG"); then
        binary_fallback "the packaged erssi does not start on this system (log: $(tilde "$LOG"))"; return 0
    fi
    [ "$(printf '%s\n' "$rv" | awk 'NR == 1 {print $2}')" = "$V" ] ||
        die "the packaged erssi says \"$rv\", not $V - refusing to install, nothing was changed (report it)"
    # and finds its files where it is (a relocatable build), not where it
    # was built
    rp=$("$T/bin/erssi" --print-prefix 2>> "$LOG") && rp=$(cd "$rp" 2>/dev/null && pwd -P) || rp=""
    if [ -z "$rp" ] || [ "$rp" != "$(cd "$T" && pwd -P)" ]; then
        binary_fallback "the packaged erssi does not find its own files (--print-prefix: ${rp:-nothing})"; return 0
    fi
    if [ -n "$PIN" ]; then c="commit recorded"; elif [ -n "$TAG_COMMIT" ]; then c="commit of the signed tag"; else c="release not recorded here"; fi
    done_ "$(echo "$HEAD_SHA" | cut -c1-8) $S_SEP $c $S_SEP libraries present"

    RELS="$PREFIX/releases"
    cur=$(link_release current)
    if [ "$DRY_RUN" = 1 ]; then
        step "Installing"
        skip_ "dry run"
        printf '\n  Dry run - nothing was changed. The install would:\n'
        printf '    unpack %s into %s\n' "$ASSET" "$(tilde "$RELS/$V")"
        if [ -n "$cur" ] && [ "$cur" != "$V" ]; then
            printf '    switch %s from releases/%s to releases/%s (--rollback returns to %s)\n' "$(tilde "$PREFIX/current")" "$cur" "$V" "$cur"
        else
            printf '    point %s to releases/%s\n' "$(tilde "$PREFIX/current")" "$V"
        fi
        printf '    link %s to ../current/bin/erssi\n' "$(tilde "$PREFIX/bin/erssi")"
        printf '    keep %s old release(s) besides the one in use\n' "$KEEP"
        printf '    record METHOD=binary VERSION=%s PLATFORM=%s in %s\n\n' "$V" "$PLATFORM" "$(tilde "$CONF")"
        exit 0
    fi

    # Installing: the new tree goes into releases/<version> with one rename,
    # then current is switched in one step; until then the release in use is
    # untouched, and an interrupted install leaves only its .stage.
    step "Installing"
    REUSED=0 ASIDE=""
    if [ -e "$RELS/$V" ] || [ -L "$RELS/$V" ]; then
        if same_text "$RELS/$V/MANIFEST" "$T/MANIFEST"; then
            # the same package (a release tree only ever arrives whole, by
            # one rename): kept as it is - never replaced under a running
            # erssi, and previous keeps pointing to it
            REUSED=1
        elif [ "$cur" = "$V" ]; then
            die "$(tilde "$RELS/$V") is in use but holds another package - nothing was changed; --rollback first, or remove it"
        else
            # bin_cleanup moves it back if the new one does not get there
            ASIDE="$RELS/$V"
            mv "$RELS/$V" "$STAGE/old" || die "cannot move $(tilde "$RELS/$V") aside - nothing was changed"
        fi
    fi
    if [ "$REUSED" = 0 ] && ! mv "$T" "$RELS/$V"; then
        die "cannot move the package to $(tilde "$RELS/$V") - nothing was changed"
    fi
    if [ "$cur" != "$V" ]; then
        switch_link "$PREFIX/current" "releases/$V" || die "cannot switch $(tilde "$PREFIX/current") to releases/$V"
        [ -z "$cur" ] || switch_link "$PREFIX/previous" "releases/$cur" ||
            warn "cannot link $(tilde "$PREFIX/previous") - --rollback will not find releases/$cur"
    fi
    # what is installed now, recorded right after the switch: an install
    # stopped later (while old releases are removed, say) must not leave
    # the conf naming the release before, or the next --update would take
    # its commit for a moved tag and --rollback a source build for this
    mkdir_made bin share/irssi || die "cannot create $PREFIX/bin or $PREFIX/share/irssi"
    VERSION=$V
    write_conf binary || die "cannot write $CONF"
    [ -z "$MADE" ] || printf '%s\n' "$MADE" | files_add
    if [ "$(readlink "$PREFIX/bin/erssi" 2>/dev/null)" != ../current/bin/erssi ]; then
        [ ! -d "$PREFIX/bin/erssi" ] || [ -L "$PREFIX/bin/erssi" ] || die "$PREFIX/bin/erssi is a directory"
        switch_link "$PREFIX/bin/erssi" ../current/bin/erssi || die "cannot link $(tilde "$PREFIX/bin/erssi")"
    fi
    # erssi --update and --rollback run the installer of the release
    if [ -f "$RELS/$V/share/irssi/shellter-install.sh" ]; then
        _inst_tmp="$PREFIX/share/irssi/shellter-install.sh.tmp.$$"
        if cp "$RELS/$V/share/irssi/shellter-install.sh" "$_inst_tmp" 2>/dev/null; then
            mv -f "$_inst_tmp" "$PREFIX/share/irssi/shellter-install.sh" 2>/dev/null || rm -f "$_inst_tmp"
        else
            rm -f "$_inst_tmp"
        fi
    fi
    link_bin
    link_man binary
    drop_old_man binary
    prune_releases
    bin_cleanup
    trap - EXIT
    if [ "$REUSED" = 1 ]; then done_ "$(tilde "$PREFIX") $S_SEP releases/$V was already there"; else done_ "$(tilde "$PREFIX") $S_SEP releases/$V"; fi
    summary
    exit 0
}

# the command that installs the newest release into this prefix with the
# current installer
curl_install() {
    p=""; [ "$PREFIX" = "$HOME/.local/opt/erssi" ] || p=" -s -- --prefix $PREFIX"
    printf 'curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh%s\n' "$p"
}

# step "Finding the release" of an update, in the git repository $1: the
# newest release signed by the release key and newer than the installed
# one -> REF, TAG_OBJ, NEWEST; exits when there is nothing to do, and
# after --check
find_update() {
    WORK=$1
    step "Finding the release"
    # the current installer instead: it records the newest release's commit
    # and checks that without a signature check (this copy cannot know a
    # release newer than its own)
    if ! can_verify; then
        fail "signatures cannot be checked here (git 2.34+ and ssh-keygen are needed)" "release signatures cannot be checked here (git 2.34+ and ssh-keygen are needed) - install the newest release with the current installer, which checks its recorded commit: $(curl_install)"
    fi
    case "$INSTALLED_REF" in
        ''|shellter-v*)
            # a release: a newer one, and its own tag checked
            rc=0; FOUND=$(newest_signed "$WORK" "$INSTALLED" "$INSTALLED_COMMIT") || rc=$?
            FROM_BRANCH="" ;;
        *)
            # a branch or a commit: main keeps the version of the last
            # release until the next one, so its commit says nothing about
            # the release of that version - the newest signed release, and
            # only a newer version counts
            rc=0; FOUND=$(newest_signed "$WORK" 0) || rc=$?
            FROM_BRANCH=$INSTALLED_REF ;;
    esac
    [ "$rc" != 2 ] || die "cannot reach $REPO"
    [ "$rc" != 3 ] || fail "cannot download $FOUND from $REPO" "cannot download $FOUND from $REPO - nothing was changed; try again later"
    # the installed release's tag moved: said (newest_signed), nothing to
    # install; for a program that is no "current"
    if [ "$rc" = 4 ]; then
        porcelain error "the release tag $FOUND now points to a different commit than the installed one - report it"
        [ "$PORCELAIN" = 0 ] || exit 1
        rc=0 FOUND=""
    fi
    if [ "$rc" != 0 ]; then
        [ -n "$FROM_BRANCH" ] || die "no signed release newer than $INSTALLED found on $REPO"
        die "no signed release found on $REPO"
    fi
    REF=${FOUND%% *}; TAG_OBJ=${FOUND#* }
    if [ -n "$REF" ]; then
        NEWEST=${REF#shellter-v}
        done_ "$REF $S_SEP signed by the erssi Shellter release key"
    else
        NEWEST=$INSTALLED
        done_ "none newer than $INSTALLED"
    fi
    if [ -n "$FROM_BRANCH" ]; then
        printf '\n  Installed from %s; newest release is %s' "$FROM_BRANCH" "$NEWEST"
        if ! newer "$NEWEST" "$INSTALLED"; then
            printf ', not newer than the installed %s - nothing to do.\n\n' "$INSTALLED"
            porcelain current "$INSTALLED"
            exit 0
        fi
        printf '.\n'
    elif [ -z "$REF" ]; then
        printf '\n  %serssi Shellter Edition %s is up to date%s (the newest signed release).\n\n' "$B" "$INSTALLED" "$N"
        porcelain current "$INSTALLED"
        exit 0
    fi
    if [ "$CHECK" = 1 ]; then
        RELEASE_SUMMARY=$(tag_summary "$WORK" "$TAG_OBJ") || RELEASE_SUMMARY=""
        printf '\n  %sUpdate available: %s %s %s%s\n' "$B" "$INSTALLED" "$S_ARROW" "$NEWEST" "$N"
        [ -z "$RELEASE_SUMMARY" ] || printf '%s\n' "$RELEASE_SUMMARY" | sed 's/^/  /'
        printf '  Run: erssi --update\n\n'
        porcelain update "$INSTALLED $NEWEST"
        porcelain_summary
        exit 0
    fi
}

# --rollback: current back to the release it was switched from (previous),
# and previous to the one it leaves, so a second --rollback undoes it
do_rollback() {
    header "rollback"
    field "prefix" "$(tilde "$PREFIX")"
    printf '\n'
    RELS="$PREFIX/releases"
    cur=$(link_release current) prev=$(link_release previous)
    if [ -z "$cur" ] || [ "$(conf_get METHOD)" != binary ]; then
        die "no binary install in $PREFIX - --rollback switches between the releases of a binary install"
    fi
    if [ -z "$prev" ] || [ "$prev" = "$cur" ] || [ ! -f "$RELS/$prev/bin/erssi" ] || [ ! -f "$RELS/$prev/MANIFEST" ]; then
        die "no previous release to roll back to in $(tilde "$RELS") - nothing was changed"
    fi
    if [ "$DRY_RUN" = 1 ]; then
        printf '  Dry run - nothing was changed. --rollback would switch %s from releases/%s to releases/%s.\n\n' \
            "$(tilde "$PREFIX/current")" "$cur" "$prev"
        exit 0
    fi
    lock_take "$PREFIX/.install.lock" ||
        die "$(lock_busy "$PREFIX/.install.lock" "$PREFIX")"
    trap 'lock_drop "$PREFIX/.install.lock"' EXIT
    LOG=/dev/null
    switch_link "$PREFIX/current" "releases/$prev" || die "cannot switch $(tilde "$PREFIX/current") - nothing was changed"
    switch_link "$PREFIX/previous" "releases/$cur" || warn "cannot link $(tilde "$PREFIX/previous") to releases/$cur"
    [ "$(readlink "$PREFIX/bin/erssi" 2>/dev/null)" = ../current/bin/erssi ] ||
        switch_link "$PREFIX/bin/erssi" ../current/bin/erssi || warn "cannot link $(tilde "$PREFIX/bin/erssi")"
    # what is installed now, from the MANIFEST it was installed with
    VERSION=$prev REF="shellter-v$prev"
    HEAD_SHA=$(mf "$RELS/$prev/MANIFEST" commit) || HEAD_SHA=""
    PLATFORM=$(mf "$RELS/$prev/MANIFEST" platform) || PLATFORM=""
    write_conf binary || warn "cannot write $CONF"
    printf '  %s%sRolled back: %s %s %s%s\n\n' "$B" "$G" "$cur" "$S_ARROW" "$prev" "$N"
    field "running" "in a running erssi, /upgrade loads $prev (TLS connections reconnect once)"
    field "again" "--rollback once more returns to $cur"
    printf '\n'
    exit 0
}
# The paths, relative to the prefix, that the source installs put there:
# FILES, or, for an install before FILES was kept, meson's install log in
# the build directory it came from, if it is still there and is the log of
# an install into this prefix. Every path is checked: inside the prefix,
# with no "." or ".." in it. Nothing when there is no record.
recorded_paths() {
    if [ -f "$FILES" ]; then
        grep -v '^#' "$FILES"
    elif [ -f "$SRC/Build/meson-logs/install-log.txt" ] &&
            grep -qxF "$PREFIX/bin/erssi" "$SRC/Build/meson-logs/install-log.txt"; then
        awk -v p="$PREFIX/" 'index($0, p) == 1 { print substr($0, length(p) + 1) }' \
            "$SRC/Build/meson-logs/install-log.txt"
    fi | awk '$0 == "" || /^\// || /(^|\/)\.\.?(\/|$)/ { next } !seen[$0]++'
}
# the recorded path $1 is still inside the prefix (resolved RP): its
# directory, with every link in it followed, is RP or below it
in_prefix() {
    ip=$(cd -P -- "$PREFIX/$(dirname -- "$1")" 2>/dev/null && pwd -P) || return 1
    case "$ip/" in "${RP%/}"/*) return 0 ;; esac
    return 1
}
# --uninstall: what this installer put into the prefix goes, and nothing
# else: the files and directories its source installs recorded (FILES),
# the release trees of a binary install, current, previous, the bin/erssi
# link into them, its conf, its own copy and the ~/.local/bin/erssi link.
# A file another program installed in the same prefix (a library built
# into ~/local, its headers, its configuration in etc/, a man page) stays,
# and so does a directory that still holds one. ~/.erssi (configuration,
# logs, keys) and the source directory stay as well.
do_uninstall() {
    header "uninstall"
    field "prefix" "$(tilde "$PREFIX")"
    printf '\n'
    [ -f "$CONF" ] ||
        die "no erssi installed by shellter-install.sh in $PREFIX ($(tilde "$CONF") is missing) - nothing was removed"
    [ -d "$PREFIX" ] || die "cannot open $PREFIX"
    UD=$(mktemp -d) || die "cannot create a temporary directory"
    trap 'rm -rf "$UD"' EXIT
    UL=$UD/files
    recorded_paths > "$UL"
    if [ ! -s "$UL" ] && [ "$(conf_get METHOD)" != binary ]; then
        die "there is no record of the files this erssi installed in $PREFIX (it was built from source by an installer before 2026.10.6, or installed by another tool) - nothing was removed; install it once more with this installer, which records them, and run --uninstall again, or remove erssi by hand"
    fi
    # the release trees of a binary install: a version with its MANIFEST,
    # and the stage of an interrupted install
    : > "$UD/rel"
    if [ -d "$PREFIX/releases" ] && [ ! -L "$PREFIX/releases" ]; then
        for d in "$PREFIX"/releases/* "$PREFIX"/releases/.stage.* "$PREFIX"/releases/.pruning-*; do
            n=${d##*/}
            case "$n" in
                .stage.*|.pruning-*) [ -d "$d" ] && [ ! -L "$d" ] && printf 'releases/%s\n' "$n" ;;
                [0-9]*) case "$n" in *[!0-9.]*) ;; *) [ -f "$d/MANIFEST" ] && [ ! -L "$d" ] && printf 'releases/%s\n' "$n" ;; esac ;;
            esac
        done > "$UD/rel"
    fi
    nfiles=0
    while IFS= read -r r; do
        if [ -L "$PREFIX/$r" ] || [ -f "$PREFIX/$r" ]; then nfiles=$((nfiles + 1)); fi
    done < "$UL"
    nrel=$(wc -l < "$UD/rel" | tr -d ' ')
    l="$HOME/.local/bin/erssi"
    unlink=0
    [ ! -L "$l" ] || [ "$(readlink "$l")" != "$PREFIX/bin/erssi" ] || unlink=1
    # the man page link, when it leads into this prefix
    mlk="$HOME/.local/share/man/man1/erssi.1"
    unman=0
    if man_link_ours "$mlk"; then unman=1; fi
    if [ "$DRY_RUN" = 1 ]; then
        what=$({
            [ "$nfiles" = 0 ] || echo "the $nfiles files its source installs put there"
            [ "$nrel" = 0 ] || echo "$nrel release(s) of its binary install"
            [ "$unlink" = 0 ] || echo "the link $(tilde "$l")"
            [ "$unman" = 0 ] || echo "the link $(tilde "$mlk")"
            echo "its settings"
        } | awk '{ w[NR] = $0 } END { for (i = 1; i <= NR; i++) printf "%s%s", (i == 1 ? "" : i == NR ? " and " : ", "), w[i] }')
        printf '  Dry run - nothing was changed. --uninstall would remove erssi from %s: %s; files that erssi did not install there and %s would stay.\n\n' \
            "$(tilde "$PREFIX")" "$what" "$(tilde "$HOME/.erssi")"
        exit 0
    fi
    lock_take "$PREFIX/.install.lock" ||
        die "$(lock_busy "$PREFIX/.install.lock" "$PREFIX")"
    trap 'rm -rf "$UD"; lock_drop "$PREFIX/.install.lock"' EXIT
    [ "$unlink" = 0 ] || rm -f "$l"
    [ "$unman" = 0 ] || rm -f "$mlk"
    RP=$(cd -P -- "$PREFIX" && pwd -P) || die "cannot open $PREFIX"
    : > "$UD/skipped"
    # the files and links first (never a directory with what is in it),
    # each only where it still is inside the prefix: a directory of the
    # prefix that has become a link since (lib -> /shared/lib) is not
    # followed out of it
    while IFS= read -r r; do
        # a recorded directory that is a link now: not erssi's link
        if [ -L "$PREFIX/$r" ] && [ -d "$PREFIX/$r" ]; then continue; fi
        if [ -L "$PREFIX/$r" ] || [ -f "$PREFIX/$r" ]; then
            if in_prefix "$r"; then
                rm -f "$PREFIX/$r" || die "cannot remove $PREFIX/$r"
            else
                printf '%s\n' "$r" >> "$UD/skipped"
            fi
        fi
    done < "$UL"
    while IFS= read -r r; do
        rm -rf "${PREFIX:?}/$r" || die "cannot remove $PREFIX/$r"
    done < "$UD/rel"
    for r in current previous; do
        case "$(readlink "$PREFIX/$r" 2>/dev/null)" in releases/*) rm -f "$PREFIX/$r" ;; esac
    done
    [ "$(readlink "$PREFIX/bin/erssi" 2>/dev/null)" != ../current/bin/erssi ] || rm -f "$PREFIX/bin/erssi"
    # its own: the conf goes last, so that a removal stopped half-way can
    # be run again
    rm -f "$PREFIX/share/irssi/shellter-install.sh" "$FILES" "$CONF"
    # then the directories that are empty now, deepest first: only those
    # an install made (the record lists them), releases and share/irssi,
    # which are the installer's and erssi's own - a bin/ or share/ that
    # was there before stays
    { cat "$UL"; printf '%s\n' releases share/irssi; } |
        awk '!seen[$0]++ { n = gsub(/\//, "/"); print n "\t" $0 }' | sort -rn | cut -f 2- |
        while IFS= read -r r; do
            if [ ! -L "$PREFIX/$r" ] && [ -d "$PREFIX/$r" ] && in_prefix "$r"; then
                rmdir "$PREFIX/$r" 2>/dev/null || true
            fi
        done
    skipped=$(head -n 3 "$UD/skipped" | awk 'NR > 1 { printf ", " } { printf "%s", $0 }')
    rm -rf "$UD"
    lock_drop "$PREFIX/.install.lock"
    trap - EXIT
    # the prefix itself when nothing is left in it, unless it is the home
    # or a directory above it
    h=$(cd -P -- "$HOME" 2>/dev/null && pwd -P) || h=""
    home=0
    case "$h/" in
        "${RP%/}"/*) home=1 ;;
        *) rmdir "$PREFIX" 2>/dev/null || true ;;
    esac
    printf '  %s%serssi removed%s from %s.\n\n' "$B" "$G" "$N" "$(tilde "$PREFIX")"
    [ -z "$skipped" ] ||
        field "skipped" "reached through a link out of $(tilde "$PREFIX") now, so not removed: $skipped"
    if [ -d "$PREFIX" ]; then
        # a few of them, not a walk of a whole tree (a prefix may be ~)
        left=$(cd "$PREFIX" && find . ! -type d 2>/dev/null | head -n 4 | sed 's|^\./||' |
            awk 'NR == 4 { printf ", ..."; exit } NR > 1 { printf ", " } { printf "%s", $0 }')
        if [ -n "$left" ]; then
            field "left" "files that erssi did not install stay in $(tilde "$PREFIX"): $left"
        elif [ "$home" = 1 ]; then
            field "left" "$(tilde "$PREFIX") stays: it is your home or holds it"
        else
            # no file is left, only directories: those no install recorded
            # making (an installer before 2026.10.6 recorded none), or a
            # takeover lock left behind
            dirs=$(cd "$PREFIX" && find . ! -name . -prune -type d 2>/dev/null | head -n 4 | sed 's|^\./||' |
                awk 'NR == 4 { printf ", ..."; exit } NR > 1 { printf ", " } { printf "%s", $0 }')
            field "left" "$(tilde "$PREFIX") stays, with directories erssi has no record of making: ${dirs:-(none)} - remove them by hand if they are empty and not yours"
        fi
    fi
    field "kept" "$(tilde "$HOME/.erssi") (your configuration, logs and keys)"
    [ ! -d "$SRC" ] || field "source" "$(tilde "$SRC") is kept - remove it by hand if you no longer build erssi"
    printf '\n'
    exit 0
}

