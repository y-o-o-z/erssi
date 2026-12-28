main() {
unset CDPATH        # cd in $(...) must print nothing
# git takes the repository from these before -C: one inherited from the
# caller (erssi started in a git checkout, a hook) would make every git
# below read and write the caller's repository instead of the
# installer's own (git rev-parse --local-env-vars, and GIT_NAMESPACE)
unset GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT \
    GIT_OBJECT_DIRECTORY GIT_DIR GIT_WORK_TREE GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE \
    GIT_INDEX_FILE GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE GIT_PREFIX GIT_SHALLOW_FILE \
    GIT_COMMON_DIR GIT_NAMESPACE GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM
# What the cleanup traps and the later steps test or remove, empty before
# any trap is set: a variable of the same name in the environment (STAGE
# is a common one in CI and deploy scripts) would otherwise be taken for
# this installer's own, and rm -rf'ed, or have another installer's lock
# dropped, on an early exit such as an up to date erssi --update
STAGE="" BWORK="" BLOCK="" BLOG="" ASIDE="" OLD_LINK="" PREFIX_LOCKED="" SRC_LOCKED=""
UD="" UL="" RP="" MADE="" FOUND_UPDATE="" NEW_SRC="" SRC_NAMED="" CHK_OPT="" LOCK_SEEN="" LOCK_WHY="" JOB="" LOG=""
PREFIX="$HOME/.local/opt/erssi"
BIN_TOOL_PKG="" SRC="" REF="" REPO="" RUN_TESTS="" CLEAN="" UPDATE=0 CHECK=0 YES=0 PORCELAIN=0 SUMMARY=0 PORCELAIN_SAID=0 PORCELAIN_WHY="" RELEASE_SUMMARY=""
USE="" KEEP="" BINARY_BASE="" DRY_RUN=0 ACTION=""
BK_NL='
' BK_LOCKS="" KEPT_TRY=""
BK_FILE="" BK_HOME="" BK_LOGS=0 BK_ERSSI_V="" BK_CONFIG="" BK_DEPTH=0 BK_WORK="" BK_NEW="" BK_TMPF=""
# a passphrase is never exported, also not when the caller exported a
# variable of that name (an assignment keeps the export)
unset BK_PASS again
BK_ENCRYPT=0 BK_PASSFILE="" BK_PASS="" BK_TMPE="" BK_ENC=0
while [ $# -gt 0 ]; do
    case "$1" in
        --prefix) optval "$1" "${2:-}" DIR; PREFIX=$2; shift 2 ;;
        --src) optval "$1" "${2:-}" DIR; SRC=$2; shift 2 ;;
        --ref) optval "$1" "${2:-}" TAG; REF=$2; shift 2 ;;
        --repo) optval "$1" "${2:-}" URL; REPO=$2; shift 2 ;;
        --no-test) RUN_TESTS=0; shift ;;
        --test) RUN_TESTS=1; shift ;;
        --clean) CLEAN=1; shift ;;
        --no-clean) CLEAN=0; shift ;;
        --update) UPDATE=1; shift ;;
        --check) CHECK=1; shift ;;
        --porcelain) PORCELAIN=1; shift ;;
        --summary) SUMMARY=1; shift ;;
        --yes|-y) YES=1; shift ;;
        --binary) USE=binary; shift ;;
        --source) USE=source; shift ;;
        --binary-base) optval "$1" "${2:-}" URL; BINARY_BASE=$2; shift 2 ;;
        --keep) optval "$1" "${2:-}" 2; KEEP=$2; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --rollback) ACTION=rollback; shift ;;
        --uninstall) ACTION=uninstall; shift ;;
        --doctor) ACTION=doctor; shift ;;
        --backup)
            ACTION=backup; shift
            case "${1:-}" in ''|-*) ;; *) BK_FILE=$1; shift ;; esac ;;
        --restore) optval "$1" "${2:-}" FILE; ACTION=restore; BK_FILE=$2; shift 2 ;;
        --home) optval "$1" "${2:-}" DIR; BK_HOME=$2; shift 2 ;;
        --with-logs) BK_LOGS=1; shift ;;
        --encrypt) BK_ENCRYPT=1; shift ;;
        --passphrase-file) optval "$1" "${2:-}" FILE; BK_PASSFILE=$2; shift 2 ;;
        # from erssi --backup / --restore: its version and its --config
        --erssi-version) optval "$1" "${2:-}" VERSION; BK_ERSSI_V=$2; shift 2 ;;
        --config) optval "$1" "${2:-}" FILE; BK_CONFIG=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "shellter-install.sh: unknown option $1 (--help)" >&2; exit 2 ;;
    esac
