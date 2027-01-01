#!/bin/sh
# shellter-install.sh - install and update erssi Shellter Edition without root.
#
#   curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh
#   sh shellter-install.sh [--prefix DIR] [--src DIR] [--ref REF] [--repo URL]
#                          [--no-test|--test] [--clean|--no-clean]
#                          [--binary|--source] [--binary-base URL] [--keep N]
#                          [--dry-run] [--doctor] [--rollback] [--uninstall]
#   sh shellter-install.sh --backup [FILE] [--home DIR] [--with-logs]
#                          [--encrypt [--passphrase-file FILE]]
#   sh shellter-install.sh --restore FILE [--home DIR] [--dry-run]
#                          [--passphrase-file FILE]
#   erssi --backup [FILE] / erssi --restore FILE (= the same, installed with erssi)
#   erssi --update          (= this installer, installed with erssi: --update)
#   erssi --check-update    (= --update --check)
#   sh shellter-install.sh --update --check --porcelain --prefix DIR
#                           (one line for a program, see "--porcelain" below)
#   /UPDATE INSTALL in erssi runs --update --prefix DIR the same way, in the
#   background, with no terminal (nothing is asked; as root, missing
#   packages stop it, as without --yes)
#
# Installs to ~/.local/opt/erssi and links ~/.local/bin/erssi. A release
# that has a ready-made package for this platform (debian13-amd64,
# ubuntu24-amd64, freebsd14-amd64, ...) is installed from it, in seconds: SHA256SUMS of the
# release must carry a valid SSH signature by the release key below
# (namespace erssi-release), the package its checksum there, and its MANIFEST
# must name the release, its commit (the recorded one below, or the one of
# the signed tag on --update), this platform and this system's perl; the
# libraries it needs must be there. It is unpacked into
# <prefix>/releases/<version> and <prefix>/current switched to it in one
# step; the previous release stays for --rollback. Anything else is built
# from source, as below; a package that does not verify stops the installer
# with nothing changed.
#
# The source build: a missing
# build tool (meson, ninja) is installed into a private Python venv, as a
# ready-made wheel only; where there is none, the installer stops and names
# the package to ask for. Missing libraries are listed with the command for
# your system.
#
# Install: without --ref the newest release recorded below, checked against
# the recorded commit, so neither a moved nor a newly pushed tag changes what
# gets installed; a release marked "signed" must also carry a valid SSH
# signature by the key below (git verify-tag; needs git 2.34+ and
# ssh-keygen; without them only the recorded commit is checked, with a
# warning). --ref main (or any other ref) is built as is, unverified, with a
# warning. This script itself is trusted as it was downloaded: the key and
# the commits below are what everything else is checked against
# (docs/shellter/install.md: "What the installer verifies").
#
# Update (--update): the newest release on the repository that carries a
# valid signature by the key below - the key of the installed copy, so a
# release pushed by anyone else is skipped - if its version is newer than
# the installed one; --check only reports. Release tags never move (a
# release made again is a new version): a signed tag of the installed
# release that points to another commit is reported, never installed. An
# erssi installed from a branch or a commit (--ref) is offered a release
# only when its version is newer. The settings of the install (what it was
# installed from, the source directory, repository, tests, clean) come from
# <prefix>/share/irssi/shellter-install.conf; an erssi kept up to date by
# another tool names it there as UPDATE_COMMAND, which --update runs.
#
# Inside a user namespace (rootless container, bwrap) root's directories,
# like those of every user the namespace does not map, show as the overflow
# uid; SHELLTER_INSTALL_TRUST_OVERFLOW_UID=1 counts it as root's above the
# parent of --src and of --prefix (safe_path). SHELLTER_PROC, SHELLTER_OS_RELEASE and
# SHELLTER_BASE_OPENSSL are for the tests only (a stand-in /proc,
# os-release and FreeBSD base OpenSSL).
#
# Build output goes to a log (~/.local/state/erssi/install.log), shown when a
# step fails. Colours only on a terminal (NO_COLOR turns them off).
# Everything runs from main() at the end of the file, so a download cut
# short by the network does not run half a script.
set -eu

# release tag -> commit it must point to [signed] (one line per release;
# "signed": the tag must be signed by RELEASE_SIGNER)
RELEASES="
shellter-v1.3.2 216037a5966568b401129063959d7f24d9e61411 signed
shellter-v1.3.3 186c893c34410616b7e87e17e48516c3b0ad7ef0 signed
shellter-v1.3.4 ec182dacc33504cdb702028f3f0eff97cc6175ce signed
shellter-v1.3.5 7475d7588fd5f9edd4cf00640e24c3c362211e8b signed
shellter-v1.3.6 f6d162ef8a48180b20b2087d47041053ac7bed5f signed
shellter-v1.3.7 07fd5358ae4a0a031bca066e7acf2f98ded8edcf signed
shellter-v1.3.8 7f8f2280ddfd00d6cb771eb1b26056a5e02f26ad signed
shellter-v1.3.9 2a1a9791f2b27b25ea3f4e0f19a70745b862f2bb signed
shellter-v1.3.10 c5fd14a725373b1c77a962d87710d492abe1aa0a signed
shellter-v2026.10.0 c43238e7125e34a8d03d7a1797b9e93f3aec2c23 signed
shellter-v2026.10.1 f8a831803d5d85bccc7818c7e79c57be61127483 signed
shellter-v2026.10.2 d4e21dbe4573f584295ce4778539358a57f64af3 signed
shellter-v2026.10.3 4c040de974e10d837cfeba72b1aab43e4785ccb9 signed
shellter-v2026.10.4 e59994cba5db5510837c109d80d4fc4ae5474e8d signed
shellter-v2026.10.5 3a6baa12feb678855a0585115d90870ef9039c61 signed
shellter-v2026.10.6 bdf44f572d0b3f8d5df96c4933db31eb1a567caa signed
shellter-v2026.10.7 5bd5158949d7131938b8e4f66f8dc83958a8b335 signed
shellter-v2026.10.8 28a8a5cb6fe40cf235741930be86ccd121b423d5 signed
shellter-v2026.10.9 e9f354f5990bed2b0eb80de25bc207b7c5352418 signed
shellter-v2026.11.0 99510979b29a661bdd298083403fd7df7f0ceb47 signed
shellter-v2026.11.1 a7a1aa007ae3d2d0cb273dfd895552e42e6657a3 signed
shellter-v2026.11.2 13c458bed968ef299fc896ec15cd489e2f3613af signed
shellter-v2026.11.3 19662582b3553140f7c50ba8217ca209e7b21542 signed
shellter-v2026.11.4 0fc5623c083af70f3344ecccb4f36f3e28e3d445 signed
shellter-v2026.11.5 6f72329297467ac65537737814439db7d5503339 signed
shellter-v2026.11.6 ec2e67355b0ccc6492e5cfaaa81dd63645a170f1 signed
shellter-v2026.11.7 eab8f4a19b195d2b8fa9fb31be51c8dc957bfbd1 signed
shellter-v2026.11.8 9c79cf2d7e249c42b327e2d12c45573fd2ffaf4c signed
shellter-v2026.11.9 370786133e44b4b18b02205f5bf0c8be54c15e0c signed
shellter-v2026.12.0 7babb293b177174ed1710a773875e0dd9e9e46dc signed
shellter-v2026.12.4 01ae196f0788f7b0433a30f044085eb2ef55800b signed
shellter-v2026.12.5 c79397f3de31895ba482a9ed05ee3d883ba662da signed
shellter-v2026.12.9 41c9eb1e88ec691bb8ea224cb207011ca1d849d3 signed
shellter-v2026.12.10 9e1d90db470ad624ebc80b7b4f49be4222d70b05 signed
shellter-v2026.12.11 06739ce1bbbd5b410784a02023dc81ccdfbea93e signed
shellter-v2027.1.0 05844d37af9108fb7748d1d9666f9fb6166f1004 signed
"
# who signs the releases (git allowed_signers format; utils/allowed_signers)
# and the fingerprint of that key (ssh-keygen -lf), which every signature
# check also compares: a new key changes both
RELEASE_SIGNER='136268860+y-o-o-z@users.noreply.github.com namespaces="git" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJmzPHTiL6dPEntggsVu9kJyAsY9KLaKNUW5kejyJOYS'
RELEASE_FINGERPRINT='SHA256:hF7dvX7vdTfqEsC9LHeujMoHf4NhWdqeBCvN6jXEDAw'
REPO_DEFAULT=https://github.com/y-o-o-z/erssi.git
# the release assets of the default repository: <base>/shellter-v<version>/<asset>
BINARY_BASE_DEFAULT=https://github.com/y-o-o-z/erssi/releases/download
# A fixed message signed once with a throwaway key (namespace erssi-probe):
# ssh-keygen proves it can check SSH signatures (-Y verify, OpenSSH 8.1+)
# by verifying it, before any signature of a release counts as bad
PROBE_KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIM+P2rYYHCSZZqWFSr5FeU+UzW+Pfou6WwVVY21luNSS'
PROBE_SIG='-----BEGIN SSH SIGNATURE-----
U1NIU0lHAAAAAQAAADMAAAALc3NoLWVkMjU1MTkAAAAgz4/athgcJJlmpYVKvkV5T5TNb4
9+i7pbBVVjbWW41JIAAAALZXJzc2ktcHJvYmUAAAAAAAAABnNoYTUxMgAAAFMAAAALc3No
LWVkMjU1MTkAAABAl/SNOpZPDqDX4lqGV2GRdxwlMh9vgV0ameb+vFBuDrre1SigohZndm
gEVGAHMwzYnHcHITvNK47wzKTJCfzdBw==
-----END SSH SIGNATURE-----'
MESON_PIP="meson==1.12.1"
# the oldest GLib the build takes (dependency('glib-2.0') in meson.build):
# checked before the build, so that an older one is named here and not
# by meson setup after the download
GLIB_MIN=2.70
NINJA_PIP="ninja==1.13.2"

