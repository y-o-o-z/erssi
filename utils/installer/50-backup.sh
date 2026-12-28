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