done
# meson takes only an absolute prefix (it would fail after the download), and
# the ~/.local/bin link and the conf need one that does not depend on the
# current directory
case "$PREFIX" in
    /*) ;;
    *) echo "shellter-install.sh: --prefix needs an absolute path, e.g. --prefix $HOME/opt/erssi (--help)" >&2; exit 2 ;;
esac
# / itself is no prefix: nothing would hold erssi's files apart from the
# system's, and with its slash taken off below it would become empty
case "$PREFIX" in
    *[!/]*) ;;
    *) echo "shellter-install.sh: --prefix / is the whole system - give a directory of its own, e.g. --prefix /opt/erssi (--help)" >&2; exit 2 ;;
esac
[ "$CHECK" = 0 ] || [ "$UPDATE" = 1 ] || { echo "shellter-install.sh: --check goes with --update (--help)" >&2; exit 2; }
[ "$BK_ENCRYPT" = 0 ] || [ "$ACTION" = backup ] || { echo "shellter-install.sh: --encrypt goes with --backup (--help)" >&2; exit 2; }
[ -z "$BK_PASSFILE" ] || [ "$ACTION" = restore ] || [ "$BK_ENCRYPT" = 1 ] ||
    { echo "shellter-install.sh: --passphrase-file goes with --backup --encrypt or --restore (--help)" >&2; exit 2; }
[ "$PORCELAIN" = 0 ] || [ "$CHECK" = 1 ] || { echo "shellter-install.sh: --porcelain goes with --update --check (--help)" >&2; exit 2; }
[ "$SUMMARY" = 0 ] || [ "$PORCELAIN" = 1 ] || { echo "shellter-install.sh: --summary goes with --update --check --porcelain (--help)" >&2; exit 2; }
# --porcelain: stdout is for the one line (fd 3); everything else to stderr
if [ "$PORCELAIN" = 1 ]; then exec 3>&1 1>&2; fi
[ "$UPDATE" = 0 ] || [ -z "$REF" ] || { echo "shellter-install.sh: --update takes the newest signed release; for a given one use --ref without --update" >&2; exit 2; }
if [ -n "$ACTION" ] && { [ "$UPDATE$CHECK" != 00 ] || [ -n "$REF" ]; }; then
    echo "shellter-install.sh: --$ACTION goes with --prefix and --dry-run only (--help)" >&2; exit 2
fi
case "$ACTION" in
    backup|restore) ;;
    *)
        if [ -n "$BK_HOME$BK_CONFIG" ] || [ "$BK_LOGS" = 1 ]; then
            echo "shellter-install.sh: --home, --config and --with-logs go with --backup or --restore (--help)" >&2; exit 2
        fi ;;
esac
[ "$ACTION" != restore ] || [ "$BK_LOGS" = 0 ] ||
    { echo "shellter-install.sh: --with-logs goes with --backup: a restore takes what the backup holds (--help)" >&2; exit 2; }
: "${BK_HOME:=$HOME/.erssi}"
if [ -n "$KEEP" ]; then
    k=$(keep_value "$KEEP")
    [ -n "$k" ] || { echo "shellter-install.sh: --keep needs a number from 1 to 9999, e.g. --keep 2 (--help)" >&2; exit 2; }
    KEEP=$k
fi
# the release just switched away from is the one every running erssi was
# started from: its help, modules, scripts and themes are needed until
# /upgrade, so it always stays
if [ -n "$KEEP" ] && [ "$KEEP" -lt 1 ]; then
    echo "shellter-install.sh: --keep must be at least 1 - a running erssi uses the release it was started from until /upgrade (--help)" >&2; exit 2
fi
case "$BINARY_BASE" in
    ''|https://*|http://*|file:///*|/*) ;;
    *) echo "shellter-install.sh: --binary-base needs a URL or an absolute directory (--help)" >&2; exit 2 ;;
esac
# erssi --update of a binary install names the prefix of its release,
# <prefix>/releases/<version>: the install is the prefix above it
PREFIX=${PREFIX%/}
case "$PREFIX" in
    */releases/*)
        t=${PREFIX%/releases/*}
        [ "$PREFIX" != "$t/releases/${PREFIX##*/}" ] || [ ! -L "$t/current" ] || PREFIX=$t ;;
esac

ui_init
JOB=""
# Ctrl-C: stop the step running in the background too (Python and meson
# started from a script ignore SIGINT), then leave
# shellcheck disable=SC2016 # expanded when the trap runs
INT_TRAP='if [ -n "$JOB" ]; then kill -TERM "$JOB" 2>/dev/null; wait "$JOB" 2>/dev/null; fi; [ "$IN_STEP" = 1 ] && printf "\n"; printf "\n  Interrupted.\n\n" >&2; exit 130'
# shellcheck disable=SC2064 # INT_TRAP's text is the handler
trap "$INT_TRAP" HUP INT TERM
# shellcheck disable=SC2012 # find -printf is not POSIX; ls -n is
owner() { ls -ldn "$1" 2>/dev/null | awk '{print $3}'; }
ROOT=0
[ "$(id -u)" = 0 ] && ROOT=1
if [ "$ROOT" = 1 ]; then
    # su without -, sudo -E: HOME of a user, whose files root would run
    [ "$(owner "$HOME")" = 0 ] ||
        die "running as root with the HOME of another user ($HOME) - use sudo -i or su - (root's own home), or run the installer as that user"
    case "$ACTION" in backup|restore) ;; *)
    for d in "$PREFIX" "${SRC:-}"; do
        [ -z "$d" ] || [ ! -e "$d" ] || [ "$(owner "$d")" = 0 ] || die "$d belongs to another user - as root, use a directory of root's"
    done ;;
    esac
fi
# the home of erssi, not the prefix: nothing of the install is used but
# the version of the installed erssi, for the MANIFEST and to compare
case "$ACTION" in
    backup|restore)
        # never as root: the prefix may be another user's (backup and
        # restore are not refused for that, above), and root would run
        # what they put there; the version is then unknown, or the one
        # --erssi-version names (erssi --backup gives it)
        if [ -z "$BK_ERSSI_V" ] && [ "$ROOT" = 0 ] && [ -x "$PREFIX/bin/erssi" ]; then
            BK_ERSSI_V=$("$PREFIX/bin/erssi" --version 2>/dev/null | awk '{print $2}') || BK_ERSSI_V=""
        fi
        if [ "$ACTION" = backup ]; then do_backup; else do_restore; fi ;;