usage() {
    cat <<'USAGE'
erssi Shellter Edition - install and update

  curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh
  sh shellter-install.sh [options]
  erssi --update | erssi --check-update

  --update       update to the newest signed release when its version is
                 newer than the installed one (also for an erssi installed
                 from a branch or a commit with --ref)
  --check        with --update: only report whether an update is available
  --porcelain    with --update --check: print one line for a program,
                 nothing else on stdout (see below)
  --summary      with --update --check --porcelain: the summary of a new
                 release after that line (see below)
  --prefix DIR   install here, an absolute path (default ~/.local/opt/erssi)
  --src DIR      source checkout used for building (default ~/.local/src/erssi)
  --ref REF      release tag, branch or full commit SHA (default: newest
                 verified release)
  --repo URL     git repository (default https://github.com/y-o-o-z/erssi.git)
  --no-test      skip the test suite
  --test         run the test suite (the default)
  --clean        remove the build directory afterwards (small disk quotas)
  --no-clean     keep the build directory (the default)
  --yes          as root: install the missing packages without asking
  --binary       install from the release's ready-made package only (the
                 default when there is one for this system); stop if none
  --source       always build from source (kept for erssi --update)
  --binary-base URL
                 where the packages are: a URL or a directory holding
                 shellter-vX.Y.Z/ (default: the GitHub releases)
  --keep N       old releases of a binary install kept besides the one in
                 use (default 2, from 1 to 9999: a running erssi needs the
                 one it was started from until /upgrade)
  --dry-run      check and show what would be done; change nothing
  --rollback     switch a binary install back to the previous release
  --uninstall    remove what this installer put into the prefix, and
                 ~/.local/bin/erssi; anything else there and ~/.erssi stay

  --doctor       check an installed erssi (version, MANIFEST, shared libraries,
                 PATH, leftover staging/lock dirs and ~/.erssi permissions);
                 changes nothing, exits 1 if any problem is found

  --backup [FILE]
                 put the erssi home (config, themes, scripts, E2E keyring,
                 keys, credentials) into FILE, a new .tar.gz (.tar.xz) of
                 mode 0600 (default ./erssi-backup-YYYYMMDD-HHMMSS.tar.gz);
                 it holds private keys and passwords: keep it private
  --with-logs    with --backup: take the IRC logs in logs/ too (left out
                 by default, but for the Mentions log)
  --encrypt      with --backup: encrypt the file with a passphrase (openssl,
                 AES-256, the key from the passphrase by PBKDF2), asked twice
                 on the terminal; FILE then ends in .tar.gz.enc (default
                 ./erssi-backup-YYYYMMDD-HHMMSS.tar.gz.enc). Without the
                 passphrase nobody can read it - nor restore it
  --passphrase-file FILE
                 with --backup --encrypt or --restore: the passphrase, the
                 first line of FILE (yours, readable by you only), instead
                 of asking; --restore knows an encrypted backup by itself
  --restore FILE restore the home from FILE: every entry is checked first,
                 the home is moved aside (<home>.before-restore-<time>) and
                 the backup moved into its place; refused while an erssi
                 runs on the home. --dry-run lists what would be restored
  --home DIR     the erssi home for --backup / --restore (default ~/.erssi)

What is verified: a recorded release (the default) is built only if its
tag is signed by the release key this script carries and points to the
commit it records; without ssh-keygen or git 2.34+ only the commit, with a
warning. Any other --ref is built unverified, with a warning. --update
takes only a newer release signed by the key of the installed copy. This
script itself is trusted as downloaded; to check it first, see "What the
installer verifies" in docs/shellter/install.md. A binary package is
installed only if SHA256SUMS of its release is signed by the release key
(namespace erssi-release), the package matches its sum there, and its
MANIFEST names that release, the commit this script records (on --update:
the commit of the signed tag), this platform and this system's perl.

--update --check --porcelain prints one line and changes nothing:
  update <installed> <newest>   a newer signed release (exit 0)
  current <installed>           none newer (exit 0)
  error <reason>                the check failed, e.g. no network (exit 1)
  unmanaged <reason>            another tool updates this erssi (exit 3)
With --summary, up to 3 more lines "summary <text>" may follow "update":
what the new release brings, from the message of its signed tag (the
paragraph after the title line), on lines of at most 200 bytes without
control characters; none when the tag has no such paragraph. Without
--summary the one line is all. The first line is always the one above. Wrong options exit 2 as always. The steps and
warnings go to stderr.

--src, --repo, --no-test/--test, --clean/--no-clean, --source (undone by
--binary), --binary-base and --keep are kept in
<prefix>/share/irssi/shellter-install.conf and used again by the next
install into the same prefix and by erssi --update, until given again.

As root the installer lists the system packages erssi needs and installs
them after you confirm; on a user account it lists them with the command
for the administrator. There a missing meson or ninja comes from pip, into
a venv next to the source directory (DIR.venv), as a ready-made wheel only:
where pip has none (ninja on FreeBSD), the package is asked for instead.

The prefix, the source directory and its venv must be yours, and only
you may write to them and to their parents; the directories above them
must be yours or root's. In a user namespace (rootless container, bwrap,
unshare) root's directories, like those of every user it does not map,
show as the overflow uid (65534), which may also be a user the namespace
maps (rootless podman's nobody):
  SHELLTER_INSTALL_TRUST_OVERFLOW_UID=1
                 count that uid as root's above the parent of --src and
                 of --prefix (so every unmapped user's directories there
                 are trusted, not only root's; never the parents, --src,
                 its venv or --prefix); does
                 nothing outside a user namespace or without /proc
USAGE
}

# an option that takes a value: present, not empty, not the next option
optval() {
    case "$2" in
        ''|-*) echo "shellter-install.sh: $1 needs a value, e.g. $1 $3 (--help)" >&2; exit 2 ;;
    esac
}

