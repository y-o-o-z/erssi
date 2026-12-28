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