esac
# the settings of the previous install, unless given again
CONF="$PREFIX/share/irssi/shellter-install.conf"
# what the source installs put into the prefix, for --uninstall
FILES="$PREFIX/share/irssi/shellter-install.files"
[ -n "$SRC" ] || SRC=$(conf_get SRC)
[ -n "$REPO" ] || REPO=$(conf_get REPO)
[ -n "$RUN_TESTS" ] || RUN_TESTS=$(conf_get TESTS)
[ -n "$CLEAN" ] || CLEAN=$(conf_get CLEAN)
: "${SRC:=$HOME/.local/src/erssi}" "${REPO:=$REPO_DEFAULT}" "${RUN_TESTS:=1}" "${CLEAN:=0}"
# --source is kept for erssi --update; --binary holds for this run only
[ -n "$USE" ] || USE=$(conf_get USE)
case "$USE" in binary|source) ;; *) USE=auto ;; esac
USE_SAVED=auto; [ "$USE" != source ] || USE_SAVED=source
[ -n "$KEEP" ] || KEEP=$(keep_value "$(conf_get KEEP)")
[ -n "$KEEP" ] || KEEP=2
[ "$KEEP" -ge 1 ] || KEEP=1
[ -n "$BINARY_BASE" ] || BINARY_BASE=$(conf_get BINARY_BASE)
case "$BINARY_BASE" in ''|https://*|http://*|file:///*|/*) ;; *) BINARY_BASE="" ;; esac
BINARY_BASE_GIVEN=$BINARY_BASE
# the packages of the default repository; another one has none of its own
[ -n "$BINARY_BASE" ] || [ "$REPO" != "$REPO_DEFAULT" ] || BINARY_BASE=$BINARY_BASE_DEFAULT
for v in "$SRC" "$REPO" "$PREFIX" "$BINARY_BASE"; do
    case "$v" in
        -*|*"
"*) die "invalid directory or repository: $v" ;;
    esac
done
# before anything in the prefix is run, read or changed
safe_prefix
do_doctor() {
    issues=0
    header "doctor"
    field "prefix" "$(tilde "$PREFIX")"
    if [ ! -x "$PREFIX/bin/erssi" ]; then
        warn "no executable erssi at $PREFIX/bin/erssi"
        printf '\n  Doctor found 1 problem.\n\n' >&2
        exit 1
    fi
    dv=$("$PREFIX/bin/erssi" --version 2>/dev/null) || dv=""
    if [ -n "$dv" ]; then
        field "binary" "$dv"
    else
        warn "$PREFIX/bin/erssi --version failed"
        issues=$((issues + 1))
    fi
    d_tree=$PREFIX
    if [ -L "$PREFIX/current" ]; then
        d_rel=$(readlink "$PREFIX/current" 2>/dev/null) || d_rel=""
        d_tree="$PREFIX/$d_rel"
        field "release" "$d_rel"
        if [ -r "$d_tree/MANIFEST" ]; then
            d_plat=$(platform_id) || d_plat=""
            d_mplat=$(mf "$d_tree/MANIFEST" platform 2>/dev/null) || d_mplat=""
            if [ -n "$d_plat" ] && [ -n "$d_mplat" ] && [ "$d_plat" != "$d_mplat" ]; then
                warn "MANIFEST platform is $d_mplat, this host is $d_plat"
                issues=$((issues + 1))
            fi
            d_pv=$(perl_version)
            d_mpv=$(mf "$d_tree/MANIFEST" perl 2>/dev/null) || d_mpv=""
            if [ -n "$d_pv" ] && [ -n "$d_mpv" ] && [ "$d_pv" != "$d_mpv" ]; then
                warn "MANIFEST perl is $d_mpv, this host has $d_pv (run erssi --update)"
                issues=$((issues + 1))
            fi
        else
            warn "missing MANIFEST in $d_tree"
            issues=$((issues + 1))
        fi
    fi
    d_miss=$(missing_libs "$d_tree")
    if [ -n "$d_miss" ]; then
        warn "missing shared libraries: $d_miss"
        issues=$((issues + 1))
    else
        field "libs" "all shared libraries present"
    fi
    for d_st in "$PREFIX"/releases/.stage.*; do
        [ -e "$d_st" ] || continue
        warn "leftover staging directory: $d_st"
        issues=$((issues + 1))
    done
    if [ -d "$PREFIX/.install.lock" ]; then
        warn "install lock present: $PREFIX/.install.lock"
        issues=$((issues + 1))
    fi
    d_path_bin=$(command -v erssi 2>/dev/null) || d_path_bin=""
    if [ -z "$d_path_bin" ]; then
        warn "erssi is not in PATH"
        issues=$((issues + 1))
    else
        field "path" "$d_path_bin"
    fi
    if [ -d "$HOME/.erssi" ] && others_can_write "$HOME/.erssi"; then
        warn "$(tilde "$HOME/.erssi") is writable by group or others (chmod 700 ~/.erssi)"
        issues=$((issues + 1))
    fi
    if [ "$issues" = 0 ]; then
        printf '\n  %s✓%s Everything looks healthy.\n\n' "$G" "$N"
        exit 0
    fi
    printf '\n  Doctor found %s problem(s).\n\n' "$issues" >&2
    exit 1
}

case "$ACTION" in
    doctor) do_doctor ;;
    rollback) do_rollback ;;
    uninstall) do_uninstall ;;
esac

INSTALLED=""
[ -x "$PREFIX/bin/erssi" ] && INSTALLED=$("$PREFIX/bin/erssi" --version 2>/dev/null | awk '{print $2}')
# the commit it was built from; installs before COMMIT was recorded: the
# checkout in the source directory, if it is still there
INSTALLED_COMMIT=$(conf_get COMMIT)
[ -n "$INSTALLED_COMMIT" ] || [ ! -d "$SRC/.git" ] ||
    INSTALLED_COMMIT=$(git -C "$SRC" rev-parse -q --verify HEAD 2>/dev/null) || INSTALLED_COMMIT=""
# what it was installed from: a release tag, or a branch or commit (--ref).
# Nothing recorded (installed before 2026.10.3): a release, as every
# --update and every install without --ref made one
INSTALLED_REF=$(conf_get REF)