# ── output ───────────────────────────────────────────────────────────
# One line per step: "  [3/6] Building ........ ✓ 2m 04s". On a terminal
# the line shows a spinner and the time while the step runs. The symbols and
# the spinner are UTF-8 only when the locale is; otherwise ASCII ("ok").
utf8_locale() {
    cm=""
    have locale && cm=$(locale charmap 2>/dev/null) || cm=""
    if [ -n "$cm" ]; then
        case "$cm" in [Uu][Tt][Ff]-8|[Uu][Tt][Ff]8) return 0 ;; esac
        return 1
    fi
    # no locale command, or it printed nothing: the locale variables
    case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
        *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) return 0 ;;
    esac
    return 1
}
ui_init() {
    TTY=0
    if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
        TTY=1
        B=$(printf '\033[1m'); D=$(printf '\033[2m'); A=$(printf '\033[38;5;214m')
        R=$(printf '\033[38;5;203m'); G=$(printf '\033[38;5;71m'); N=$(printf '\033[0m')
        CR=$(printf '\r\033[K')
    else
        B='' D='' A='' R='' G='' N='' CR=''
    fi
    if utf8_locale; then
        UTF8=1 S_OK='✓' S_FAIL='✗' S_SEP='·' S_ARROW='→' S_SKIP='–' S_BUSY='…'
    else
        UTF8=0 S_OK=ok S_FAIL=failed S_SEP=- S_ARROW='->' S_SKIP=- S_BUSY=...
    fi
    STEP=0; STEPS=6; IN_STEP=0; STEP_TITLE=""; LOG=""
}
header() {   # what
    printf '\n  %s%serssi Shellter Edition%s %s%s %s%s\n\n' "$B" "$A" "$N" "$D" "$S_SEP" "$1" "$N"
}
field() { printf '  %s%-9s%s %s\n' "$D" "$1" "$N" "$2"; }
tilde() { case "$1" in "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;; *) printf '%s' "$1" ;; esac; }
# a path for a command the user copies: one shell word, ~/ kept outside the
# quotes so that it still expands
# shellcheck disable=SC2088 # a literal ~ for the user to copy
shell_path() {
    case "$1" in
        "$HOME"/*) printf "~/'%s'" "$(printf '%s' "${1#"$HOME"/}" | sed "s/'/'\\\\''/g")" ;;
        *) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
    esac
}
now() { date +%s; }
elapsed() {  # seconds -> "47s" / "2m 04s"
    if [ "$1" -lt 60 ]; then printf '%ds' "$1"; else printf '%dm %02ds' $(($1 / 60)) $(($1 % 60)); fi
}
step_line() {   # status text
    printf '%s  %s[%d/%d]%s %-20s %s' "$CR" "$D" "$STEP" "$STEPS" "$N" "$STEP_TITLE" "$1"
}
step() {   # title
    STEP=$((STEP + 1)); STEP_TITLE=$1; STEP_T0=$(now); IN_STEP=1
    [ "$TTY" = 1 ] && step_line "${D}${S_BUSY}${N}"
    return 0
}
done_() {   # detail
    step_line "${G}${S_OK}${N} ${D}$1${N}"; printf '\n'; IN_STEP=0
}
skip_() {   # detail
    step_line "${D}${S_SKIP} $1${N}"; printf '\n'; IN_STEP=0
}
warn() {   # shown under the step it belongs to
    if [ "$IN_STEP" = 1 ] && [ "$TTY" = 1 ]; then printf '%s' "$CR"; fi
    printf '        %s!%s %s\n' "$A" "$N" "$*"
    if [ "$IN_STEP" = 1 ] && [ "$TTY" = 1 ]; then step_line "${D}${S_BUSY}${N}"; fi
    return 0
}
die() {
    if [ "$IN_STEP" = 1 ]; then step_line "${R}${S_FAIL}${N}"; printf '\n'; IN_STEP=0; fi
    printf '\n  %serror:%s %s\n' "$R" "$N" "$*" >&2
    porcelain error "$*"
    exit 1
}
# fail SHORT LONG: die with LONG; --porcelain says only SHORT
fail() {
    PORCELAIN_WHY=$1; shift
    die "$*"
}
# --porcelain: the first line on the stdout of the installer (fd 3), once;
# "error" takes PORCELAIN_WHY when it is set, the message otherwise, on one
# line and at most 200 bytes
porcelain() {   # kind text
    [ "${PORCELAIN:-0}" = 1 ] && [ "${PORCELAIN_SAID:-0}" = 0 ] || return 0
    PORCELAIN_SAID=1
    k=$1; shift
    t=$*
    [ "$k" != error ] || [ -z "${PORCELAIN_WHY:-}" ] || t=$PORCELAIN_WHY
    t=$(printf '%s' "$t" | tr '\n\r\t' '   ' | cut -c1-200)
    printf '%s %s\n' "$k" "$t" >&3
}
die_log() {   # message - with the end of the build log
    if [ "$IN_STEP" = 1 ]; then step_line "${R}${S_FAIL}${N}"; printf '\n'; IN_STEP=0; fi
    printf '\n  %serror:%s %s\n\n' "$R" "$N" "$1" >&2
    tail -n 15 "$LOG" | sed 's/^/    /' >&2
    printf '\n  %sfull log: %s%s\n' "$D" "$LOG" "$N" >&2
    porcelain error "$1"
    exit 1
}
# --porcelain --summary, after "update": the summary lines of the release
# (RELEASE_SUMMARY). Only when asked: an erssi before 2026.10.9 that runs a
# newer installer takes exactly one line
porcelain_summary() {
    [ "${PORCELAIN:-0}" = 1 ] && [ "${SUMMARY:-0}" = 1 ] && [ -n "${RELEASE_SUMMARY:-}" ] || return 0
    printf '%s\n' "$RELEASE_SUMMARY" | sed 's/^/summary /' >&3
}
have() { command -v "$1" >/dev/null 2>&1; }
# 0 when the text files $1 and $2 are the same, byte for byte (text: no
# NUL). Not cmp: a minimal system (AlmaLinux, Rocky) has no diffutils
same_text() {
    [ -f "$1" ] && [ -f "$2" ] || return 1
    [ "$(wc -c < "$1")" = "$(wc -c < "$2")" ] || return 1
    # the dot keeps trailing line breaks from being stripped
    [ "$(cat "$1"; echo .)" = "$(cat "$2"; echo .)" ]
}
spinner_frame() {   # i
    if [ "$UTF8" = 1 ]; then
        case $(($1 % 10)) in
            0) printf '⠋' ;; 1) printf '⠙' ;; 2) printf '⠹' ;; 3) printf '⠸' ;; 4) printf '⠼' ;;
            5) printf '⠴' ;; 6) printf '⠦' ;; 7) printf '⠧' ;; 8) printf '⠇' ;; *) printf '⠏' ;;
        esac
    else
        case $(($1 % 4)) in
            0) printf '|' ;; 1) printf '/' ;; 2) printf '-' ;; *) printf '\134' ;;
        esac
    fi
}

# command >> log, with a spinner and the time on a terminal; returns its code
run_logged() {
    printf '\n$ %s\n' "$*" >> "$LOG"
    if [ "$TTY" = 0 ]; then
        "$@" >> "$LOG" 2>&1
        return
    fi
    "$@" >> "$LOG" 2>&1 &
    JOB=$!
    i=0
    while kill -0 "$JOB" 2>/dev/null; do
        step_line "$A$(spinner_frame "$i")$N $D$(elapsed $(($(now) - STEP_T0)))$N"
        i=$((i + 1))
        sleep 1
    done
    rc=0; wait "$JOB" || rc=$?
    JOB=""
    return "$rc"
}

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

# ── locks ────────────────────────────────────────────────────────────
# One installer at a time on a prefix ($PREFIX/.install.lock) and on a
# source directory ($SRC.lock): a directory, made in one step (mkdir),
# holding "pid host boot pidns" of the installer that holds it: its pid,
# uname -n, the kernel's boot id and its PID namespace (Linux /proc; "-"
# where there is none, as on FreeBSD). A lock whose installer is gone
# (kill -9, the OOM killer, a reboot) would otherwise stop every later
# erssi --update until someone removes it by hand, so it is taken over
# when it names this host and either an earlier boot (the boot id is the
# kernel's, the same in every container of it, so no process of that boot
# can still run) or this boot and this PID namespace with ps showing no
# such process. A pid says nothing across PID namespaces (a sandbox with
# its own, bwrap --unshare-pid, sees none of the host's processes), so a
# lock made in another one, of another host, or where boot or namespace
# cannot be told, is left alone and the message says why. So is a lock
# with nothing in it, whatever its age: installers before 2026.10.6 write
# no pid, and one of them may still be running a long source build. Only
# a <lock>.takeover with nothing in it, which only 2026.10.6 and later
# make (and fill at once), counts as left over once it is 10 minutes old.
# FreeBSD has neither file. Its kern.boottime is no boot id: it moves
# when the clock is stepped (ntpd after a boot with a wrong clock), and a
# moved one would make a running installer look like one of an earlier
# boot, so the boot stays "-". In place of the namespace it gives the jail
# state (security.jail.jailed): on the host ps sees every process, in a
# jail only that jail's, and two jails cannot be told apart, so a lock
# made in a jail, or seen from one, or where the state cannot be read, is
# never taken over.
lock_id() {   # "host boot pidns" of this installer
    if [ "$(uname -s 2>/dev/null)" = FreeBSD ]; then
        lb=-
        # sysctl is in /sbin, which a user's PATH may lack (cron's is
        # /usr/bin:/bin): without it every lock would count as unknown
        sc=sysctl; have sysctl || sc=/sbin/sysctl
        case "$("$sc" -n security.jail.jailed 2>/dev/null)" in
            0) lns=host ;; 1) lns=jail ;; *) lns=unknown ;;
        esac
    else
        lb=$(cat "${SHELLTER_PROC:-/proc}/sys/kernel/random/boot_id" 2>/dev/null) || lb=""
        lns=$(readlink "${SHELLTER_PROC:-/proc}/self/ns/pid" 2>/dev/null) || lns=""
        case "$lb" in ''|*[!0-9a-f-]*) lb=- ;; esac
        case "$lns" in pid:\[[0-9]*\]) ;; *) lns=- ;; esac
    fi
    printf '%s %s %s\n' "$(uname -n 2>/dev/null || echo unknown)" "$lb" "$lns"
}
# 0 when the installer that holds lock $1 is gone; LOCK_SEEN what the
# lock held, LOCK_WHY why it is not taken over, when that is not plain
lock_stale() {   # dir [takeover]
    LOCK_WHY=""
    LOCK_SEEN=$(cat "$1/pid" 2>/dev/null) || LOCK_SEEN=""
    if [ -z "$LOCK_SEEN" ]; then
        # a .takeover with nothing in it: its installer was stopped between
        # its mkdir and its pid line, a moment later; one that old is left
        # over. A lock with nothing in it may be an older installer's that
        # still runs (they write no pid): never taken over
        if [ "${2:-}" = takeover ] && lock_old "$1"; then return 0; fi
        LOCK_WHY="made by an installer that wrote no pid into it (one before 2026.10.6, or one that has only just made it), so whether it still runs cannot be told"
        return 1
    fi
    # shellcheck disable=SC2086 # the fields of the lock
    set -- $LOCK_SEEN
    lp=${1:-} lh=${2:-} lb=${3:--} lns=${4:--}
    case "$lp" in ''|*[!0-9]*) return 1 ;; esac
    # shellcheck disable=SC2046 # the fields of this installer
    set -- $(lock_id)
    [ "$lh" = "$1" ] || { LOCK_WHY="made on $lh"; return 1; }
    if [ "$lb" != "$2" ]; then
        if [ "$lb" = - ] || [ "$2" = - ]; then
            LOCK_WHY="made where this installer cannot tell whether its process still runs"
            return 1
        fi
        # made before this system last started: its installer is gone
        return 0
    fi
    case " $lns $3 " in
        *" jail "*|*" unknown "*)
            LOCK_WHY="made where this installer cannot tell whether its process still runs (a FreeBSD jail sees only its own processes)"
            return 1 ;;
    esac
    if [ "$lns" != "$3" ]; then
        if [ "$lns" = - ] || [ "$3" = - ]; then
            LOCK_WHY="made where this installer cannot tell whether its process still runs"
        else
            LOCK_WHY="made in another PID namespace (a container or a sandbox), whose processes this installer cannot see"
        fi
        return 1
    fi
    # that pid is this installer (same boot and namespace): the holder is gone
    [ "$lp" != "$$" ] || return 0
    # a ps that cannot see this installer (no /proc) tells nothing
    have ps && ps -p "$$" > /dev/null 2>&1 || return 1
    ! ps -p "$lp" > /dev/null 2>&1
}
# 0 when the directory $1 was last changed more than 10 minutes ago
# (find -mmin: GNU, BSD and busybox find; without it, never)
lock_old() {
    [ -n "$(find "$1" -prune -mmin +10 2>/dev/null)" ]
}
# The lock made, with its pid line, right after its mkdir; written to a
# temporary name and renamed, so that it is never read half-written
lock_mark() {
    if ! { printf '%s %s\n' "$$" "$(lock_id)" > "$1/pid.$$" && mv -f "$1/pid.$$" "$1/pid"; } 2>/dev/null; then
        rm -f "$1/pid.$$"
    fi
    return 0
}
lock_take() {   # dir -> 0 when this installer holds it now
    LOCK_WHY=""
    if mkdir "$1" 2>/dev/null; then lock_mark "$1"; return 0; fi
    lock_stale "$1" || return 1
    # One takeover at a time ($1.takeover, made in one step, with the pid
    # line of the installer in it): checked again under it, the stale lock
    # is removed and made anew, so no other installer can move or take the
    # lock in between, and the new one always carries its pid. Between the
    # removal and the mkdir another installer may make it first; then this
    # one is the one that waits.
    if ! mkdir "$1.takeover" 2>/dev/null; then
        # left by an installer stopped inside its takeover: removed under
        # the same rules as a lock, checked again right before
        if lock_stale "$1.takeover" takeover && lock_stale "$1.takeover" takeover; then
            rm -rf "$1.takeover"
        fi
        if ! mkdir "$1.takeover" 2>/dev/null; then
            LOCK_WHY="being taken over by another installer (if that is stuck too, remove $1.takeover as well)"
            return 1
        fi
    fi
    lock_mark "$1.takeover"
    if ! lock_stale "$1"; then lock_drop "$1.takeover"; return 1; fi
    rm -rf "$1"
    if ! mkdir "$1" 2>/dev/null; then lock_drop "$1.takeover"; return 1; fi
    lock_mark "$1"
    lock_drop "$1.takeover"
    return 0
}
# what to say when lock $1 of $2 cannot be taken (LOCK_WHY from lock_take)
lock_busy() {
    printf 'another installer is using %s%s (if not, remove %s)' "$2" "${LOCK_WHY:+ - the lock was $LOCK_WHY}" "$1"
}
lock_drop() {   # dir: a lock this installer holds
    rm -f "$1/pid" "$1/pid.$$"
    rmdir "$1" 2>/dev/null
    return 0
}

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

# ── backup and restore of the erssi home ─────────────────────────────
# --backup [FILE] puts the home (--home, default ~/.erssi) into one tar
# (gzip; xz for a FILE ending in .tar.xz or .txz) of the layout
#   erssi-backup-YYYYMMDD-HHMMSS/MANIFEST
#   erssi-backup-YYYYMMDD-HHMMSS/home/...
# that holds regular files and directories only. A symbolic link of the
# home that points to a file or directory of the home is not stored as a
# link but as a line of the MANIFEST ("l<TAB>path<TAB>target", the target
# relative, made of ../ first and names after, through no other link); one
# that points out of the home is followed and stored as what it points to.
# Left out: the image cache, the /upgrade session, lock files, sockets,
# FIFOs and devices, and - without --with-logs - logs/ (except the
# Mentions log, logs/mentions.log) and the debug logs.
#
# --restore FILE checks every entry before anything is unpacked (only
# regular files and directories, all below the one top directory, no
# absolute name and no ..), unpacks it into a new directory next to the
# home, checks the tree against its MANIFEST, makes the links of the
# MANIFEST after checking each, sets the modes (0700 directories, 0600
# files, 0700 files that were executable) and only then moves the home
# aside (<home>.before-restore-<time>) and the new one into its place, by
# one rename each. It refuses while an erssi runs on the home: the
# shared lock every erssi from 2026.10.7 on holds on <home>/erssi.lock,
# and an erssi process of this user that names this home (an older erssi
# holds no lock).

BK_FORMAT=1

bk_line() { printf '  %s\n' "$*"; }
bk_size() {   # bytes -> "12 KB", "3.4 MB"
    awk -v b="$1" 'BEGIN {
        if (b < 1024) printf "%d bytes", b
        else if (b < 1048576) printf "%d KB", (b + 1023) / 1024
        else if (b < 1073741824) printf "%.1f MB", b / 1048576
        else printf "%.1f GB", b / 1073741824 }'
}
bk_bytes() { wc -c < "$1" | tr -d ' '; }
# a name the archive listings show as it is: no control character (a line
# break would split the lists) and no backslash (GNU tar shows escapes)
bk_name_ok() {
    case "$1" in *[[:cntrl:]]*|*\\*) return 1 ;; esac
    return 0
}
# dir target -> target relative to the home, as text (no link followed);
# fails when it leaves the home, prints nothing for the home itself
bk_norm() {
    printf '%s\n' "$1/$2" | awk '{
        n = split($0, c, "/"); k = 0
        for (i = 1; i <= n; i++) {
            if (c[i] == "" || c[i] == ".") continue
            if (c[i] == "..") { if (k == 0) exit 1; k--; continue }
            o[++k] = c[i]
        }
        s = ""; for (i = 1; i <= k; i++) s = s (i > 1 ? "/" : "") o[i]
        print s }'
}
# from-dir to -> the link text from from-dir to to (both relative to the
# home): ../ for each directory not in common, then the rest of to
bk_rel() {
    awk -v f="$1" -v t="$2" 'BEGIN {
        n = split(f, a, "/"); m = split(t, b, "/")
        i = 1; while (i <= n && i < m && a[i] == b[i]) i++
        s = ""; for (j = i; j <= n; j++) s = s "../"
        for (j = i; j <= m; j++) s = s b[j] (j < m ? "/" : "")
        print s }'
}
bk_dir_of() { case "$1" in */*) printf '%s' "${1%/*}" ;; esac; }
# 0 when no component of the home-relative path is a symbolic link
bk_no_link_in() {
    q="" rest=$1
    while [ -n "$rest" ]; do
        c=${rest%%/*}
        case "$rest" in */*) rest=${rest#*/} ;; *) rest="" ;; esac
        q=${q:+$q/}$c
        [ ! -L "$BK_ROOT/$q" ] || return 1
    done
    return 0
}
# what is left out by its place: image cache always, logs/ without
# --with-logs (but the Mentions log)
bk_excluded() {
    case "$1" in
        image_cache|image_cache/*) return 0 ;;
        logs/mentions.log) return 1 ;;
        logs/*) [ "$BK_LOGS" = 0 ] && return 0 ;;
    esac
    return 1
}
# what is left out by its name: 0 and the reason on stdout
bk_skipped_name() {
    case "$1" in
        session) echo "the /upgrade session" ; return 0 ;;
        *.lock) echo "a lock file"; return 0 ;;
        sidepanels.log|image-preview-debug.log|resize-*.log)
            [ "$BK_LOGS" = 1 ] || { echo "a debug log"; return 0; } ;;
    esac
    return 1
}
bk_note() { printf '%s\n' "$*" >> "$BK_WORK/notes"; }

# a regular file of the home (or one a link out of it points to) at path p
bk_add_file() {
    [ -r "$BK_ROOT/$1" ] || die "cannot read $(tilde "$BK_ROOT/$1") - nothing was written"
    sz=$(bk_bytes "$BK_ROOT/$1") || die "cannot read $(tilde "$BK_ROOT/$1") - nothing was written"
    ln -s "$BK_ROOT/$1" "$BK_STAGE/$1" || die "cannot stage $1"
    printf 'f\t%s\t%s\n' "$sz" "$1" >> "$BK_WORK/entries"
}

# the home-relative path p of one entry found below the home
bk_entry() {
    p=$1
    bk_name_ok "$p" ||
        die "cannot back up a name with a line break, another control character or a backslash: $(tilde "$BK_ROOT")/$p - rename it"
    if bk_excluded "$p"; then return 0; fi
    if why=$(bk_skipped_name "$p"); then
        [ "$why" = "a lock file" ] || bk_note "left out: $p ($why)"
        return 0
    fi
    f=$BK_ROOT/$p
    if [ -L "$f" ]; then
        t=$(readlink "$f") || t=""
        if [ ! -e "$f" ]; then
            bk_note "left out: $p (a link to ${t:-?} that leads nowhere)"
            return 0
        fi
        r="" internal=0
        case "$t" in
            "$BK_ROOT"/*) if r=$(bk_norm "" "${t#"$BK_ROOT"/}") && [ -n "$r" ]; then internal=1; fi ;;
            "$BK_PHYS"/*) if r=$(bk_norm "" "${t#"$BK_PHYS"/}") && [ -n "$r" ]; then internal=1; fi ;;
            /*) ;;
            *) if r=$(bk_norm "$(bk_dir_of "$p")" "$t") && [ -n "$r" ]; then internal=1; fi ;;
        esac
        if [ "$internal" = 0 ] && [ -d "$f" ]; then
            # a directory of the home under another name
            ph=$(cd -P "$f" 2>/dev/null && pwd) || ph=""
            case "$ph" in "$BK_PHYS"/*) r=${ph#"$BK_PHYS"/}; internal=1 ;; esac
            if [ "$ph" = "$BK_PHYS" ]; then bk_note "left out: $p (a link to the home itself)"; return 0; fi
            case "$BK_PHYS" in "$ph"/*) bk_note "left out: $p (a link to a directory that holds the home)"; return 0 ;; esac
        fi
        if [ "$internal" = 1 ] && [ -n "$r" ] && bk_no_link_in "$r"; then
            if bk_excluded "$r" || bk_skipped_name "$r" >/dev/null; then
                bk_note "left out: $p (a link to $r, which is left out)"
                return 0
            fi
            printf 'l\t%s\t%s\t%s\n' "$p" "$(bk_rel "$(bk_dir_of "$p")" "$r")" "$r" >> "$BK_WORK/links"
            return 0
        fi
        # out of the home (or through another link): what it points to;
        # what is not the user's to read is left out, not the backup
        if { [ -d "$f" ] && { [ ! -r "$f" ] || [ ! -x "$f" ]; }; } || { [ -f "$f" ] && [ ! -r "$f" ]; }; then
            bk_note "left out: $p (a link to ${t:-?}, which cannot be read)"
            return 0
        fi
        if [ -d "$f" ]; then
            ph=$(cd -P "$f" 2>/dev/null && pwd) || ph=""
            if [ -z "$ph" ] || grep -qxF "$ph" "$BK_WORK/visited" 2>/dev/null; then
                bk_note "left out: $p (a link to a directory already in the backup)"
                return 0
            fi
            printf '%s\n' "$ph" >> "$BK_WORK/visited"
            mkdir "$BK_STAGE/$p" || die "cannot stage $p"
            printf 'd\t%s\n' "$p" >> "$BK_WORK/entries"
            bk_note "followed: $p -> $t (stored as a directory)"
            bk_walk "$p"
        elif [ -f "$f" ]; then
            bk_add_file "$p"
            bk_note "followed: $p -> $t (stored as a file)"
        else
            bk_note "left out: $p (a link to something that is neither a file nor a directory)"
        fi
    elif [ "$BK_OUT" = 1 ] && { { [ -d "$f" ] && { [ ! -r "$f" ] || [ ! -x "$f" ]; }; } || { [ -f "$f" ] && [ ! -r "$f" ]; }; }; then
        # below a link out of the home: someone else's
        bk_note "left out: $p (cannot be read)"
    elif [ -d "$f" ]; then
        mkdir "$BK_STAGE/$p" || die "cannot stage $p"
        printf 'd\t%s\n' "$p" >> "$BK_WORK/entries"
    elif [ -f "$f" ]; then
        bk_add_file "$p"
    elif [ -S "$f" ]; then
        : # a socket (fe_web_socket) belongs to the erssi that made it
    else
        bk_note "left out: $p (neither a file nor a directory)"
    fi
}

# true when find's errors in file $1 are all "Permission denied"; the
# others go to stderr
bk_only_denied() {
    [ -s "$1" ] || return 1
    ! grep -v ': Permission denied$' "$1" >&2
}

# the entries below the home-relative directory $1 ("" for the home), in
# a subshell of their own: a link out of the home recurses into it
bk_walk() {
    (
        # a list of its own for each level: $$ is the same in every subshell
        BK_DEPTH=$((BK_DEPTH + 1))
        # below a link out of the home ($1 is set only there): what cannot
        # be read is someone else's, and is left out
        BK_OUT=0
        [ -z "$1" ] || BK_OUT=1
        lst=$BK_WORK/list.$BK_DEPTH
        d=$BK_ROOT${1:+/$1}
        cd "$d" || die "cannot enter $(tilde "$d")"
        # what is left out by its place is not even looked at (logs can be
        # many files); logs/mentions.log is added on its own below
        if [ -z "$1" ] && [ "$BK_LOGS" = 0 ]; then
            find . \( -path ./image_cache -o -path ./logs \) -prune -o -print
        elif [ -z "$1" ]; then
            find . -path ./image_cache -prune -o -print
        else
            # a directory it cannot enter is listed, and left out below;
            # any other error stops the backup
            find . -print 2> "$lst.err" || bk_only_denied "$lst.err"
        fi > "$lst" || die "cannot list $(tilde "$d")"
        rm -f "$lst.err"
        while IFS= read -r x; do
            [ "$x" != . ] || continue
            x=${x#./}
            bk_entry "${1:+$1/}$x"
        done < "$lst"
        rm -f "$lst"
        if [ -z "$1" ] && [ "$BK_LOGS" = 0 ] && { [ -f logs/mentions.log ] || [ -L logs/mentions.log ]; }; then
            if [ -d logs ] && [ ! -L logs ]; then
                [ -d "$BK_STAGE/logs" ] || { mkdir "$BK_STAGE/logs"; printf 'd\t%s\n' logs >> "$BK_WORK/entries"; }
                bk_entry logs/mentions.log
            else
                bk_note "left out: logs/mentions.log (logs is a link; --with-logs takes it)"
            fi
        fi
    ) || exit 1
}

# ── encrypted backups (--encrypt) ──
# openssl enc, AES-256-CBC with a key made from the passphrase by PBKDF2
# (salted, 600000 rounds of SHA-256): the "Salted__" format every OpenSSL
# from 1.1.1 reads. CBC itself does not tell a damaged file: gzip's and
# xz's checksums of the archive inside do, and every entry is then checked
# as in any backup. The passphrase never goes on a command line: printf is
# a builtin, and openssl reads it from its stdin.
BK_ITER=600000
bk_openssl_ok() {
    have openssl || bk_fail "openssl is not installed - it is needed for an encrypted backup"
    openssl enc -help 2>&1 | grep -q pbkdf2 ||
        bk_fail "this openssl has no -pbkdf2 (older than OpenSSL 1.1.1) - it cannot read or write an encrypted backup"
}
# the passphrase into BK_PASS: from --passphrase-file (the first line of a
# file only the user can read), else asked on the terminal (twice when
# $1 is "new"). Neither BK_PASS nor again is ever exported (unset at the
# start)
bk_read_pass() {
    if [ -n "$BK_PASSFILE" ]; then
        if [ ! -f "$BK_PASSFILE" ] || [ -L "$BK_PASSFILE" ]; then
            bk_fail "the passphrase file $(tilde "$BK_PASSFILE") is not a regular file"
        fi
        [ "$(owner "$BK_PASSFILE")" = "$(id -u)" ] ||
            bk_fail "the passphrase file $(tilde "$BK_PASSFILE") is not yours"
        # read or written by others: they would know the passphrase, or put
        # one of theirs in it. ./ first: find takes a name like ! for an
        # expression
        case "$BK_PASSFILE" in /*) pf=$BK_PASSFILE ;; *) pf=./$BK_PASSFILE ;; esac
        open=$(find "$pf" -prune \( -perm -040 -o -perm -004 -o -perm -020 -o -perm -002 \) -print) ||
            bk_fail "cannot check the passphrase file $(tilde "$BK_PASSFILE")"
        [ -z "$open" ] || bk_fail "others can read or write the passphrase file $(tilde "$BK_PASSFILE") - chmod 600 it"
        BK_PASS=""
        IFS= read -r BK_PASS < "$BK_PASSFILE" || [ -n "$BK_PASS" ] || BK_PASS=""
    elif [ -t 0 ]; then
        # ^C at the prompt: the terminal echoes again, then the usual exit
        trap 'stty echo 2>/dev/null; '"$INT_TRAP" HUP INT TERM
        # no echo from before the first prompt to after the last read:
        # what is typed as soon as a prompt shows, or ahead of the next
        # one, is not echoed either
        stty -echo 2>/dev/null; printf '  Passphrase: ' >&2
        IFS= read -r BK_PASS || BK_PASS=""
        printf '\n' >&2
        if [ "${1:-}" = new ] && [ -n "$BK_PASS" ]; then
            printf '  The same again: ' >&2
            IFS= read -r again || again=""
            printf '\n' >&2
        fi
        stty echo 2>/dev/null
        if [ "${1:-}" = new ] && [ -n "$BK_PASS" ]; then
            [ "$again" = "$BK_PASS" ] || bk_fail "the two passphrases differ"
            again=""
        fi
        # shellcheck disable=SC2064 # INT_TRAP's text is the handler
        trap "$INT_TRAP" HUP INT TERM
    else
        bk_fail "an encrypted backup needs its passphrase: run it in a terminal, or give --passphrase-file FILE (a file only you can read)"
    fi
    [ -n "$BK_PASS" ] || bk_fail "the passphrase is empty"
    # openssl -pass reads at most 1023 bytes of it (LC_ALL=C: ${#} counts
    # bytes): a longer one would quietly be its start only
    [ "${#BK_PASS}" -le 1023 ] ||
        bk_fail "the passphrase is longer than 1023 bytes - openssl would use only its start"
}

do_backup() {
    umask 077
    # every tool byte by byte, and tar's messages untranslated (they are
    # read); the output keeps the symbols chosen for the locale
    LC_ALL=C; export LC_ALL
    [ -d "$BK_HOME" ] || die "there is no erssi home $(tilde "$BK_HOME") to back up"
    BK_ROOT=$(cd "$BK_HOME" && pwd) || die "cannot enter $(tilde "$BK_HOME")"
    BK_PHYS=$(cd -P "$BK_HOME" && pwd) || die "cannot enter $(tilde "$BK_HOME")"
    stamp=$(date +%Y%m%d-%H%M%S)
    if [ -z "$BK_FILE" ]; then
        dir=$(pwd -P)
        case "$dir/" in "$BK_PHYS"/*) dir=$HOME ;; esac
        [ -w "$dir" ] || dir=$HOME
        BK_FILE=$dir/erssi-backup-$stamp.tar.gz
        [ "$BK_ENCRYPT" = 0 ] || BK_FILE=$BK_FILE.enc
    fi
    if [ "$BK_ENCRYPT" = 1 ]; then
        case "$BK_FILE" in
            *.tar.gz.enc|*.tgz.enc) BK_COMP=gzip ;;
            *.tar.xz.enc|*.txz.enc) BK_COMP=xz; have xz || die "xz is not installed - use a FILE ending in .tar.gz.enc" ;;
            *) die "an encrypted backup's name must end in .tar.gz.enc (or .tar.xz.enc): $BK_FILE" ;;
        esac
    else
        case "$BK_FILE" in
            *.tar.gz|*.tgz) BK_COMP=gzip ;;
            *.tar.xz|*.txz) BK_COMP=xz; have xz || die "xz is not installed - use a FILE ending in .tar.gz" ;;
            *.enc) die "a name ending in .enc is for an encrypted backup - add --encrypt: $BK_FILE" ;;
            *) die "the backup file must end in .tar.gz (or .tar.xz): $BK_FILE" ;;
        esac
    fi
    have "$BK_COMP" || die "$BK_COMP is not installed"
    case "$BK_FILE" in /*) ;; *) BK_FILE=$(pwd)/$BK_FILE ;; esac
    if [ -e "$BK_FILE" ] || [ -L "$BK_FILE" ]; then
        die "$(tilde "$BK_FILE") exists - refusing to overwrite it; name another file"
    fi
    fdir=$(bk_dir_of "$BK_FILE"); [ -n "$fdir" ] || fdir=/
    fphys=$(cd -P "$fdir" 2>/dev/null && pwd) || die "there is no directory $fdir for the backup"
    case "$fphys/" in
        "$BK_PHYS"/*) die "the backup file would be inside the home it backs up - put it elsewhere, e.g. ~/erssi-backup-$stamp.tar.gz" ;;
    esac

    if [ "$BK_ENCRYPT" = 1 ]; then
        bk_openssl_ok
        bk_read_pass new
    fi

    header "backup"
    field "home" "$(tilde "$BK_ROOT")"
    field "file" "$(tilde "$BK_FILE")"
    [ -z "$BK_ERSSI_V" ] || field "erssi" "$BK_ERSSI_V"
    printf '\n'

    BK_WORK=$(mktemp -d "${TMPDIR:-/tmp}/erssi-backup.XXXXXX") || die "cannot create a temporary directory"
    BK_TMPF=""
    trap 'rm -rf "$BK_WORK"; [ -z "$BK_TMPF" ] || rm -f "$BK_TMPF"; [ -z "$BK_TMPE" ] || rm -f "$BK_TMPE"' EXIT
    BK_TOP=erssi-backup-$stamp
    BK_STAGE=$BK_WORK/$BK_TOP/home
    mkdir -p "$BK_STAGE" || die "cannot create a temporary directory"
    : > "$BK_WORK/entries"; : > "$BK_WORK/links"; : > "$BK_WORK/notes"
    printf '%s\n' "$BK_PHYS" > "$BK_WORK/visited"

    STEP=0 STEPS=2
    step "Collecting"
    bk_walk ""
    # a link whose target did not make it into the backup is left out
    : > "$BK_WORK/links.ok"
    while IFS="$(printf '\t')" read -r k p t r; do
        if [ -e "$BK_STAGE/$r" ] || [ -L "$BK_STAGE/$r" ]; then
            printf 'l\t%s\t%s\n' "$p" "$t" >> "$BK_WORK/links.ok"
        else
            bk_note "left out: $p (a link to $r, which is not in the backup)"
        fi
    done < "$BK_WORK/links"
    nf=$(awk -F '\t' '$1 == "f"' "$BK_WORK/entries" | wc -l | tr -d ' ')
    nd=$(awk -F '\t' '$1 == "d"' "$BK_WORK/entries" | wc -l | tr -d ' ')
    nl=$(wc -l < "$BK_WORK/links.ok" | tr -d ' ')
    total=$(awk -F '\t' '$1 == "f" { s += $2 } END { printf "%d", s }' "$BK_WORK/entries")
    # what is left out by its place, by size
    logs_note=""
    if [ "$BK_LOGS" = 0 ] && [ -d "$BK_ROOT/logs" ]; then
        lk=$(du -sk "$BK_ROOT/logs" 2>/dev/null | awk '{print $1}') || lk=0
        mk=0
        [ ! -f "$BK_ROOT/logs/mentions.log" ] || mk=$(du -k "$BK_ROOT/logs/mentions.log" | awk '{print $1}')
        lb=$(( (${lk:-0} - ${mk:-0}) * 1024 ))
        [ "$lb" -ge 0 ] || lb=0
        ln_=$(find "$BK_ROOT/logs/" -type f ! -path "$BK_ROOT/logs/mentions.log" 2>/dev/null | wc -l | tr -d ' ')
        if [ "$ln_" -gt 0 ]; then
            logs_note="IRC logs left out: logs/, $(bk_size "$lb") in $ln_ file(s) (--with-logs takes them)"
        fi
    fi
    cache_note=""
    if [ -d "$BK_ROOT/image_cache" ]; then
        ck=$(du -sk "$BK_ROOT/image_cache" 2>/dev/null | awk '{print $1}') || ck=0
        cache_note="left out: image_cache/, $(bk_size $((${ck:-0} * 1024))) (a cache, made again)"
    fi
    done_ "$nf files $S_SEP $(bk_size "$total")"
    while IFS= read -r n; do warn "$n"; done < "$BK_WORK/notes"
    [ -z "$logs_note" ] || warn "$logs_note"
    [ -z "$cache_note" ] || warn "$cache_note"
    if [ -n "$BK_CONFIG" ]; then
        case "$BK_CONFIG" in
            "$BK_ROOT"/*|"$BK_PHYS"/*) ;;
            *) warn "--config $(tilde "$BK_CONFIG") is outside the home and not in the backup: copy it yourself" ;;
        esac
    fi

    # the MANIFEST: what it is, where it came from, and every entry
    {
        printf 'erssi-backup %s\n' "$BK_FORMAT"
        printf 'version %s\n' "${BK_ERSSI_V:-unknown}"
        printf 'created %s\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        printf 'home %s\n' "$(tilde "$BK_ROOT")"
        if [ "$BK_LOGS" = 1 ]; then printf 'logs included\n'; else printf 'logs excluded\n'; fi
        printf 'files %s\n' "$nf"
        awk -F '\t' '$1 == "d"' "$BK_WORK/entries" | LC_ALL=C sort -t "$(printf '\t')" -k 2
        awk -F '\t' '$1 == "f"' "$BK_WORK/entries" | LC_ALL=C sort -t "$(printf '\t')" -k 3
        LC_ALL=C sort "$BK_WORK/links.ok"
    } > "$BK_WORK/$BK_TOP/MANIFEST" || die "cannot write the MANIFEST"

    if [ "$DRY_RUN" = 1 ]; then
        step "Writing"
        skip_ "dry run"
        printf '\n  Dry run - nothing was written. The backup would hold %s files, %s directories and %s links:\n\n' "$nf" "$nd" "$nl"
        awk -F '\t' '$1 == "d" { print "    " $2 "/" } $1 == "f" { print "    " $3 } $1 == "l" { print "    " $2 " -> " $3 }' "$BK_WORK/$BK_TOP/MANIFEST"
        printf '\n'
        exit 0
    fi

    step "Writing"
    # a new file of mode 0600 next to FILE, linked to FILE only once it is
    # complete: FILE is never half written, never readable by others, and
    # an existing one is never replaced (ln fails)
    # encrypted: the archive in the clear only in the private work
    # directory, never next to the file (a synced or shared folder)
    if [ "$BK_ENCRYPT" = 1 ]; then
        BK_TMPF=$BK_WORK/plain
        : > "$BK_TMPF" || die "cannot create a file in $BK_WORK"
    else
        BK_TMPF=$(mktemp "$fphys/.erssi-backup.XXXXXX") || die "cannot create a file in $fdir"
    fi
    chmod 600 "$BK_TMPF"
    # tar -h stores what the staged links point to: the files of the home.
    # One file under two names (a hard link, or two links to one file)
    # would be stored once and then as a hard link, which --restore
    # refuses: every name after the first gets a copy of its own. Found by
    # the inode (ls -i), not from a tar listing, whose words are translated
    (cd "$BK_STAGE" && find . -type l -exec ls -i -L -d {} +) > "$BK_WORK/inodes" ||
        die "cannot read the files to back up - nothing was written"
    awk '{ i = $1; sub(/^ *[0-9]+ /, ""); if (seen[i]++) print substr($0, 3) }' "$BK_WORK/inodes" > "$BK_WORK/hard"
    while IFS= read -r h; do
        rm -f "$BK_STAGE/$h"
        cp "$BK_ROOT/$h" "$BK_STAGE/$h" || die "cannot copy $(tilde "$BK_ROOT/$h") - nothing was written"
    done < "$BK_WORK/hard"
    rc=0
    { (cd "$BK_WORK" && tar -c -h -f - "$BK_TOP") 2> "$BK_WORK/tar.err"; echo $? > "$BK_WORK/tar.rc"; } |
        "$BK_COMP" -c > "$BK_TMPF" || rc=$?
    trc=$(cat "$BK_WORK/tar.rc" 2>/dev/null) || trc=1
    # GNU tar exits 1 when a file changed while it was read (a log erssi
    # writes to): the archive is complete, with that file as it was at the
    # moment. Only then; any other message stays an error. (FreeBSD's tar
    # stores a growing file as it was when it began reading it, silently.)
    changed=""
    if [ "$trc" = 1 ] && [ "$rc" = 0 ] && [ -s "$BK_WORK/tar.err" ] &&
            ! grep -qv ': file changed as we read it$' "$BK_WORK/tar.err"; then
        changed=$(sed -e 's/^[^:]*: //' -e 's/: file changed as we read it$//' -e "s|^$BK_TOP/home/||" "$BK_WORK/tar.err")
        trc=0
    fi
    if [ "$trc" != 0 ] || [ "$rc" != 0 ]; then
        sed 's/^/        /' "$BK_WORK/tar.err" >&2
        die "writing the backup failed (a file went away while it was read? run it again) - nothing was written"
    fi
    if [ -n "$changed" ]; then
        printf '%s\n' "$changed" | while IFS= read -r c; do
            warn "$c changed while it was read: the backup has it as it was at that moment"
        done
    fi
    # what --restore will check, checked now: a backup that would be
    # refused on the new box is not written at all
    if ! bk_check_archive "$BK_TMPF"; then
        die "the backup does not pass the checks of --restore: $BK_WHY - nothing was written (report it)"
    fi
    if [ "$BK_ENCRYPT" = 1 ]; then
        BK_TMPE=$(mktemp "$fphys/.erssi-backup.XXXXXX") || die "cannot create a file in $fdir"
        chmod 600 "$BK_TMPE"
        printf '%s' "$BK_PASS" | openssl enc -e -aes-256-cbc -pbkdf2 -iter "$BK_ITER" -md sha256 -salt \
            -pass stdin -in "$BK_TMPF" -out "$BK_TMPE" 2> "$BK_WORK/enc.err" ||
            die "encrypting the backup failed ($(head -n 1 "$BK_WORK/enc.err")) - nothing was written"
        # it opens again with the same passphrase, to the same archive:
        # openssl's own status too (a bad last block can fail it after the
        # whole archive came out)
        orc=1
        { printf '%s' "$BK_PASS" | openssl enc -d -aes-256-cbc -pbkdf2 -iter "$BK_ITER" -md sha256 \
            -pass stdin -in "$BK_TMPE" 2>/dev/null; echo $? > "$BK_WORK/dec.rc"; } | "$BK_COMP" -t 2>/dev/null &&
            orc=$(cat "$BK_WORK/dec.rc" 2>/dev/null) || orc=1
        [ "$orc" = 0 ] || die "the encrypted backup does not open again - nothing was written (report it)"
        rm -f "$BK_TMPF"; BK_TMPF=$BK_TMPE; BK_TMPE=""
    fi
    if ! ln "$BK_TMPF" "$BK_FILE" 2>/dev/null; then
        if [ -e "$BK_FILE" ] || [ -L "$BK_FILE" ]; then
            die "$(tilde "$BK_FILE") appeared meanwhile - refusing to overwrite it"
        fi
        # a file system without hard links
        mv "$BK_TMPF" "$BK_FILE" || die "cannot write $(tilde "$BK_FILE")"
    fi
    rm -f "$BK_TMPF"; BK_TMPF=""
    if [ "$BK_ENCRYPT" = 1 ]; then
        done_ "$(bk_size "$(bk_bytes "$BK_FILE")") $S_SEP $BK_COMP $S_SEP encrypted $S_SEP mode 0600"
        printf '\n  %s%sEncrypted with your passphrase.%s Without it this file cannot be read -\n' "$B" "$A" "$N"
        printf '  by anyone, and not by you either: there is no other way to restore it.\n'
        printf '  Keep the passphrase somewhere safe, apart from the file.\n\n'
    else
        done_ "$(bk_size "$(bk_bytes "$BK_FILE")") $S_SEP $BK_COMP $S_SEP mode 0600"
        printf '\n  %s%sKeep this file private.%s It holds your private keys and passwords: the\n' "$B" "$A" "$N"
        printf '  E2E keyring, OTR and fe-web keys, and the passwords of your networks\n'
        printf '  (config, .credentials). It is readable only by you - keep it so, and do\n'
        printf '  not put it where others can read it (erssi --backup --encrypt makes one\n'
        printf '  that needs a passphrase).\n\n'
    fi
    printf '  On the new box: erssi --restore %s\n\n' "$(basename "$BK_FILE")"
    BK_PASS=""
    exit 0
}

# ── restore ──
# 0 when the lock of an erssi is held on the home; 1 when not; 2 when it
# cannot be told (no tool here, or the file system has no locks): the
# same with every tool
bk_lock_held() {
    lk=$1/erssi.lock
    [ -f "$lk" ] && [ ! -L "$lk" ] || return 1
    if have perl; then
        # 6 = LOCK_EX | LOCK_NB; held only when the lock would block
        rc=0
        perl -e 'open(my $f, "+<", $ARGV[0]) or exit 2; flock($f, 6) and exit 1;
            exit($!{EWOULDBLOCK} || $!{EAGAIN} ? 0 : 2)' "$lk" || rc=$?
        case "$rc" in 0|1) return "$rc" ;; *) return 2 ;; esac
    fi
    if have flock; then
        rc=0; flock -n -x -E 75 "$lk" true 2>/dev/null || rc=$?
        case "$rc" in 0) return 1 ;; 75) return 0 ;; *) return 2 ;; esac
    fi
    if have lockf; then
        # -k: lockf removes the file afterwards otherwise
        rc=0; lockf -k -n -s -t 0 "$lk" true 2>/dev/null || rc=$?
        case "$rc" in 0) return 1 ;; 75) return 0 ;; *) return 2 ;; esac
    fi
    return 2
}
# the pids of erssi processes of this user that use the home $1 (or $2,
# $3: the same home named otherwise), one per line; also an erssi that
# names its home in a way that cannot be compared (a relative --home). An
# erssi without --home uses ~/.erssi of its own HOME: from its environment
# where /proc shows it (Linux), otherwise taken to be this HOME
bk_erssi_pids() {
    me=$(id -u)
    # an erssi by its command name or its argv[0] (Linux names a process
    # after the link it was started through, FreeBSD after the file)
    if have ps; then
        ps -A -o pid= -o uid= -o comm= -o args= > "$BK_WORK/ps" 2>/dev/null || return 1
    elif [ -r "${SHELLTER_PROC:-/proc}/self/status" ]; then
        # no ps (a minimal Linux without procps): the same from /proc
        for d in "${SHELLTER_PROC:-/proc}"/[0-9]*; do
            [ -r "$d/status" ] || continue
            u=$(awk '$1 == "Uid:" { print $2; exit }' "$d/status" 2>/dev/null) || continue
            c=$(cat "$d/comm" 2>/dev/null) || continue
            a=$(tr '\000' ' ' < "$d/cmdline" 2>/dev/null) || a=""
            printf '%s %s %s %s\n' "${d##*/}" "$u" "${c:-?}" "${a:-?}"
        done > "$BK_WORK/ps"
    else
        return 1
    fi
    while read -r pid uid comm args; do
        [ "$uid" = "$me" ] || continue
        a0=${args%% *}
        case "$comm" in
            erssi|*/erssi) ;;
            *) case "$a0" in erssi|*/erssi) ;; *) continue ;; esac ;;
        esac
        h=$(printf '%s\n' "$args" | awk '{
            for (i = 2; i <= NF; i++) {
                if ($i == "--home" && i < NF) { print $(i + 1); exit }
                if (index($i, "--home=") == 1) { print substr($i, 8); exit }
            } }')
        if [ -z "$h" ]; then
            ph=""
            env=${SHELLTER_PROC:-/proc}/$pid/environ
            [ ! -r "$env" ] || ph=$(tr '\000' '\n' < "$env" 2>/dev/null | sed -n 's/^HOME=//p' | head -n 1) || ph=""
            h=${ph:-$HOME}/.erssi
        fi
        h=${h%/}
        case "$h" in
            "$1"|"$2"|"$3") printf '%s\n' "$pid" ;;
            /*) ;;
            *) printf '%s\n' "$pid" ;;
        esac
    done < "$BK_WORK/ps"
}

# The checks --restore makes before it unpacks anything, also made by
# --backup on the file it wrote: $1 must be a tar ($BK_COMP) of regular
# files and directories only, all below one erssi-backup-* directory, which
# holds MANIFEST and home/, with no absolute name and no . or ..
# component. Sets BK_TOP and BK_N (entries), or BK_WHY and returns 1.
# The listings run under LC_ALL=C (set by the caller): there both tars
# show a byte that is not printable ASCII as \ooo and a backslash as \\,
# so a name is one line and its / and . are its own.
bk_check_archive() {
    BK_WHY="" BK_TOP="" BK_N=0
    if ! "$BK_COMP" -t "$1" 2> "$BK_WORK/err"; then
        BK_WHY="$1 is damaged or cut short ($BK_COMP -t: $(head -n 1 "$BK_WORK/err"))"; return 1
    fi
    if ! "$BK_COMP" -dc "$1" | tar -t -f - > "$BK_WORK/names" 2> "$BK_WORK/err"; then
        BK_WHY="$1 is not a tar archive ($(head -n 1 "$BK_WORK/err"))"; return 1
    fi
    if ! "$BK_COMP" -dc "$1" | tar -t -v -f - > "$BK_WORK/long" 2> "$BK_WORK/err"; then
        BK_WHY="$1 is not a tar archive ($(head -n 1 "$BK_WORK/err"))"; return 1
    fi
    BK_N=$(wc -l < "$BK_WORK/names" | tr -d ' ')
    [ "$BK_N" -gt 0 ] || { BK_WHY="$1 is empty"; return 1; }
    [ "$BK_N" -le 1000000 ] || { BK_WHY="$1 holds $BK_N entries - too many for an erssi home"; return 1; }
    # one line per entry in both lists, each a regular file or a
    # directory: no symbolic or hard link, device or FIFO (the first
    # letter of the mode: l h c b p ...)
    if [ "$(wc -l < "$BK_WORK/long" | tr -d ' ')" != "$BK_N" ]; then
        BK_WHY="$1 has names the archive lists cannot show - not an erssi backup"; return 1
    fi
    bad=$(awk '{ c = substr($0, 1, 1) } c != "-" && c != "d" { print; exit }' "$BK_WORK/long")
    if [ -n "$bad" ]; then
        BK_WHY="$1 holds something other than files and directories ($bad) - not an erssi backup"; return 1
    fi
    BK_TOP=$(awk -F / 'NR == 1 { print $1 }' "$BK_WORK/names")
    case "$BK_TOP" in
        erssi-backup-*) case "$BK_TOP" in *[!A-Za-z0-9._-]*) BK_TOP="" ;; esac ;;
        *) BK_TOP="" ;;
    esac
    if [ -z "$BK_TOP" ]; then
        BK_WHY="$1 is not an erssi backup (no erssi-backup-* directory at its top)"; return 1
    fi
    # an escape (\ooo, \\, \n ...) stands for one byte of the name that is
    # neither / nor .: a placeholder for the checks; any other backslash
    # is not something these tars print
    bad=$(awk -v t="$BK_TOP" '
        function plain(s,   r, i, n, c, d) {
            r = ""; n = length(s)
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (c != "\\") { r = r c; continue }
                if (substr(s, i + 1, 3) ~ /^[0-7][0-7][0-7]$/) { r = r "_"; i += 3; continue }
                d = substr(s, i + 1, 1)
                if (d != "" && index("\\abfnrtv", d)) { r = r "_"; i++; continue }
                return ""
            }
            return r
        }
        {
            x = plain($0); sub(/\/$/, "", x)
            if (x == t || x == t "/MANIFEST" || x == t "/home") next
            if (x == "" || index(x, t "/home/") != 1 || x ~ /(^|\/)\.\.?(\/|$)/ || x ~ /\/\//) { print; exit }
        }' "$BK_WORK/names")
    if [ -n "$bad" ]; then
        BK_WHY="$1 holds $bad: outside $BK_TOP/home/, absolute or with a .. - refusing it"; return 1
    fi
    if ! grep -qxF "$BK_TOP/MANIFEST" "$BK_WORK/names"; then
        BK_WHY="$1 has no $BK_TOP/MANIFEST - not an erssi backup"; return 1
    fi
    return 0
}

# command... run while this restore holds the exclusive lock of every
# file in $BK_LOCKS (one or two lock files): an erssi that starts on the
# home meanwhile waits for it (erssi from 2026.10.7 on waits up to 2 s),
# and one that holds its lock already makes it fail. Returns 75 when a
# lock is held by another process, 76 when the locks cannot be taken
# here (no tool, no locks on the file system), else what the tool says;
# whether the command ran is for the command to tell.
bk_with_locks() {
    l1=${BK_LOCKS%%"$BK_NL"*} l2=""
    case "$BK_LOCKS" in *"$BK_NL"*) l2=${BK_LOCKS#*"$BK_NL"} ;; esac
    if have perl; then
        rc=0
        perl -e 'my @h; while (@ARGV && $ARGV[0] ne "--") { my $p = shift;
                open(my $f, "+<", $p) or exit 76;
                flock($f, 6) or exit(($!{EWOULDBLOCK} || $!{EAGAIN}) ? 75 : 76);
                push @h, $f }
            shift; system { $ARGV[0] } @ARGV; exit 0' "$l1" ${l2:+"$l2"} -- "$@" || rc=$?
        return "$rc"
    fi
    if have flock; then
        rc=0
        if [ -n "$l2" ]; then flock -n -x -E 75 "$l1" flock -n -x -E 75 "$l2" "$@" || rc=$?
        else flock -n -x -E 75 "$l1" "$@" || rc=$?; fi
        return "$rc"
    fi
    if have lockf; then
        rc=0
        if [ -n "$l2" ]; then lockf -k -s -t 0 "$l1" lockf -k -s -t 0 "$l2" "$@" || rc=$?
        else lockf -k -s -t 0 "$l1" "$@" || rc=$?; fi
        return "$rc"
    fi
    return 76
}
# the two renames of a restore, as a script of its own (run under the
# locks): $1 a marker path, then the home, where it goes aside (or
# nothing) and the new home. It writes $1.ran first and its result to $1.rc
# shellcheck disable=SC2016 # a script, run with sh -c
BK_SWAP='m=$1 t=$2 a=$3 h=$4
: > "$m.ran"
if [ -n "$a" ] && ! mv "$t" "$a"; then echo aside > "$m.rc"; exit 0; fi
if ! mv "$h" "$t"; then
    if [ -n "$a" ] && ! mv "$a" "$t"; then echo stuck > "$m.rc"; exit 0; fi
    echo place > "$m.rc"; exit 0
fi
echo ok > "$m.rc"'

bk_fail() {   # message: nothing was changed
    die "$1 - nothing was changed"
}

do_restore() {
    umask 077
    LC_ALL=C; export LC_ALL
    [ -f "$BK_FILE" ] || bk_fail "there is no backup file $BK_FILE"
    [ -r "$BK_FILE" ] || bk_fail "cannot read $BK_FILE"
    magic=$(od -An -tx1 -N6 "$BK_FILE" 2>/dev/null | tr -d ' \n') || magic=""
    BK_ENC=0
    case "$magic" in
        1f8b*) BK_COMP=gzip ;;
        fd377a585a00) BK_COMP=xz ;;
        53616c746564) BK_ENC=1 BK_COMP="" ;;   # "Salted": erssi --backup --encrypt
        *) bk_fail "$BK_FILE is not an erssi backup (not a .tar.gz or .tar.xz file)" ;;
    esac
    if [ "$BK_ENC" = 1 ]; then
        bk_openssl_ok
        bk_read_pass
    else
        [ -z "$BK_PASSFILE" ] || bk_fail "$BK_FILE is not encrypted - leave out --passphrase-file"
        have "$BK_COMP" || bk_fail "$BK_COMP is not installed, it is needed to read $BK_FILE"
    fi

    # the home: where a link there points (its directory stays a link)
    T=${BK_HOME%/}
    [ -n "$T" ] || bk_fail "--home / is no erssi home"
    case "$T" in /*) ;; *) T=$(pwd)/$T ;; esac
    BK_HOME_ABS=$T
    if [ -L "$T" ]; then
        [ -d "$T" ] || bk_fail "$(tilde "$T") is a link that leads to no directory"
        T=$(cd -P "$T" && pwd) || bk_fail "cannot enter $(tilde "$BK_HOME")"
        BK_LINKED=1
    else
        BK_LINKED=0
    fi
    if [ -e "$T" ] && [ ! -d "$T" ]; then bk_fail "$(tilde "$T") is not a directory"; fi
    PARENT=$(bk_dir_of "$T"); [ -n "$PARENT" ] || PARENT=/
    if [ "$ROOT" = 1 ] && [ -e "$PARENT" ] && [ "$(owner "$PARENT")" != 0 ]; then
        bk_fail "as root, restore only into a home of root's ($(tilde "$PARENT") belongs to another user) - run it as that user"
    fi

    header "restore"
    field "file" "$(tilde "$BK_FILE")"
    field "home" "$(tilde "$T")"
    printf '\n'
    STEP=0 STEPS=4

    step "Checking the archive"
    BK_WORK=$(mktemp -d "${TMPDIR:-/tmp}/erssi-restore.XXXXXX") || bk_fail "cannot create a temporary directory"
    BK_NEW="" ASIDE=""
    # stopped between the two renames: the old home goes back
    # chmod first: an archive can hold a directory no one may enter
    trap 'chmod -R u+rwx "$BK_WORK" ${BK_NEW:+"$BK_NEW"} 2>/dev/null; rm -rf "$BK_WORK" ${BK_NEW:+"$BK_NEW"}
        if [ -n "$ASIDE" ] && [ -d "$ASIDE" ] && [ ! -e "$T" ] && [ ! -L "$T" ]; then mv "$ASIDE" "$T"; fi' EXIT
    # a directory of this restore's own: next to the home, on its file
    # system, so the new home moves in with one rename (a dry run: in the
    # temporary directory)
    if [ "$DRY_RUN" = 1 ]; then
        where=$BK_WORK
        BK_NEW=$BK_WORK/scratch
        mkdir "$BK_NEW" || bk_fail "cannot create a temporary directory"
    else
        where=$PARENT
        mkdir -p "$PARENT" 2>/dev/null || bk_fail "cannot create $(tilde "$PARENT")"
        [ -w "$PARENT" ] || bk_fail "cannot write to $(tilde "$PARENT")"
        BK_NEW=$(mktemp -d "$PARENT/.erssi-restore.XXXXXX") || bk_fail "cannot create a directory in $(tilde "$PARENT")"
    fi
    # what is checked is what is unpacked: a copy of the archive there,
    # read once; the file itself may change from here on
    BK_ARC=$BK_NEW/archive
    if [ "$BK_ENC" = 1 ]; then
        # the archive inside, decrypted; a wrong passphrase mostly fails
        # here, else on the archive's own checksum below
        ( umask 077; printf '%s' "$BK_PASS" | openssl enc -d -aes-256-cbc -pbkdf2 -iter "$BK_ITER" -md sha256 \
            -pass stdin -in "$BK_FILE" -out "$BK_ARC" ) 2>/dev/null ||
            bk_fail "$BK_FILE does not open: the wrong passphrase, or the file is damaged"
        BK_PASS=""
        magic=$(od -An -tx1 -N6 "$BK_ARC" 2>/dev/null | tr -d ' \n') || magic=""
        case "$magic" in
            1f8b*) BK_COMP=gzip ;;
            fd377a585a00) BK_COMP=xz ;;
            *) bk_fail "$BK_FILE does not open: the wrong passphrase, or the file is damaged" ;;
        esac
        have "$BK_COMP" || bk_fail "$BK_COMP is not installed, it is needed to read $BK_FILE"
        "$BK_COMP" -t "$BK_ARC" 2>/dev/null ||
            bk_fail "$BK_FILE does not open: the wrong passphrase, or the file is damaged"
    else
        cp "$BK_FILE" "$BK_ARC" || bk_fail "cannot copy $BK_FILE (no space next to the home?)"
        magic=$(od -An -tx1 -N6 "$BK_ARC" 2>/dev/null | tr -d ' \n') || magic=""
        case "$BK_COMP $magic" in
            "gzip 1f8b"*|"xz fd377a585a00") ;;
            *) bk_fail "$BK_FILE changed while it was read" ;;
        esac
    fi
    bk_check_archive "$BK_ARC" || bk_fail "$BK_FILE${BK_WHY#"$BK_ARC"}"
    n=$BK_N
    # it must fit: the unpacked size against the free space next to the home
    size=$("$BK_COMP" -dc "$BK_ARC" | wc -c | tr -d ' ')
    avail=$(df -P -k "$where" 2>/dev/null | awk 'NR == 2 { print $4 }') || avail=""
    case "$avail" in
        ''|*[!0-9]*) ;;
        *) [ "$((size / 1024))" -lt "$avail" ] ||
               bk_fail "$BK_FILE unpacks to $(bk_size "$size"), more than is free in $(tilde "$where") ($(bk_size $((avail * 1024))))" ;;
    esac
    done_ "$n entries $S_SEP $(bk_size "$size") $S_SEP files and directories only"

    step "Unpacking"
    U=$BK_NEW/u
    mkdir "$U" || bk_fail "cannot create a directory in $(tilde "$BK_NEW")"
    # owners are the restoring user's, never those stored in the archive
    "$BK_COMP" -dc "$BK_ARC" | (cd "$U" && tar --no-same-owner -x -f -) 2> "$BK_WORK/err" ||
        bk_fail "unpacking $BK_FILE failed ($(head -n 1 "$BK_WORK/err"))"
    rm -f "$BK_ARC"
    # a directory of mode 0000 (or 0100, 0300) cannot be looked into: the
    # user's own access first (X: execute for directories only), the modes are set below
    chmod -R u+rwX "$U" 2>/dev/null || bk_fail "cannot open up what was unpacked in $(tilde "$U")"
    H=$U/$BK_TOP/home
    M=$U/$BK_TOP/MANIFEST
    # what was unpacked, checked again on the disk
    [ -z "$(find "$U" ! -type f ! -type d -print | head -n 1)" ] ||
        bk_fail "$BK_FILE unpacked to something other than files and directories"
    [ "$(find "$U/." ! -name . -prune -print | wc -l | tr -d ' ')" = 1 ] ||
        bk_fail "$BK_FILE unpacked to more than one directory"
    [ -d "$H" ] || mkdir "$H"
    [ -f "$M" ] || bk_fail "$BK_FILE has no MANIFEST - not an erssi backup"
    [ "$(head -n 1 "$M")" = "erssi-backup $BK_FORMAT" ] || {
        case "$(head -n 1 "$M")" in
            "erssi-backup "[0-9]*) bk_fail "$BK_FILE is a backup of a newer format ($(head -n 1 "$M")) - restore it with a newer erssi" ;;
        esac
        bk_fail "$BK_FILE is not an erssi backup (its MANIFEST does not say so)"
    }
    mv_v=$(sed -n 's/^version //p' "$M" | head -n 1)
    mv_d=$(sed -n 's/^created //p' "$M" | head -n 1)
    mv_h=$(sed -n 's/^home //p' "$M" | head -n 1)
    mv_l=$(sed -n 's/^logs //p' "$M" | head -n 1)
    # the tree is what the MANIFEST lists, nothing more or less
    (cd "$H" && find . -type f -print) | sed 's|^\./||' | LC_ALL=C sort > "$BK_WORK/got.f"
    (cd "$H" && find . -type d ! -path . -print) | sed 's|^\./||' | LC_ALL=C sort > "$BK_WORK/got.d"
    awk -F '\t' '$1 == "f" { print $3 }' "$M" | LC_ALL=C sort > "$BK_WORK/want.f"
    awk -F '\t' '$1 == "d" { print $2 }' "$M" | LC_ALL=C sort > "$BK_WORK/want.d"
    if ! same_text "$BK_WORK/got.f" "$BK_WORK/want.f" || ! same_text "$BK_WORK/got.d" "$BK_WORK/want.d"; then
        bk_fail "the files in $BK_FILE are not those its MANIFEST lists (damaged, or not made by erssi --backup)"
    fi
    nf=$(wc -l < "$BK_WORK/want.f" | tr -d ' ')
    # the links of the MANIFEST: each one new, in a directory of the tree,
    # with a relative target of ../ first and names after (no . or .., no
    # //) that stays in the tree and reaches a file or directory of it
    # through directories only - checked before any link is made, so no
    # link can lead through another
    awk -F '\t' '$1 == "l"' "$M" > "$BK_WORK/links"
    : > "$BK_WORK/link.paths"
    nl=0 BK_ROOT=$H
    while IFS="$(printf '\t')" read -r k p t; do
        nl=$((nl + 1))
        bk_name_ok "$p$t" || bk_fail "the MANIFEST names a link with a control character"
        case "/$p/" in *//*|*/./*|*/../*) bk_fail "the MANIFEST names a link at $p - refusing it" ;; esac
        case "$t" in ''|/*) bk_fail "the MANIFEST has a link $p -> $t that is not relative - refusing it" ;; esac
        rest=$t ups=0
        while :; do case "$rest" in ../*) rest=${rest#../}; ups=$((ups + 1)) ;; *) break ;; esac; done
        case "/$rest/" in *//*|*/./*|*/../*) bk_fail "the MANIFEST has a link $p -> $t with a . or .. after its names - refusing it" ;; esac
        pd=$(bk_dir_of "$p")
        depth=0; [ -z "$pd" ] || depth=$(printf '%s\n' "$pd" | awk -F / '{ print NF }')
        [ "$ups" -le "$depth" ] || bk_fail "the MANIFEST has a link $p -> $t that leaves the home - refusing it"
        r=$(bk_norm "$pd" "$t") || r=""
        [ -n "$r" ] || bk_fail "the MANIFEST has a link $p -> $t that leaves the home - refusing it"
        if [ -e "$H/$p" ] || [ -L "$H/$p" ]; then bk_fail "the MANIFEST has a link $p where the archive has a file"; fi
        [ -z "$pd" ] || { [ -d "$H/$pd" ] && bk_no_link_in "$pd"; } ||
            bk_fail "the MANIFEST has a link $p in no directory of the archive"
        if { [ ! -f "$H/$r" ] && [ ! -d "$H/$r" ]; } || ! bk_no_link_in "$r"; then
            bk_fail "the MANIFEST has a link $p -> $t to nothing in the archive - refusing it"
        fi
        printf '%s\t%s\n' "$p" "$r" >> "$BK_WORK/link.paths"
    done < "$BK_WORK/links"
    # each link once, and none in or through another: made one after the
    # other, a second link of one name would be made inside the directory
    # the first points to, and one below a link would be made where it
    # points
    if [ "$nl" -gt 0 ]; then
        bad=$(awk -F '\t' '{ p[NR] = $1; r[NR] = $2; if (n[$1]++) { print $1; exit } }
            END {
                for (i = 1; i <= NR; i++) {
                    m = split(p[i], c, "/"); x = ""
                    for (j = 1; j < m; j++) { x = x (j > 1 ? "/" : "") c[j]; if (x in n) { print p[i]; exit } }
                    m = split(r[i], c, "/"); x = ""
                    for (j = 1; j <= m; j++) { x = x (j > 1 ? "/" : "") c[j]; if (x in n) { print p[i]; exit } }
                }
            }' "$BK_WORK/link.paths")
        [ -z "$bad" ] || bk_fail "the MANIFEST names the link $bad twice, or inside or through another link - refusing it"
    fi
    # the modes: directories 0700, files 0600, executable ones 0700 (symbolic
    # ug-s,o-t clears setgid/setuid/sticky bits that GNU numeric chmod preserves)
    chmod u=rwx,go=,ug-s,o-t "$H"
    if ! find "$H" -type d -exec chmod u=rwx,go=,ug-s,o-t {} + ||
            ! find "$H" -type f -perm -100 -exec chmod u=rwx,go=,ug-s,o-t {} + ||
            ! find "$H" -type f ! -perm -100 -exec chmod u=rw,go=,ug-s,o-t {} +; then
        bk_fail "cannot set the modes in $(tilde "$BK_NEW")"
    fi
    while IFS="$(printf '\t')" read -r k p t; do
        if [ -e "$H/$p" ] || [ -L "$H/$p" ]; then bk_fail "the link $p is there already - refusing the archive"; fi
        ln -s "$t" "$H/$p" || bk_fail "cannot make the link $p"
    done < "$BK_WORK/links"
    # and once made: exactly these links, each where it was named and
    # leading into the home
    HP=$(cd -P "$H" && pwd -P) || bk_fail "cannot enter $(tilde "$H")"
    [ "$(find "$H" -type l -print | wc -l | tr -d ' ')" = "$nl" ] ||
        bk_fail "the links of the MANIFEST did not come out as named - refusing the archive"
    while IFS="$(printf '\t')" read -r k p t; do
        pd=$(bk_dir_of "$p") td=$(bk_dir_of "$t")
        if [ -d "$H/$p" ]; then
            ph=$(cd -P "$H/$p" 2>/dev/null && pwd -P) || ph=""
        else
            ph=$(cd -P "$H${pd:+/$pd}${td:+/$td}" 2>/dev/null && pwd -P) || ph=""
        fi
        case "$ph" in
            "$HP"|"$HP"/*) [ -L "$H/$p" ] || ph="" ;;
            *) ph="" ;;
        esac
        [ -n "$ph" ] || bk_fail "the link $p -> $t leads out of the home - refusing the archive"
    done < "$BK_WORK/links"
    done_ "$nf files $S_SEP $nl links $S_SEP modes 0600/0700"
    case "$mv_v" in ''|unknown) by="" ;; *) by=" by erssi $mv_v" ;; esac
    [ -z "$mv_h" ] || warn "the backup of $mv_h, made$by on $mv_d"
    [ "$mv_l" != excluded ] || warn "the backup has no IRC logs (made without --with-logs)"
    if [ -n "$BK_ERSSI_V" ] && [ -n "$mv_v" ] && [ "$mv_v" != unknown ] && newer "$mv_v" "$BK_ERSSI_V"; then
        warn "made by erssi $mv_v, newer than this erssi $BK_ERSSI_V: settings it does not know are kept but not used - update erssi (erssi --update)"
    fi

    step "Checking the home"
    _home_phys=$(cd -P -- "$HOME" 2>/dev/null && pwd -P) || _home_phys=$HOME
    case "$HOME/" in "$T"/*) bk_fail "$(tilde "$T") is your home directory or holds it, not an erssi home" ;; esac
    case "$_home_phys/" in "$T"/*) bk_fail "$(tilde "$T") is your home directory or holds it, not an erssi home" ;; esac
    if [ -d "$T" ] && [ -n "$(ls -A "$T")" ] && [ ! -e "$T/config" ] && [ ! -e "$T/erssi.lock" ] &&
            [ ! -e "$T/default-files.sha256" ] && [ ! -e "$T/startup" ]; then
        bk_fail "$(tilde "$T") does not look like an erssi home (no config, startup or erssi.lock in it) - give the right --home"
    fi
    if [ -d "$T" ]; then
        held=0; bk_lock_held "$T" || held=$?
        [ "$held" != 0 ] || bk_fail "an erssi is running on $(tilde "$T") (it holds $(tilde "$T/erssi.lock")) - /quit it first"
        # an erssi older than 2026.10.7 holds no lock: the process list
        pslist=1
        bk_erssi_pids "$T" "$BK_HOME_ABS" "$(tilde "$BK_HOME_ABS")" > "$BK_WORK/pids" || pslist=0
        have ps || [ -r "${SHELLTER_PROC:-/proc}/self/status" ] || pslist=0
        pids=$(tr '\n' ' ' < "$BK_WORK/pids")
        pids=${pids% }
        [ -z "$pids" ] || bk_fail "an erssi is running on $(tilde "$T") (pid $pids) - /quit it first"
        if [ "$held" = 2 ] && [ "$pslist" = 0 ]; then
            warn "cannot tell whether an erssi runs on $(tilde "$T") (its lock cannot be checked, and no process list): make sure none does"
        elif [ "$pslist" = 0 ]; then
            warn "no process list here: an erssi older than 2026.10.7 running on $(tilde "$T") would not be noticed"
        elif [ "$held" = 2 ]; then
            warn "$(tilde "$T/erssi.lock") cannot be checked here (no perl, flock or lockf, or a file system without locks): only the process list was checked"
        fi
        ASIDE=$T.before-restore-$(date +%Y%m%d-%H%M%S)
        i=1
        while [ -e "$ASIDE" ] || [ -L "$ASIDE" ]; do ASIDE=$T.before-restore-$(date +%Y%m%d-%H%M%S).$i; i=$((i + 1)); done
        KEPT_TRY=$ASIDE
        done_ "no erssi runs on it"
    else
        ASIDE=""
        done_ "a new home"
    fi

    if [ "$DRY_RUN" = 1 ]; then
        step "Restoring"
        skip_ "dry run"
        printf '\n  Dry run - nothing was changed. The restore would:\n'
        [ -z "$ASIDE" ] || printf '    move %s aside to %s\n' "$(tilde "$T")" "$(tilde "$ASIDE")"
        printf '    put %s files and %s links into %s:\n\n' "$nf" "$nl" "$(tilde "$T")"
        awk -F '\t' '$1 == "d" { print "    " $2 "/" } $1 == "f" { print "    " $3 } $1 == "l" { print "    " $2 " -> " $3 }' "$M"
        printf '\n'
        exit 0
    fi

    step "Restoring"
    # the renames under the exclusive locks of the old home's erssi.lock
    # and of the new one's: an erssi that started since the check, or
    # starts now, either holds the lock (refused) or waits for the swap
    : > "$H/erssi.lock" || bk_fail "cannot create $(tilde "$H/erssi.lock")"
    BK_LOCKS=$H/erssi.lock
    if [ -n "$ASIDE" ]; then
        lk=$T/erssi.lock
        if [ ! -e "$lk" ] && [ ! -L "$lk" ]; then : > "$lk" 2>/dev/null || true; fi
        if [ -f "$lk" ] && [ ! -L "$lk" ]; then BK_LOCKS=$lk$BK_NL$BK_LOCKS; fi
    fi
    mk=$BK_WORK/swap
    rc=0; bk_with_locks sh -c "$BK_SWAP" sh "$mk" "$T" "$ASIDE" "$H" || rc=$?
    if [ ! -e "$mk.ran" ]; then
        [ "$rc" != 75 ] || bk_fail "an erssi started on $(tilde "$T") meanwhile - /quit it first"
        warn "the home could not be locked for the swap (no perl, flock or lockf, or no locks on this file system)"
        sh -c "$BK_SWAP" sh "$mk" "$T" "$ASIDE" "$H" || true
    fi
    case "$(cat "$mk.rc" 2>/dev/null)" in
        ok) ;;
        aside) bk_fail "cannot move $(tilde "$T") aside" ;;
        place) bk_fail "cannot move the restored home into place" ;;
        stuck) ASIDE=""; die "cannot move the restored home into place, and the old one back: it is in $(tilde "$KEPT_TRY")" ;;
        *) die "the swap of the home did not run as it should: look at $(tilde "$T") and $(tilde "${ASIDE:-$T}")" ;;
    esac
    rm -rf "$BK_NEW"; BK_NEW=""
    KEPT=$ASIDE ASIDE=""
    if [ -n "$KEPT" ]; then done_ "$(tilde "$T") $S_SEP the old one in $(tilde "$KEPT")"; else done_ "$(tilde "$T")"; fi
    [ "$BK_LINKED" = 0 ] || warn "$(tilde "$BK_HOME") is a link: the home was restored where it points"
    printf '\n  Restored %s files into %s.\n' "$nf" "$(tilde "$T")"
    if [ -n "$KEPT" ]; then
        printf '  The home before is in %s - it holds your old keys and passwords:\n' "$(tilde "$KEPT")"
        printf '  remove it once erssi works (rm -rf %s).\n' "$(shell_path "$KEPT")"
    fi
    bk_list_aside "$T"
    printf '\n'
    exit 0
}

# the homes earlier restores set aside next to home $1 (<home>.before-
# restore-<time>), when there is more than one: nothing removes them, and
# each holds old keys and passwords
bk_list_aside() {
    n=0
    for a in "$1".before-restore-*; do
        [ -d "$a" ] && [ ! -L "$a" ] && n=$((n + 1))
    done
    [ "$n" -gt 1 ] || return 0
    printf '\n  %s homes set aside by restores are here, each with old keys and passwords:\n' "$n"
    for a in "$1".before-restore-*; do
        if [ -d "$a" ] && [ ! -L "$a" ]; then
            kb=$(du -sk "$a" 2>/dev/null | awk '{print $1}') || kb=""
            printf '    %s (%s KB)   rm -rf %s\n' "$(tilde "$a")" "${kb:-?}" "$(shell_path "$a")"
        fi
    done
}

# a --keep (or KEEP=) number without leading zeros, at most 9999; nothing
# when it is not one. Longer numbers would pass as digits but fail every
# [ -lt ] / [ -ge ] test as out of range (dash, FreeBSD sh), and the checks
# around them would quietly turn "keep them all" into --keep 1
keep_value() {
    case "$1" in ''|*[!0-9]*) return 0 ;; esac
    kv=${1#"${1%%[!0]*}"}
    case "$kv" in
        '') echo 0 ;;
        ?????*) ;;
        *) echo "$kv" ;;
    esac
}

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
