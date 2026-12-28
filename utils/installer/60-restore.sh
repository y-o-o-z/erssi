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