if [ "$UPDATE" = 1 ]; then
    OTHER=$(conf_get UPDATE_COMMAND)
    if [ -n "$OTHER" ]; then
        header "update"
        field "updater" "$OTHER"
        if [ "$CHECK" = 1 ]; then
            printf '\n  This erssi is updated with: %s\n\n' "$OTHER"
            porcelain unmanaged "updated with: $OTHER"
            [ "$PORCELAIN" = 0 ] || exit 3
            exit 0
        fi
        printf '\n'
        exec sh -c "$OTHER"
    fi
    [ -n "$INSTALLED" ] || fail "no erssi in $PREFIX" "no erssi in $PREFIX to update - install it first: curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh"
fi

# The system and its package manager: for step 1 of the source build, and
# for the libraries a binary package needs. What erssi needs to build, as
# features; each maps to the package names of the system's package manager.
# As root the missing packages are listed and, after a yes (or --yes),
# installed; on a user account the list and the command for the
# administrator are shown.
OS=$(uname -s)
OS_RELEASE=${SHELLTER_OS_RELEASE:-/etc/os-release}
DISTRO=""
# ID and ID_LIKE only, read as text (the file is not run)
[ -r "$OS_RELEASE" ] && DISTRO=$(sed -n -e 's/^ID=//p' -e 's/^ID_LIKE=//p' "$OS_RELEASE" | tr -d '"' | tr '\n' ' ')
PM=""
case "$OS $DISTRO" in
    FreeBSD*) PM=pkg ;;
    *debian*|*ubuntu*) PM=apt ;;
    *fedora*|*rhel*|*centos*|*rocky*|*alma*) PM=dnf ;;
    *alpine*) PM=apk ;;
    *arch*|*manjaro*) PM=pacman ;;
    *suse*) PM=zypper ;;
esac
packages() {   # feature -> package names for $PM
    case "$PM:$1" in
        *:git) echo git ;;
        apt:cc|dnf:cc|pacman:cc|zypper:cc) echo gcc ;;
        apk:cc) echo build-base ;;
        pkg:cc) echo "" ;;
        apt:pkgconf|apk:pkgconf|pacman:pkgconf|pkg:pkgconf) echo pkgconf ;;
        dnf:pkgconf) echo pkgconf-pkg-config ;;
        zypper:pkgconf) echo pkg-config ;;
        *:meson) echo meson ;;
        apt:ninja|dnf:ninja) echo ninja-build ;;
        *:ninja) echo ninja ;;
        apt:glib) echo libglib2.0-dev ;;
        dnf:glib|zypper:glib) echo glib2-devel ;;
        apk:glib) echo glib-dev ;;
        pacman:glib) echo glib2 ;;
        pkg:glib) echo glib ;;
        apt:openssl) echo libssl-dev ;;
        dnf:openssl) echo openssl-devel ;;
        apk:openssl) echo openssl-dev ;;
        zypper:openssl) echo libopenssl-devel ;;
        pacman:openssl|pkg:openssl) echo openssl ;;
        pkg:perl|pkg:perlembed) echo perl5 ;;
        *:perl) echo perl ;;
        apt:perlembed) echo libperl-dev ;;
        dnf:perlembed) echo "perl-devel perl-ExtUtils-Embed" ;;
        apk:perlembed) echo perl-dev ;;
        pacman:perlembed|zypper:perlembed) echo perl ;;
        apt:utf8proc) echo libutf8proc-dev ;;
        dnf:utf8proc|zypper:utf8proc) echo utf8proc-devel ;;
        apk:utf8proc) echo utf8proc-dev ;;
        pacman:utf8proc) echo libutf8proc ;;
        pkg:utf8proc) echo utf8proc ;;
        apt:otr) echo "libotr5-dev libgcrypt20-dev" ;;
        dnf:otr|zypper:otr) echo "libotr-devel libgcrypt-devel" ;;
        apk:otr) echo "libotr-dev libgcrypt-dev" ;;
        pacman:otr|pkg:otr) echo "libotr libgcrypt" ;;
        apt:preview) echo "libcurl4-openssl-dev libchafa-dev" ;;
        dnf:preview|zypper:preview) echo "libcurl-devel chafa-devel" ;;
        apk:preview) echo "curl-dev chafa-dev" ;;
        pacman:preview|pkg:preview) echo "curl chafa" ;;
    esac
}
pm_install_cmd() {   # the command that installs "$@" with $PM
    case "$PM" in
        apt) echo "apt-get install -y -q --no-install-recommends $*" ;;
        dnf) echo "dnf install -y $*" ;;
        apk) echo "apk add --no-cache $*" ;;
        pacman) echo "pacman -S --needed --noconfirm $*" ;;
        zypper) echo "zypper --non-interactive install $*" ;;
        pkg) echo "pkg install -y $*" ;;
    esac
}
pm_hint() {   # what a user tells the administrator
    case "$PM" in
        apt) echo "sudo apt install $*" ;;
        pkg) echo "pkg install $*   (as root)" ;;
        "") echo "install the development files of: $*" ;;
        *) echo "sudo $(pm_install_cmd "$@" | sed 's/ -y//; s/ --noconfirm//; s/ --non-interactive//')" ;;
    esac
}
# root: never a user's XDG_STATE_HOME (su without -)
if [ "$ROOT" = 1 ]; then STATE="$HOME/.local/state/erssi"; else STATE="${XDG_STATE_HOME:-$HOME/.local/state}/erssi"; fi

T_START=$(now)
if [ "$UPDATE" = 1 ]; then header "update"; else header "install"; fi
field "prefix" "$(tilde "$PREFIX")"
# the source checkout only where it is used for sure; a fallback from
# a package names it then
if [ "$USE" = source ]; then field "source" "$(tilde "$SRC")"; SRC_NAMED=1; fi
[ -n "$INSTALLED" ] && field "installed" "$INSTALLED"
printf '\n'

