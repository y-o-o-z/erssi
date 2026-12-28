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