# Without --ref the newest release this installer records - an older one
# than the installed erssi only on purpose (--ref, --rollback): a copy of
# an older installer, such as the one an install leaves in the prefix,
# must not switch back
if [ "$UPDATE" = 0 ] && [ -z "$REF" ] && [ -n "$INSTALLED" ]; then
    r=$(printf '%s\n' "$RELEASES" | awk 'NF >= 2 {r = $1} END {print r}')
    if [ -n "$r" ] && newer "$INSTALLED" "${r#shellter-v}"; then
        printf '  The installed %s is newer than %s, the newest release this installer records - nothing was changed (erssi --update finds newer ones; --ref %s installs that one on purpose).\n\n' \
            "$INSTALLED" "$r" "$r"
        exit 0
    fi
fi
# an update finds the newest release with git (ls-remote, the signed tag),
# for a binary install too, which needs no git otherwise
if [ "$UPDATE" = 1 ] && ! have git; then
    fail "git is not installed" "erssi --update needs git to find the newest release and check its signature, and git is not installed here - ask the administrator for it ($(pm_hint git)), or install the newest release with the current installer: $(curl_install)"
fi
# a release with a package for this system: installed from it (and done),
# otherwise built from source below
if [ "$CHECK" = 0 ] && [ "$USE" != source ]; then binary_install; fi
# no package here and nothing said so: the source checkout, once
if [ "$CHECK" = 0 ] && [ "${SRC_NAMED:-}" != 1 ]; then field "source" "$(tilde "$SRC")"; printf '\n'; fi
if [ "$DRY_RUN" = 1 ] && [ "$CHECK" = 0 ]; then
    printf '  Dry run - nothing was changed. The source build would:\n'
    if [ "$UPDATE" = 1 ]; then
        printf '    find the newest release on %s signed by the release key and newer than %s\n' "$REPO" "$INSTALLED"
    else
        printf '    download %s from %s\n' "${REF:-$(printf '%s\n' "$RELEASES" | awk 'NF >= 2 {r = $1} END {print r}')}" "$REPO"
    fi
    printf '    check it, build it in %s, %s and install it into %s\n\n' "$(tilde "$SRC")" \
        "$(if [ "$RUN_TESTS" = 1 ]; then echo "test it"; else echo "skip the tests"; fi)" "$(tilde "$PREFIX")"
    exit 0
fi

if [ "$CHECK" = 0 ]; then
    # one installer at a time on this source directory, taken before
    # anything is written: the log, the meson/ninja venv ($SRC.venv, step 1)
    # and the checkout
    # the source directory as it is: links resolved once, used from here on
    mkdir -p "$(dirname -- "$SRC")"
    d=$(cd -P -- "$(dirname -- "$SRC")" && pwd -P) || die "cannot open $(dirname -- "$SRC")"
    SRC="${d%/}/$(basename -- "$SRC")"
    if [ -L "$SRC" ]; then
        t=$(cd -P -- "$SRC" 2>/dev/null && pwd -P) || die "$SRC is a link, but not to a directory - use --src DIR"
        SRC=$t
    fi
    # the resolved path: checked as the given one was
    case "$SRC" in
        -*|*"
"*) die "invalid directory: $SRC" ;;
    esac
    safe_path "$(dirname -- "$SRC")"
    lock_take "$SRC.lock" || die "$(lock_busy "$SRC.lock" "$SRC")"
    SRC_LOCKED=1
    trap 'src_cleanup' EXIT
    safe_dir "$SRC"
    safe_dir "$SRC.venv"
    # and on the prefix, as the binary path, --rollback and --uninstall
    # take it: none of them may switch, replace or remove what this build
    # installs while it does
    mkdir -p "$PREFIX" 2>/dev/null; [ -w "$PREFIX" ] || die "cannot write to $PREFIX"
    lock_take "$PREFIX/.install.lock" ||
        die "$(lock_busy "$PREFIX/.install.lock" "$PREFIX")"
    PREFIX_LOCKED=1
fi
mkdir -p "$STATE"
if [ "$CHECK" = 1 ]; then
    LOG=$(mktemp)           # --check keeps the log of the last install
    trap 'rm -f "$LOG"' EXIT
else
    LOG="$STATE/install.log"
    rm -f "$LOG"
    ( umask 077; : > "$LOG" )
fi

# ── 1. the system ────────────────────────────────────────────────────
# FreeBSD: the OpenSSL of the base system (headers and libraries in /usr,
# no openssl.pc) is enough; meson finds it without pkg-config. Prints its
# version, or "unknown"; 1 when it is not there or the system is not
# FreeBSD. SHELLTER_BASE_OPENSSL: another base directory (tests).
base_openssl() {
    [ "$OS" = FreeBSD ] || return 1
    b=${SHELLTER_BASE_OPENSSL:-/usr}
    [ -f "$b/include/openssl/ssl.h" ] && [ -f "$b/include/openssl/opensslv.h" ] &&
        [ -e "$b/lib/libssl.so" ] && [ -e "$b/lib/libcrypto.so" ] || return 1
    v=$(sed -n 's/.*OPENSSL_VERSION_TEXT[[:space:]]*"OpenSSL \([^[:space:]"]*\).*/\1/p' "$b/include/openssl/opensslv.h" | head -n 1)
    echo "${v:-unknown}"
}
openssl_version() {
    $PKGCONFIG --modversion openssl 2>/dev/null || echo "$(base_openssl) (base system)"
}
# missing features -> $REQ (needed) and $REC (recommended)
check_system() {
    REQ="" REC="" GLIB_OLD=""
    have git || REQ="$REQ git"
    have cc || have gcc || have clang || REQ="$REQ cc"
    PKGCONFIG=""
    for t in pkg-config pkgconf; do have "$t" && { PKGCONFIG=$t; break; }; done
    if [ -z "$PKGCONFIG" ]; then
        REQ="$REQ pkgconf glib"
        base_openssl >/dev/null || REQ="$REQ openssl"
    else
        $PKGCONFIG --exists "glib-2.0 >= $GLIB_MIN" && $PKGCONFIG --exists gmodule-2.0 && $PKGCONFIG --exists gio-2.0 || REQ="$REQ glib"
        # there, but too old: named with its version
        if ! $PKGCONFIG --exists "glib-2.0 >= $GLIB_MIN" && $PKGCONFIG --exists glib-2.0; then
            GLIB_OLD=$($PKGCONFIG --modversion glib-2.0 2>/dev/null) || GLIB_OLD=""
            : "${GLIB_OLD:=unknown}"
        fi
        $PKGCONFIG --exists openssl || base_openssl >/dev/null || REQ="$REQ openssl"
    fi
    have perl || REQ="$REQ perl"
    if ! have meson || ! have ninja; then
        # as root from the packages; on an account into a private venv
        if [ "$ROOT" = 1 ] || ! have python3; then
            have meson || REQ="$REQ meson"
            have ninja || REQ="$REQ ninja"
        fi
    fi
    perl -MExtUtils::Embed -e1 >/dev/null 2>&1 || REC="$REC perlembed"
    if [ -n "$PKGCONFIG" ]; then
        $PKGCONFIG --exists libutf8proc || [ -e /usr/include/utf8proc.h ] || [ -e /usr/local/include/utf8proc.h ] || REC="$REC utf8proc"
        $PKGCONFIG --exists 'libotr libgcrypt' || REC="$REC otr"
        $PKGCONFIG --exists 'libcurl chafa' || REC="$REC preview"
    fi
}
names() {   # features -> package names (once each)
    for f in "$@"; do packages "$f"; done | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/ $//'
}
and_list() {   # words -> "a", "a and b"
    printf '%s' "$1"; [ $# -lt 2 ] || printf ' and %s' "$2"
}
pip_spec() {   # build tool -> the version pip installs
    case "$1" in meson) echo "$MESON_PIP" ;; ninja) echo "$NINJA_PIP" ;; esac
}
what() {   # recommended feature -> what it gives
    case "$1" in
        perlembed) echo "Perl scripts" ;; utf8proc) echo "emoji and wide characters" ;;
        otr) echo "OTR" ;; preview) echo "image preview" ;;
    esac
}
if [ "$CHECK" = 1 ]; then
    STEPS=1
else
    step "Checking the system"
    check_system
    # shellcheck disable=SC2086 # feature lists
    NEED=$(names $REQ) WANT=$(names $REC)
    if [ "$ROOT" = 1 ] && [ -n "$PM" ] && [ -n "$NEED$WANT" ]; then
        step_line "${A}!${N} ${D}packages needed${N}"; printf '\n'; IN_STEP=0
        printf '\n        To build erssi, these packages will be installed (%s):\n' "$PM"
        [ -n "$NEED" ] && printf '          %srequired%s      %s\n' "$B" "$N" "$NEED"
        [ -n "$WANT" ] && printf '          %srecommended%s   %s\n' "$B" "$N" "$WANT"
        printf '\n'
        if [ "$YES" = 1 ]; then
            answer=y
        elif [ -t 0 ] || { [ -r /dev/tty ] && (: < /dev/tty) 2>/dev/null; }; then
            printf '        Install them now? [y/N] '
            if [ -t 0 ]; then read -r answer || answer=""; else read -r answer < /dev/tty || answer=""; fi
        elif [ -z "$NEED" ]; then
            answer=n
        else
            die "packages are missing - run the installer on a terminal to confirm, or add --yes"
        fi
        case "$answer" in
            y|Y|yes|YES) ;;
            *)  if [ -n "$NEED" ]; then
                    printf '\n  Installation cancelled - nothing was installed.\n\n'; exit 1
                fi
                WANT=""
                printf '\n'; warn "continuing without the recommended packages"
                ;;
        esac
        if [ -n "$NEED$WANT" ]; then
        STEP=$((STEP - 1)); step "Installing packages"
        if [ "$PM" = apt ]; then run_logged apt-get update -q || die_log "apt-get update failed"; fi
        # shellcheck disable=SC2046 # the command and its package names
        # shellcheck disable=SC2086 # package lists are split on purpose
        run_logged env DEBIAN_FRONTEND=noninteractive $(pm_install_cmd $NEED $WANT) || die_log "installing the packages failed"
        hash -r 2>/dev/null || true
        check_system
        # shellcheck disable=SC2086
        still=$(names $REQ)
        [ -z "$still" ] || die "still missing after installing the packages: $still${GLIB_OLD:+ (GLib $GLIB_MIN or newer is needed; this system has $GLIB_OLD)}"
        done_ "installed"
        STEP=$((STEP - 1)); step "Checking the system"
        else
            STEP=$((STEP - 1)); step "Checking the system"
        fi
    elif [ -n "$NEED" ] || { [ -n "$REQ" ] && [ -z "$PM" ]; }; then
        # shellcheck disable=SC2086
        die "erssi needs packages that only the administrator can install:
      ${NEED:-$REQ}
    $(pm_hint ${NEED:-$REQ})${GLIB_OLD:+
  GLib $GLIB_MIN or newer is needed; this system has $GLIB_OLD}${WANT:+
  recommended as well: $WANT}${BIN_TOOL_PKG:+

  Or, without a build: $(pm_hint "$BIN_TOOL_PKG")
  and run this installer again - it then installs the ready-made package
  of the release, if there is one for ${PLATFORM:-this system}}"
    fi
    if [ -n "$WANT" ] && [ "$ROOT" = 0 ]; then
        for f in $REC; do warn "$(what "$f") not available - recommended: $(names "$f")"; done
    fi
    MESON=meson; NINJA=ninja
    # only the tools the system lacks come from the venv
    MISSING=""
    have meson || MISSING="meson"
    have ninja || MISSING="${MISSING:+$MISSING }ninja"
    if [ -n "$MISSING" ]; then
        PY=""
        for p in python3 python3.14 python3.13 python3.12 python3.11 python3.10; do have "$p" && { PY=$p; break; }; done
        # a safeguard only: without python3, check_system has already asked
        # for meson and ninja as packages
        case "$MISSING" in *" "*) are=are ;; *) are=is ;; esac
        # shellcheck disable=SC2086 # tool list
        [ -n "$PY" ] || die "$(and_list $MISSING) $are missing, and so is Python 3: $(pm_hint "$(names $MISSING)")"
        VENV="$SRC.venv"
        # made here when missing, and checked before it is built or reused
        [ -e "$VENV" ] || [ -L "$VENV" ] || mkdir "$VENV" || die "cannot create $VENV"
        safe_dir "$VENV"
        # of those, what an earlier run did not put into the venv
        PIP=""
        for t in $MISSING; do [ -x "$VENV/bin/$t" ] || PIP="${PIP:+$PIP }$t"; done
        if [ -n "$PIP" ]; then
            # shellcheck disable=SC2046,SC2086 # tool lists
            warn "$(and_list $PIP) not found - installing $(and_list $(for t in $PIP; do pip_spec "$t"; done)) into $VENV (no root needed)"
            run_logged "$PY" -m venv "$VENV" || die_log "$PY -m venv failed ($(pm_hint python3-venv))"
            # wheels only: meson's is pure Python (any system); ninja has
            # none for some systems (FreeBSD), and its source package builds
            # cmake from source first - half an hour without a word. With
            # no wheel the installer stops here and names the package.
            for t in $PIP; do
                run_logged "$VENV/bin/pip" install -q --only-binary=:all: "$(pip_spec "$t")" ||
                    die_log "pip could not install $t (no network, or no ready-made wheel for this system): $(pm_hint "$(names "$t")")"
            done
        fi
        # after the system's directories: a tool of the system is never
        # shadowed by one of the venv
        PATH="$PATH:$VENV/bin"; export PATH
    fi
    done_ "meson $("$MESON" --version) $S_SEP ninja $("$NINJA" --version) $S_SEP glib $($PKGCONFIG --modversion glib-2.0) $S_SEP openssl $(openssl_version)"
fi

# ── 2. the release ───────────────────────────────────────────────────
# only this ref, without history: a few MB instead of the whole repository.
# Fetching by name works for tags, branches and full commit SHAs alike
# (git clone --branch takes no SHA), so a fresh checkout is git init + fetch.
if [ "$CHECK" = 1 ]; then
    WORK=$(mktemp -d)
    trap 'rm -rf "$WORK" "$LOG"' EXIT
    git init -q "$WORK"
else
    WORK=$SRC           # locked above
    # made here when missing, and checked before anything in it is used
    [ -d "$SRC" ] || mkdir "$SRC" || die "cannot create $SRC - use another --src"
    safe_dir "$SRC"
    if [ -d "$SRC/.git" ]; then
        [ -z "$(git -C "$SRC" status --porcelain --untracked-files=no)" ] ||
            die "$SRC has local changes - the installer would overwrite them; use another --src"
    else
        # checkout --force must not land on somebody's files
        [ -z "$(ls -A "$SRC" 2>/dev/null)" ] ||
            die "$SRC exists and is not a git checkout - remove it or use another --src"
        git -c init.defaultBranch=main init -q "$SRC" || die "cannot create a git repository in $SRC"
        NEW_SRC=1
    fi
fi
if [ "$UPDATE" = 1 ] && [ -n "${FOUND_UPDATE:-}" ]; then
    # found and checked by the binary path already: the same signed tag
    # object, fetched into the source directory
    step "Finding the release"
    fetch_ref "$WORK" "$REF" || die "cannot download $REF from $REPO - nothing was changed; try again later"
    [ "$(git -C "$WORK" rev-parse --verify -q FETCH_HEAD)" = "$TAG_OBJ" ] ||
        die "$REF changed while it was downloaded - nothing was changed; try again (report it if it happens again)"
    done_ "$REF $S_SEP signed by the erssi Shellter release key"
elif [ "$UPDATE" = 1 ]; then
    find_update "$WORK"
else
    step "Choosing the release"
    if [ -z "$REF" ]; then
        # the newest release this installer knows (and can verify)
        REF=$(printf '%s\n' "$RELEASES" | awk 'NF >= 2 {r = $1} END {print r}')
        [ -n "$REF" ] || die "no release recorded in this installer - use --ref"
    fi
    done_ "$REF"
fi

# ── 3. download and verify ───────────────────────────────────────────
step "Downloading"
SHA_HINT=""
case "$REF" in
    *[!0-9a-f]*) ;;
    *) [ ${#REF} -eq 40 ] || SHA_HINT=" (a commit must be given as the full 40-character SHA)" ;;
esac
if [ "$UPDATE" = 0 ]; then
    if ! fetch_ref "$SRC" "$REF"; then
        [ -n "${NEW_SRC:-}" ] && rm -rf "$SRC/.git"
        die "cannot download $REF from $REPO$SHA_HINT"
    fi
fi
PINNED=$(printf '%s\n' "$RELEASES" | awk -v r="$REF" '$1 == r {print $2}')
SIGNED=$(printf '%s\n' "$RELEASES" | awk -v r="$REF" '$1 == r && $3 == "signed" {print "yes"}')
VERIFIED=""
if [ "$UPDATE" = 1 ]; then
    VERIFIED="signed"           # checked while finding it
else
    TAG_OBJ=$(git -C "$SRC" rev-parse --verify -q FETCH_HEAD) || die "cannot download $REF from $REPO"
    if [ -n "$SIGNED" ]; then
        if can_verify; then
            signed_tag "$SRC" "$REF" ||
                die "$REF does not carry a valid signature by the erssi Shellter release key - refusing to build (report it)"
            VERIFIED="signed"
        else
            warn "signatures cannot be checked here (git 2.34+ and ssh-keygen) - the recorded commit is still checked"
        fi
    fi
fi
# exactly the object that was checked, not whatever FETCH_HEAD is by now
git -C "$SRC" -c advice.detachedHead=false checkout -q --force "$TAG_OBJ^{commit}" >> "$LOG" 2>&1 || die "cannot check out $REF"
HEAD_SHA=$(git -C "$SRC" rev-parse HEAD)
# release tags never move: a recorded release elsewhere is refused, on an
# update too
if [ -n "$PINNED" ]; then
    [ "$HEAD_SHA" = "$PINNED" ] || die "$REF points to $HEAD_SHA, but this installer expects $PINNED - refusing to build (download the installer again, or report it)"
    VERIFIED="${VERIFIED:+$VERIFIED $S_SEP }commit recorded"
elif [ "$UPDATE" = 0 ]; then
    case "$REF" in
        shellter-v*) warn "$REF is not recorded in this installer - not verified; download the installer again to verify it" ;;
        *) warn "$REF is not a release - built as is, not verified" ;;
    esac
fi
done_ "$(echo "$HEAD_SHA" | cut -c1-8)${VERIFIED:+ $S_SEP $VERIFIED}"

# ── 4. build ─────────────────────────────────────────────────────────
step "Building"
if [ -f "$SRC/Build/build.ninja" ]; then
    run_logged "$MESON" setup --reconfigure "$SRC/Build" "$SRC" -Dprefix="$PREFIX" || die_log "configuring the build failed"
else
    run_logged "$MESON" setup "$SRC/Build" "$SRC" -Dprefix="$PREFIX" -Dwith-proxy=yes || die_log "configuring the build failed"
fi
run_logged "$NINJA" -C "$SRC/Build" || die_log "the build failed"
done_ "$(elapsed $(($(now) - STEP_T0)))"

# ── 5. test ──────────────────────────────────────────────────────────
step "Testing"
if [ "$RUN_TESTS" = 1 ]; then
    # the tests of erssi itself: the suite 'tooling' tests the release
    # tools (this installer, the packager, the release hook), not the erssi
    # being installed, and needs tools a shell box may not have. A release
    # older than the suite has no such tests named, so all of them run.
    if ! run_logged "$MESON" test -C "$SRC/Build" --no-suite tooling; then
        # the failed tests by name, and the way on
        failed=$(sed -En 's/^ *[0-9]+\/[0-9]+ +(.*[^ ]) +(FAIL|ERROR|TIMEOUT) .*/\1/p' "$LOG" |
            sed 's/^[^ /]* \/ //; s/^[A-Za-z0-9_+-]*://' | sort -u | head -n 5 | tr '\n' ',' | sed 's/,$//; s/,/, /g')
        die_log "tests failed${failed:+: $failed} - nothing was installed. All results: $SRC/Build/meson-logs/testlog.txt. Please report it (https://github.com/y-o-o-z/erssi/issues, with that file); to install this build anyway, run the installer again with --no-test (curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh -s -- --no-test; it is kept for updates until --test)"
    fi
    n=$(sed -n 's/^Ok: *\([0-9]*\).*/\1/p' "$LOG" | tail -n 1)
    done_ "${n:+$n tests $S_SEP }$(elapsed $(($(now) - STEP_T0)))"
else
    skip_ "skipped"
fi

# ── 6. install ───────────────────────────────────────────────────────
step "Installing"
# a binary install before: its bin/erssi is a link into current, which the
# build's erssi must replace, not write through; src_cleanup puts it back
# when the install fails or is interrupted before a new one is there
OLD_LINK=$(readlink "$PREFIX/bin/erssi" 2>/dev/null) || OLD_LINK=""
[ -z "$OLD_LINK" ] || rm -f "$PREFIX/bin/erssi"
run_logged "$NINJA" -C "$SRC/Build" install || die_log "installing failed"
# erssi before 2026.10.0 shipped it
rm -f "$PREFIX/share/irssi/themes/nexus.theme"
mkdir -p "$PREFIX/share/irssi"
record_files
link_bin
link_man source
drop_old_man source
# erssi --update runs this installer (the copy of the installed release)
_inst_tmp="$PREFIX/share/irssi/shellter-install.sh.tmp.$$"
if cp "$SRC/shellter-install.sh" "$_inst_tmp" 2>/dev/null && chmod 755 "$_inst_tmp" 2>/dev/null &&
    mv -f "$_inst_tmp" "$PREFIX/share/irssi/shellter-install.sh" 2>/dev/null; then
    :
else
    rm -f "$_inst_tmp"
    warn "could not update $PREFIX/share/irssi/shellter-install.sh - erssi --update may use an older copy"
fi
VERSION=$("$PREFIX/bin/erssi" --version | awk '{print $2}')
PLATFORM=""
write_conf source
if [ "$CLEAN" = 1 ]; then
    rm -rf "$SRC/Build"
    done_ "$(tilde "$PREFIX") $S_SEP build directory removed"
else
    done_ "$(tilde "$PREFIX")"
fi

summary
}

[ -n "${SHELLTER_INSTALL_NO_MAIN:-}" ] || main "$@"
