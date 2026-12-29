# Installing and updating erssi Shellter Edition

Back to the [README](../../README.md).

- [Install](#install)
- [Binary packages](#binary-packages)
- [Options](#options)
- [FreeBSD](#freebsd)
- [Update](#update)
- [What the installer verifies](#what-the-installer-verifies)
- [Files in ~/.erssi](#files-in-erssi)
- [Moving to another box](#moving-to-another-box)
- [Upgrading](#upgrading)
- [Upgrading from 1.3.x](#upgrading-from-13x)
- [When the install fails](#when-the-install-fails)
- [Manual build](#manual-build)

## Install

One command, no root:

```sh
curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh
```

On Debian 12 and 13, Ubuntu 24.04, FreeBSD 14 and 15 (amd64) this installs the ready-made binary
of the newest release in seconds (see [Binary packages](#binary-packages)).
Anywhere else, with `--source`, or when the binary cannot be used here, it
builds the release from source, about two minutes on a shell box; for
that the installer checks the system first.

- **As root** it lists the packages erssi needs (required and recommended,
  named for apt, dnf, apk, pacman, zypper or FreeBSD pkg) and installs them
  once you confirm (`--yes` skips the question). Root must use its own
  home: `sudo -i` or `su -`.
- **On a user account** it lists the missing packages with the command to
  give the administrator. There a missing `meson` or `ninja` is installed
  for you, only the tool that is missing, from a ready-made Python wheel
  into a venv next to the source directory (`~/.local/src/erssi.venv`; this
  needs python3). Where there is no wheel for the system - ninja on
  FreeBSD - the installer stops and names the package to ask for
  (`pkg install ninja`).

The source build takes the newest release recorded in the installer, only
if its tag points to the recorded commit and carries a valid signature by
the release key (checked with git 2.34+ and ssh-keygen; without them the
installer warns and checks the commit only), and runs the tests of erssi
(`meson test --no-suite tooling`). The suite `tooling` tests the release
tools themselves (this installer, with its `--backup` and `--restore`,
the packager, the release hook): it is left out here, since a missing tool on your box (Perl's `Archive::Tar`,
say) says nothing about the erssi you install, and CI and every release
build run it. When a test of erssi fails, nothing is installed; the
installer names the failed tests, where the full results are, and how to
install the build anyway (`--no-test`, kept for later updates until
`--test`). Please report such a failure, with that file.
Either way erssi is installed to `~/.local/opt/erssi`, linked as
`~/.local/bin/erssi`. Every step is one line; the output of the steps goes
to `~/.local/state/erssi/install.log`, shown when a step fails. Works on
Linux and FreeBSD.

## Binary packages

A release can carry one package per platform:
`erssi-<version>-<platform>.tar.xz` (from 2026.10.7 the platforms
`debian12-amd64`, `debian13-amd64`, `ubuntu24-amd64`, `freebsd14-amd64`
and `freebsd15-amd64`), listed in the release's `SHA256SUMS`, which the release
key signs (`SHA256SUMS.sig`). The installer tells the platform from
`uname`, `/etc/os-release` (or `freebsd-version`) and `perl -e 'print $^V'`,
downloads `SHA256SUMS`, `SHA256SUMS.sig` and the package with curl (fetch
on FreeBSD), and installs it only when every check passes:

- `SHA256SUMS` carries a valid SSH signature by the release key, made for
  erssi releases (namespace `erssi-release`; a signature made for git
  commits and tags does not count);
- the package has the sha256 that `SHA256SUMS` gives for it, and every file
  in it is below its one top directory;
- its `MANIFEST` names the release (`version`, `tag`), the commit the
  installer records for it (on `--update`: the commit of the signed release
  tag), your platform and the version of your Perl (erssi embeds Perl, so a
  package runs only with the Perl it was built with);
- the libraries it needs are there (`ldd` finds them all), and its erssi
  starts, says it is that release and finds its own files where it was
  unpacked (`erssi --print-prefix`).

A signature, checksum or manifest that does not verify stops the
installer ("refusing to install, nothing was changed"). A release without
packages, no package for your platform, a listed package that cannot be
downloaded, another Perl, missing libraries or an erssi that does not
start here are not errors: the installer says
why (for missing libraries with the `apt` or `pkg` command that installs
them) and builds from source instead; `--binary` stops there instead.
Without a sha256 tool, xz (GNU tar), curl/fetch, or an ssh-keygen that
can check SSH signatures (OpenSSH 8.1 or newer; the installer tries it on
a signature it carries) the source build runs as well, as it did before
there were packages.

The package unpacks with the owner and the permissions of the installing
user (and its umask), never those stored in it. A hard link in it must
name a file below its top directory, and a symbolic link must have a
target that is neither absolute nor has a `..` component anywhere (`..`,
`../x`, `x/../y`, `a/..`); otherwise the package is refused.

Without `--ref` the installer takes the newest release it records. If the
installed erssi is newer than that (the copy of the installer an install
leaves in the prefix records only the releases before its own), it says
so and changes nothing: `erssi --update` finds newer releases, and
`--ref shellter-vX.Y.Z` (or `--rollback`) goes back on purpose.

What goes where:

| Path | What it is |
|---|---|
| `<prefix>/releases/<version>/` | The unpacked release, with its `MANIFEST`. |
| `<prefix>/current` | Link to `releases/<version>`, the release in use, switched in one step (a new link renamed over the old one). |
| `<prefix>/previous` | Link to the release in use before; `--rollback` returns to it. |
| `<prefix>/bin/erssi` | Link to `../current/bin/erssi`; `~/.local/bin/erssi` links to it as before. |
| `~/.local/share/man/man1/erssi.1` | Beside `~/.local/bin/erssi`: a link to the manual of the release in use (through `current`), so `man erssi` finds it; a file of yours or a link elsewhere there is kept. |
| `<prefix>/share/irssi/shellter-install.conf` | `METHOD=binary`, `VERSION`, `COMMIT`, `PLATFORM` and the settings below. |
| `<prefix>/share/irssi/shellter-install.files` | What the installs put into the prefix, for `--uninstall`: the files and directories of a source install (from meson's install log) and the directories a binary install made. |

The new release is unpacked next to the one in use and moved into place
before `current` is switched, so an interrupted install leaves the release
in use as it was. The conf records the new release right after the
switch, before anything else happens, so an install stopped later still
says what is in use. After the switch, old releases beyond `--keep N` are
removed: N counts the releases kept besides the one in use (two by
default), and the one `--rollback` returns to counts first. N is at least
1, because a running erssi needs the release it was started from (its
help, modules, scripts and themes) until `/upgrade`; after one update that
is the one `--rollback` returns to. If you update twice without
`/upgrade`, only N of 2 or more still keeps it, which is why 2 is the
default.

With the installer of the installed release (or the `curl … | sh` command
with `-s --` and the same options):

```sh
sh ~/.local/opt/erssi/share/irssi/shellter-install.sh --rollback    # back to the previous release
sh ~/.local/opt/erssi/share/irssi/shellter-install.sh --rollback    # and forward again
sh ~/.local/opt/erssi/share/irssi/shellter-install.sh --update --dry-run   # download and check a newer release, change nothing
sh ~/.local/opt/erssi/share/irssi/shellter-install.sh --uninstall   # remove ~/.local/opt/erssi
```

After `--rollback`, `/upgrade` in a running erssi loads the release it
switched to. `--uninstall` removes what this installer put into the
prefix and nothing else: the files and directories its installs
recorded in `shellter-install.files`, the release trees of a binary
install, `current`, `previous`, the `bin/erssi` link, its conf and its own
copy, and the `~/.local/bin/erssi` and `~/.local/share/man/man1/erssi.1`
links into it. Anything else in the
prefix stays, such as libraries, headers, configuration in `etc/` or man
pages that other software built into the same `~/local`, and so does a
directory that was there before the install or still holds such a file;
the installer names what it left. Nothing is removed through a directory
of the prefix that has become a link out of it. The prefix itself goes
only when nothing is left in it, and never when it is your home or holds
it. `~/.erssi`
(configuration, logs, keys) and the source directory stay. A source
install made by an installer before 2026.10.6 kept no such record: then
`--uninstall` uses the install log of the build directory it came from
while that is still there (not after `--clean`), and otherwise removes
nothing and asks you to install once more, which records the files.

## Options

| Option | What it does |
|---|---|
| `--prefix` | Where erssi is installed, an absolute path (default `~/.local/opt/erssi`). |
| `--ref <tag\|branch\|commit>` | What to build. Anything that is not a recorded release is built with a warning; a commit as the full SHA. |
| `--src` | The source directory (default `~/.local/src/erssi`). |
| `--no-test` | Skip the test suite (`--test` runs it again). |
| `--clean` | Remove the build directory afterwards, for small disk quotas (`--no-clean` keeps it again). |
| `--yes` | Install the packages as root without asking. |
| `--binary` | Install from the release's package only, and stop if that is not possible (this run only). |
| `--source` | Always build from source, also on `erssi --update` (until `--binary`). |
| `--binary-base <url\|dir>` | Where the packages are: a directory or URL holding `shellter-vX.Y.Z/` (default: the GitHub releases of `y-o-o-z/erssi`; another `--repo` has none unless given). |
| `--keep N` | Old releases of a binary install kept besides the one in use (default 2, from 1 to 9999). |
| `--porcelain` | With `--update --check`: print one line for a program instead of the steps (see [Update](#update)). |
| `--summary` | With `--update --check --porcelain`: the summary of a new release after that line (see [Update](#update)). |
| `--dry-run` | Check what would be installed (for a package: download and verify it into a temporary directory) and say what would change; change nothing. |
| `--rollback` | Switch a binary install back to the previous release (again: forward). |
| `--uninstall` | Remove what the installer put into the prefix, and `~/.local/bin/erssi`; anything else there and `~/.erssi` stay. |
| `--backup [FILE]` | Put the erssi home into one file (see [Moving to another box](#moving-to-another-box)); with `--with-logs` the IRC logs too, with `--encrypt` encrypted with a passphrase. |
| `--restore FILE` | Restore the erssi home from such a file (an encrypted one asks for its passphrase); with `--dry-run` only list what it would restore. |
| `--passphrase-file FILE` | With `--backup --encrypt` or `--restore`: the passphrase, the first line of FILE (yours, readable by you only), instead of asking. |
| `--home DIR` | The erssi home for `--backup` and `--restore` (default `~/.erssi`). |

`--src`, `--repo`, `--no-test`/`--test`, `--clean`/`--no-clean`, `--source`,
`--binary-base` and `--keep` are kept in
`<prefix>/share/irssi/shellter-install.conf`: the next install into the
same prefix and `erssi --update` use them again until you give them again.

The prefix, the source directory and its venv must be yours, only you may
write to them and to the directories that hold them, and every directory
above those must be yours or root's: whoever can change them runs code as
you (the installed erssi, the installer `erssi --update` runs, the build
tools and the build files). The installer checks this before it runs or
changes anything there. In a rootless container or another user namespace see
`sh shellter-install.sh --help` (`SHELLTER_INSTALL_TRUST_OVERFLOW_UID`).

One installer at a time works on a prefix and on a source directory: each
has a lock (`<prefix>/.install.lock`, `<src>.lock`) that names the
installer's process, host, boot and PID namespace (the last two where
Linux shows them; FreeBSD has no boot id that survives a clock step, and
gives whether the installer runs in a jail in place of the namespace: a
lock made in a jail, or seen from one, is never taken over). A lock left behind by an installer that was killed
(`kill -9`, the OOM killer) is taken over by the next one once that
process is gone, when both run on the same host, in the same boot and
in the same PID namespace; one left by a reboot (an earlier boot of the
same host) is taken over as well. A lock of a running installer, of
another host, of a container or sandbox with a PID namespace of its own,
or of a system where the boot or the namespace cannot be told on one side
is left alone: the message says why and names the directory to remove.
So is a lock with no pid in it, however old: installers before 2026.10.6
write none, and one of them may still be building. A takeover runs under
`<lock>.takeover`, which holds the taking installer's pid; one left by an
installer stopped in the middle is cleaned up by the same rules, and an
empty one once it is 10 minutes old.

## FreeBSD

2026.10.0 builds with no warnings and passes its test suite on FreeBSD
14.5, with the OpenSSL of the base system.

- Packages: `pkg install git glib pkgconf perl5 python3 ninja` (and
  `meson`, or let the installer put it into its venv).
- Recommended: `utf8proc libotr libgcrypt curl chafa`.

Capsicum capability mode works: `/capsicum enter`, or `/set capsicum on`
and `/save` to enter it at every start, which
[docs/capsicum.txt](../capsicum.txt) recommends. erssi can then open files
only below `capsicum_irclogs_path` (`~/irclogs` by default), and `/save`
and `/search` and the update notice (`update_check`) do not work;
`/connect` works. The shipped config logs to
`~/.erssi/logs`, so first `/set capsicum_irclogs_path ~/.erssi/logs` (and
`/save`), or autolog and the Mentions log stop writing. `/help capsicum`
has the details.

## Update

```sh
erssi --check-update     # is a newer release available?
erssi --update           # install it
```

`erssi --check-update` changes nothing. It asks the repository (GitHub,
unless you installed from another `--repo`) for the list of release
tags, then fetches one tag object with the commit it names: the newest
tag newer than the installed release, or, when none is newer, the tag of
the installed release, to see that it has not moved. A newer tag that is
not signed by the release key is skipped and the next one fetched the
same way, five at most. The files of a release are never downloaded: a
check is about 6 KB received and 2 KB sent (measured against GitHub,
plus TLS). The signature is checked as for an update. erssi itself can
run this check once a day and say when a new release is there:
`/set update_check on` ([Update notice](configuration.md#update-notice)).

These are for an erssi you installed yourself. An erssi installed for the
whole system (by root, into `/usr/local` or with a package) is updated by
the system administrator: as a user, `erssi --update`, `erssi
--check-update`, `/update check` and `/update install` refuse it ("this
erssi was installed by another user ... they update it") and never run
an installer that is not yours.

For a program, the installer of the installed release answers in one line
on stdout (the steps go to stderr):

```sh
sh ~/.local/opt/erssi/share/irssi/shellter-install.sh --update --check --porcelain --prefix ~/.local/opt/erssi
```

| Line | Exit code | Meaning |
|---|---|---|
| `update <installed> <newest>` | 0 | A newer signed release is there. |
| `current <installed>` | 0 | None newer. |
| `error <reason>` | 1 | The check failed (no network, GitHub down, signatures cannot be checked here, the tag of the installed release moved). |
| `unmanaged <reason>` | 3 | Another tool updates this erssi (`UPDATE_COMMAND` in the conf). |

With `--summary`, up to three lines `summary <text>` may follow `update`:
what the new release brings, from the message of its signed tag (the
paragraph after the title line), on lines of at most 200 bytes without
control characters. Tags before 2026.10.9 have none. Without
`--summary` the one line is all, as an erssi before 2026.10.9 expects
it. The first line is always one of the above.

In a running erssi, `/update install` runs `--update` the same way in the
background, and `/upgrade` loads the new release
([Update notice](configuration.md#update-notice)).

Wrong options exit with 2 and print nothing on stdout; an installer that
is killed prints nothing either.

`erssi --update` runs the installer shipped with the installed release: it
takes the newest release on GitHub that carries a valid signature by the key
of that installer (a tag pushed by anyone else is skipped) and installs it
into the same prefix, with the settings of the first install: from its
package when there is one for your system (checked as in [Binary
packages](#binary-packages), and the package must name the commit of the
signed tag), otherwise built and tested from source. The installer of
2026.10.3 and older has no binary path: it builds 2026.10.4 from source
once, and updates from 2026.10.4 on use the packages.

**The rules below hold from the 2026.10.3 installer on.** An erssi 2026.10.2
or older runs its own, older installer on its next `erssi --update`. That
installer also counts a signed tag of the installed version on another
commit as an update, and it does not check the recorded commit on an
update. To get the new rules right away, run the install command
(`curl … | sh`, with `-s -- --prefix DIR` if you gave a prefix) once instead
of `erssi --update`. After one update to 2026.10.3 or newer, every later
`erssi --update` follows the new rules.

- Only a newer version is an update. Release tags never move: a release
  made again gets a new version number. If the signed tag of the installed
  release points to another commit than the one installed, `--update` says
  so ("report it") and installs nothing.
- An erssi installed from a branch or a commit (`--ref main`) is told the
  newest release and offered it only when its version is newer than the
  installed one; `main` keeps the version of the last release until the
  next one.
- Nothing is built when erssi is up to date.
- A release whose tag cannot be fetched stops the update with "cannot
  download"; nothing is changed. A binary package that the signed
  `SHA256SUMS` lists but that cannot be downloaded means a source build
  instead, with one warning (`--binary` refuses).
- What `--update` checks: [What the installer verifies](#what-the-installer-verifies).
- `--update` needs git 2.34+ and ssh-keygen to check the signature, for a
  binary install too (which needs no git otherwise); without them it stops
  and names the install command above (with your `--prefix`): the current
  installer checks the newest release against the commit it records.
  Without git at all it says so, with the command that installs git.
- A binary update keeps the release it replaces for `--rollback`.
- In a running erssi, `/upgrade` then loads the new version and keeps your
  windows and channels. Connections over plain text stay up; TLS
  connections cannot be handed to the new process and reconnect once (the
  channels see a quit "[TLS] Client upgrade" and a join).

## What the installer verifies

Releases are signed with an SSH key (ED25519,
`SHA256:hF7dvX7vdTfqEsC9LHeujMoHf4NhWdqeBCvN6jXEDAw`, public key in
[`utils/allowed_signers`](../../utils/allowed_signers)). The installer
carries that key and, for every release it knows, the commit the release
tag must point to. What it checks depends on how it runs:

1. **The first install, `curl … | sh`.** The script itself is trusted as
   downloaded: it comes from the `main` branch on GitHub over HTTPS and is
   not checked by anything before it runs. Everything after that is checked
   against the key and the commits it carries, so whoever could change the
   script you download could also change those. To check the script
   yourself first, see [Checking the installer
   yourself](#checking-the-installer-yourself) below.
2. **A recorded release** (the default, or `--ref shellter-vX.Y.Z` of a
   release the installer records). Its tag must be an annotated tag that
   names that release, carry a valid SSH signature by the release key
   (OpenPGP signatures and other keys are never accepted, whatever your
   keyring holds) and point to the recorded commit. Otherwise nothing is
   built. The step shows `signed · commit recorded`.
3. **Without ssh-keygen or with git older than 2.34.** The signature cannot
   be checked: the installer warns ("signatures cannot be checked here …
   the recorded commit is still checked") and builds the release only if
   its tag points to the recorded commit. The step shows `commit recorded`.
4. **Any other `--ref`** (a branch such as `main`, a commit, or a release
   tag this copy of the installer does not record yet) is built as it is,
   unverified, after a warning ("not a release - built as is, not
   verified", or "not recorded in this installer - not verified; download
   the installer again to verify it").
5. **`erssi --update`.** It runs the copy of the installer installed with
   erssi (`<prefix>/share/irssi/shellter-install.sh`), so the key is the
   one of your installed release, not of what GitHub serves now. It takes
   the newest `shellter-vX.Y.Z` tag that is an annotated tag of that name
   with a valid signature by that key and a newer version than the
   installed one; tags by any other key, unsigned or lightweight tags are
   named and skipped (five at most). A release that this copy records must
   also point to the recorded commit. A signed tag of the installed release
   that now points to another commit is reported and never installed.
   `--update` needs git 2.34+ and ssh-keygen and stops without them. A new
   release key would mean installing again with `curl … | sh`. This holds
   for an installed copy of 2026.10.3 or newer. The copy of 2026.10.2 or
   older updates once with its own rules (see [Update](#update)), so run
   `curl … | sh` once to switch over at once.
6. **A binary package** (2026.10.4 and newer, on its platforms). Its
   release's `SHA256SUMS` must carry a valid SSH signature by the release
   key in the namespace `erssi-release`, the package must match its sum
   there, and its `MANIFEST` must name that release, the commit this
   installer records for it (on `--update`: the commit of the signed tag
   found as in 5), the platform and the system's Perl. The step shows
   `signed · sha256 verified`, then `commit recorded` (or `commit of the
   signed tag`). A package of a release this copy does not record
   (`--ref shellter-vX.Y.Z`) is checked against the signature only, and
   the step says `release not recorded here`. The package is trusted as
   far as the release key is: the key signs the list of checksums, which
   pins the package, which names its commit.

### Checking the installer yourself

The release hook refuses an unsigned commit on `main`, so every commit
there is signed by the release key and the newest one can be checked. To
check the installer before you run it, take it from a clone instead of
`curl`. gpg is switched off for the check, as in the installer: git picks
the program from the signature, and an OpenPGP signature by any key in
your keyring would pass otherwise.

```sh
git clone --depth 1 https://github.com/y-o-o-z/erssi.git erssi-installer
cd erssi-installer
git -c gpg.program=false -c gpg.openpgp.program=false -c gpg.x509.program=false \
    -c gpg.format=ssh -c gpg.ssh.allowedSignersFile=utils/allowed_signers verify-commit HEAD
git log -1 --date=short --format='checked: %h %cd %s'
sed -n '/^RELEASES="/,/^"/p' shellter-install.sh | awk 'NF >= 2 { r = $1 } END { print "installs: " r }'
sh shellter-install.sh
```

Before the last command, check three things:

- `verify-commit` printed `Good "git" signature for
  136268860+y-o-o-z@users.noreply.github.com with ED25519 key
  SHA256:hF7dvX7vdTfqEsC9LHeujMoHf4NhWdqeBCvN6jXEDAw`.
- That fingerprint is the one you got another way: from the project
  website, from an earlier clone, or from the copy of an earlier install
  (`grep SHA256: ~/.local/opt/erssi/share/irssi/shellter-install.sh`). The
  clone checks the commit against a key from the same clone, so only that
  comparison shows the key is the real one.
- The release on the `installs:` line is the newest one on the [releases
  page](https://github.com/y-o-o-z/erssi/releases). A signed but older
  commit of `main` would install an older release.

To check a release tag by hand, in a clone (`git fetch --tags` in a depth-1
clone), with the same options:

```sh
git -c gpg.program=false -c gpg.openpgp.program=false -c gpg.x509.program=false \
    -c gpg.format=ssh -c gpg.ssh.allowedSignersFile=utils/allowed_signers verify-tag shellter-v2026.12.10
```

### Checking a binary package yourself

The release key for packages is the same key in the namespace
`erssi-release` (in `utils/allowed_signers` it is listed for `git`). For
release 2026.12.10 on Debian 13:

```sh
v=2026.12.10 p=debian13-amd64
base=https://github.com/y-o-o-z/erssi/releases/download/shellter-v$v
curl -fsSLO "$base/SHA256SUMS" -fsSLO "$base/SHA256SUMS.sig" -fsSLO "$base/erssi-$v-$p.tar.xz"
echo '136268860+y-o-o-z@users.noreply.github.com namespaces="erssi-release" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJmzPHTiL6dPEntggsVu9kJyAsY9KLaKNUW5kejyJOYS' > release_signers
ssh-keygen -Y verify -f release_signers -I 136268860+y-o-o-z@users.noreply.github.com \
    -n erssi-release -s SHA256SUMS.sig < SHA256SUMS
grep " erssi-$v-$p.tar.xz\$" SHA256SUMS | sha256sum -c -     # FreeBSD: sha256 -c <sum> erssi-$v-$p.tar.xz
tar -xJf "erssi-$v-$p.tar.xz" && cat "erssi-$v-$p/MANIFEST"
```

`ssh-keygen` must print `Good "erssi-release" signature for
136268860+y-o-o-z@users.noreply.github.com with ED25519 key
SHA256:hF7dvX7vdTfqEsC9LHeujMoHf4NhWdqeBCvN6jXEDAw` (the fingerprint you
got another way, as above), `sha256sum` must print `OK`, and the
`MANIFEST` must name `version=2026.12.10`, `tag=shellter-v2026.12.10`, your
platform and the commit of the release (`git rev-parse
'shellter-v2026.12.10^{commit}'` in a clone with the verified tag, or the
`RELEASES` line of a checked installer).

### Rebuilding a binary package yourself

The packages are reproducible: built from the same signed tag on the same
platform, with the same compiler and libraries, they are the same bytes.
So you need not trust the machine that built a package: build it again
and compare. In a clone of the repository, on the package's platform,
with the tools and libraries of a package build there (the package lists
of [releasing.md](releasing.md#binary-packages): every feature, git
2.34+, ssh-keygen, xz, python3 and libsodium for the full test suite):

```sh
git clone https://github.com/y-o-o-z/erssi.git && cd erssi
sh utils/build-binary.sh --verify ../erssi-$v-$p.tar.xz
```

`--verify` reads the tag from the package's `MANIFEST`, checks that the
tag is signed by the release key, builds the release again with that
release's own `utils/build-binary.sh` (the full test suite included, a
few minutes) and compares. It prints `reproduced: … is identical to the
build here` with the sha256 and exits 0; otherwise it says `NOT
reproduced`, lists the files that differ and exits 3 (exit 1: it could
not build it, nothing was compared). A difference usually means other
versions of the tools: from 2026.10.7 on, the `MANIFEST` records the
main ones, the compiler (`cc=`), `meson=`, `ninja=`, `strip=`, `xz=` and
the libraries (`libs=`), next to `perl_version=` and `libc=`, and
`--verify` shows the lines where the two builds differ.
A distribution update of a library between the release and your build
(a security fix of GLib, say) is enough to change the bytes, so a
difference is not by itself a sign of tampering; an identical build is
proof that the package is what its tag says.

## Files in ~/.erssi

erssi keeps its configuration in `~/.erssi/`, so it runs side by side with
irssi. Start it inside tmux so the session survives logging out.

The themes and the `startup` file erssi copies into `~/.erssi/` are updated
with erssi, like the configuration files of a system package: a copy you
have not changed is replaced by the new version on the next start; a copy
you changed (also by `/save -formats`) is never touched, and erssi says once
where the new version is. The sha256 of what erssi installed is kept in
`~/.erssi/default-files.sha256`. Symbolic links are left alone.

Every erssi from 2026.10.7 on holds a shared lock on `~/.erssi/erssi.lock`
while it runs (several erssi on one home all hold it), which tells
`--restore` that the home is in use. The file stays when erssi ends; the
lock goes with the process.

## Moving to another box

```sh
erssi --backup                      # ./erssi-backup-20261101-120000.tar.gz
erssi --backup ~/erssi.tar.gz --with-logs
erssi --backup --encrypt            # ./erssi-backup-20261101-120000.tar.gz.enc, asks for a passphrase
erssi --restore erssi-backup-20261101-120000.tar.gz --dry-run   # what it would restore
erssi --restore erssi-backup-20261101-120000.tar.gz
```

`erssi --backup [FILE]` puts your erssi home (`--home`, `~/.erssi` by
default) into one file; on the new box (or after a loss) `erssi --restore
FILE` puts it back. erssi runs the installer of its release for both
(`<prefix>/share/irssi/shellter-install.sh --backup` / `--restore`, also a
source install has it); on a new box without erssi yet, the installer
does it too, before the install:

```sh
curl -fsSL https://raw.githubusercontent.com/y-o-o-z/erssi/main/shellter-install.sh | sh -s -- --restore FILE
```

Losing the E2E keyring means a new key exchange with everyone, and people
see your key change: the backup keeps it.

**Encrypted.** `--encrypt` encrypts the backup with a passphrase you type
twice (no echo), so the file can be kept or copied where others might see
it: OpenSSL's format (`openssl enc`, AES-256-CBC, the key made from the
passphrase by PBKDF2 with 600000 rounds of SHA-256), the name ending in
`.tar.gz.enc`. `--restore` knows such a file and asks for the passphrase;
a wrong one, or a damaged file, changes nothing. Without the passphrase
nobody can read the backup, and nobody can restore it either: keep the
passphrase apart from the file. In a script, `--passphrase-file FILE`
gives it from the first line of a file only you can read. It needs
OpenSSL 1.1.1 or newer (every supported system has it). The automatic
backups (`backup_auto`) are not encrypted.

erssi can also make this backup by itself, once a day or a week, into a
directory of its own, keeping the newest few: `/set backup_auto daily`
([Automatic backups](configuration.md#automatic-backups)).

**What the backup holds.** Everything in the home that is your state:
`config`, `startup`, your themes, `scripts/` and the links in
`scripts/autorun/`, `help/`, `modules/`, the E2E keyring and its copies
(`rpe2e/keyring.json`, `keyring.json.bak-*`) and replay memory, the OTR keys
(`otr/`), the fe-web key and certificate (`fe-web-key.pem`,
`fe-web-cert.pem`), the credentials file (`.credentials`), `keepnick`,
`away.log`, `default-files.sha256` and the Mentions log
(`logs/mentions.log`).

**What it leaves out.** The IRC logs (`logs/` but the Mentions log), which
can be large: the backup says how much it left out, and `--with-logs`
takes them, with the debug logs (`sidepanels.log`,
`image-preview-debug.log`, `resize-*.log`). Always left out: the image
cache (`image_cache/`, made again), the `/upgrade` session file, lock
files (`*.lock`), sockets (`fe_web_socket`), FIFOs and devices. Only the
home is backed up: logs, a Mentions log or a `--config` file elsewhere are
not (a `--config` outside the home is named in the output), and neither
is what you keep outside it, such as `~/.tmux.conf`.

**Links.** A link that points to a file or directory of the home (the
links in `scripts/autorun`) stays a link: it is written down in the
backup and made again on restore, as a relative link (an absolute one
into the home becomes relative). A link out of the home is followed: the
backup holds what it points to, which comes back as a file or directory.
A link that leads nowhere, or to the home or above it, is left out with a
note.

**The file.** A tar archive with one directory
(`erssi-backup-YYYYMMDD-HHMMSS/`) that holds `MANIFEST` (erssi version,
date, the home it came from, every file, directory and link) and `home/`,
compressed with gzip (`.tar.gz`), or with xz when FILE ends in `.tar.xz`;
the base system tar of Debian and FreeBSD reads it (`tar -tzf FILE`). It is
written with mode 0600 from the start, under another name next to FILE,
and gets its name only once complete; an existing FILE (or a link there)
is never overwritten. The default name is in the current directory, or in
`~` when that is inside the home or not writable; FILE cannot be inside
the home. Before it gets its name, the file is checked as `--restore`
will check it, so a backup that would be refused on the new box is not
written. Names may hold any byte (UTF-8 or not) but a control character
or a backslash; `--backup` stops at such a name and asks to rename it.
**It holds your private keys and passwords** - see
[security.md](security.md#backups).

**Restoring.** `--restore` copies the archive into a directory of its own
next to the home (mode 0700) and works only on that copy, read once for
each step. It checks the copy before it unpacks anything:
only regular files and directories (no links, hard links, devices or
FIFOs), all below its one `erssi-backup-*` directory, no absolute name and
no `..`, and no more than fits into the free space next to the home. It
unpacks into a new directory next to the home and checks that against the
`MANIFEST` (the same files and directories, nothing more), checks each
link of the `MANIFEST` (each path once, none below or through another
link, relative, `../` first and names after, staying in the home and
leading to a file or directory of the backup through directories only;
once made, each is checked again to lead into the home), sets the modes (directories 0700, files 0600, files
that were executable 0700) and makes the links. Only then is the home
moved aside to `<home>.before-restore-YYYYMMDD-HHMMSS` (the output names
it) and the new one renamed into its place. A damaged, foreign or
malicious archive stops with "nothing was changed". A home that does not
exist yet is made; a home that is a link is restored where the link
points. A backup made by a newer erssi is restored with a warning
(settings this erssi does not know stay in the config, unused).
`--dry-run` does all the checks in a temporary directory and lists what
it would restore. The old home holds your old keys and passwords: remove
it once erssi works.

**Not while erssi runs.** `--restore` refuses while an erssi runs on that
home: one from 2026.10.7 on holds the lock on `erssi.lock` (checked with
perl, `flock` or FreeBSD's `lockf`), and an older one is found in the
process list (`ps`, or `/proc` on a Linux without `ps`): an erssi process of yours whose `--home` is that
home, or that has no `--home` and runs with a `HOME` whose `.erssi` it is
(its `HOME` read from `/proc` on Linux, elsewhere taken to be yours). The
two renames run while `--restore` holds the exclusive lock of the old
home's `erssi.lock` and of the new one's: an erssi from 2026.10.7 on that
starts at that moment waits for it (up to 2 s; still locked then, it runs
without the lock and says so), and one that started since the check
makes the restore stop with nothing changed. Limits: an older erssi
started between the check and the renames is not seen, an erssi of
another user or in another PID namespace (a container) is not in the
list, and one that names its home in another way (a relative `--home`, a
link to it) counts as running when relative and is missed when a link.
Without perl, `flock` or `lockf`, or on a file system without locks, the
renames run without the locks, with a warning. `--backup` works while erssi
runs; `/save` first if you changed settings since, as the backup takes
the files as they are on the disk. A log that erssi writes to while it is
read is named in the output and is in the backup as it was at that moment
(GNU tar says it changed; FreeBSD's tar takes it as it was when it began
reading it). The listings and messages of tar are read in the C locale,
so the language you run it in does not matter.

## Upgrading

`erssi --backup` before an upgrade keeps a copy of your setup to go back
to (see [Moving to another box](#moving-to-another-box)).

### From an older Shellter release

```sh
erssi --update           # in a shell: install the newest release
/upgrade                 # in the running erssi: load it
```

`erssi --update` installs the new release next to the one in use, with the
settings of your first install (see [Update](#update) for what it checks).
A running erssi is not affected until you type `/upgrade`. It then loads
the new version and keeps your windows and channels. Connections over
plain text stay up. TLS connections cannot be handed over to the new
process: each one reconnects once, and the channels see a quit
"[TLS] Client upgrade" and a join. Quitting and starting erssi again works
just as well.

If you update twice without `/upgrade`, the running erssi still needs the
release it was started from; `--keep` (2 by default) keeps it (see
[Binary packages](#binary-packages)). 1.3.x has its own notes:
[Upgrading from 1.3.x](#upgrading-from-13x).

### From a distribution package or irssi

erssi is its own program, `erssi`, with its own home, `~/.erssi`.
An irssi package and `~/.irssi` stay as they are, and erssi never reads
`~/.irssi`. To take your irssi setup along, copy `~/.irssi/config` (and
`scripts/` and your themes) into `~/.erssi/` before erssi first starts
there.

An erssi installed by a package manager, or by erssi-org's packages,
uses `~/.erssi` too, so the Shellter Edition starts with that
configuration (the changes from 1.3.x are listed below). Which `erssi`
runs is the first one in your `PATH`: `command -v erssi` should print
`~/.local/bin/erssi`. Such an erssi has no installer of this edition, so
its `--update` says "the installer … is missing - update with
shellter-install.sh, the way erssi was installed": update it with its
package manager, or remove it once the Shellter Edition works.

### From a source install

A source install made by the installer (`--source`, or a system without
packages) is updated the same way, with `erssi --update`. When a package
exists for your system, the update installs it into the same prefix:
from then on the prefix has the layout of a binary install (`releases/`,
`current`), and `--rollback` works. `--source` keeps building from source
on every update (until `--binary`).

A manual build ([Manual build](#manual-build)) is not managed by the
installer. Build the newer tag the same way, or switch: install with the
installer into its own prefix, then remove the manual build (`ninja -C
Build uninstall` in its build directory).

### Going back

- A binary install: `--rollback` with the installer of the installed
  release switches to the previous release, and again forward (see
  [Binary packages](#binary-packages)). Then `/upgrade`.
- Any install: `--ref shellter-vX.Y.Z` installs that release on purpose,
  also an older one.
- Your configuration: a newer release may add settings to
  `~/.erssi/config` that an older one does not know; they stay there,
  unused. `erssi --restore` brings back the backup made before the
  upgrade.

## Upgrading from 1.3.x

`erssi --update` on 1.3.10 or a 2026.10 release finds 2026.12.10. 1.3.9
and older have no `--update`: run the install command above again (with
the same `--prefix` and `--src` if you gave any), which builds the new
release in the same places. Your `~/.erssi/config` is kept; at the first
start erssi adds what changed, once:

- **The Shellter look stays.** Up to 1.3.10 it was built into erssi; now it
  comes from the default config of a new home. Your config gets the former
  values (theme, nick column width, nick and rank colours, hilight
  colours, WHOIS in the network window, the join count line, 24-bit
  colours) written into it for every setting it does not set yet, so
  nothing you see changes. Settings you set yourself are not touched.
  erssi says so in one line after the banner.
- **E2E statusbar item.** If your info bar is still the one erssi shipped,
  it gets the `e2e` item after `window`. A bar you changed keeps its items:
  `/statusbar additem -after window e2e info`.
- **Update statusbar item.** The same way, an info bar still matching the
  one erssi shipped gets the `update` item after `lag` (it shows a newer
  release while there is one and takes no space otherwise). A bar you
  changed keeps its items: `/statusbar additem -after lag update info`.
- **mentions.pl is built in now.** Its settings (`mentions_window`,
  `mentions_log`, `mentions_log_file`) move to the built-in Mentions
  window, and if the script was in `scripts/autorun` the log stays on.
  Loading the script only unloads it again with a notice; remove
  `~/.erssi/scripts/autorun/mentions.pl` to stop it.
- **Desktop notifications** (new) are off in an existing config:
  `/set term_notify auto` turns them on. The same goes for the Mentions
  log if you did not use mentions.pl: `/set mentions_log on`.
- **E2E with several networks:** keys are now kept per network, and an old
  key of a channel or query is blocked until `/e2e adopt` binds it to one
  network (see
  [End-to-end encryption](configuration.md#end-to-end-encryption)).

## When the install fails

Every step is one line; when a step fails the installer shows the end of
its log, `~/.local/state/erssi/install.log`. The cases seen most often:

- **"no ssh-keygen to check the signature of a binary package".** The
  installer cannot check a package without ssh-keygen, so it builds from
  source instead ("building from source instead"), and names the
  package that would let it take the ready-made one. On Debian and Ubuntu
  that is `sudo apt install openssh-client` (minimal images lack it), then
  run the installer again. The same holds for a missing sha256sum, xz,
  perl, or curl. `erssi --update` stops without ssh-keygen ("release
  signatures cannot be checked here") and names the install command to
  use instead.
- **A Perl module is missing.** On minimal AlmaLinux or Debian, perl may
  lack modules that only the tests of the release tools use, such as
  `Archive::Tar`. A source install does not run those tests (`meson test
  --no-suite tooling`, from 2026.10.7), so they no longer stop it. Without
  `ExtUtils::Embed` erssi builds without Perl scripts, and the installer
  says so ("Perl scripts not available - recommended: …", for example
  `perl-devel perl-ExtUtils-Embed` on dnf).
- **"packages that only the administrator can install".** On a user
  account the installer lists what is missing, with the command to give
  the administrator.
- **"tests failed: … - nothing was installed".** The message names the
  failed tests and where the full results are
  (`~/.local/src/erssi/Build/meson-logs/testlog.txt`). Please report it
  with that file (https://github.com/y-o-o-z/erssi/issues). Running the
  installer again with `--no-test` installs the build anyway: use it only
  as a last resort, and only for a test that cannot matter on your box. It
  is kept for later updates until `--test`.
- **The build is slow.** A source build takes about two minutes on a shell
  box, and about 15 minutes on a small VPS with one CPU. The ready-made
  packages take seconds: there are packages for Debian 12 and 13, Ubuntu
  24.04, FreeBSD 14 and 15 (amd64). When the installer builds from source
  on one of those, its output says why (see [Binary
  packages](#binary-packages)).
- **No network, or GitHub refuses.** The installer uses git and the
  download URLs of the releases, not the GitHub API, so the API's rate
  limit does not apply. When the repository cannot be reached it stops
  with "cannot reach …" or "cannot download … - nothing was changed; try
  again later". A package listed in the signed `SHA256SUMS` that cannot
  be downloaded means a source build with a warning (`--binary` stops
  instead). On a user account without network, pip cannot install meson
  or ninja into the venv ("pip could not install …").
- **"another installer is using …".** One installer at a time works on a
  prefix and a source directory. A lock left by an installer that was
  killed is taken over by the next run once that process is gone; the
  message says why a lock was not taken over and names the directory to
  remove if no installer is running (see [Options](#options)).

## Manual build

Debian / Ubuntu:

```sh
sudo apt install git gcc meson ninja-build pkgconf libglib2.0-dev libssl-dev \
  libperl-dev libutf8proc-dev libgcrypt20-dev libotr5-dev \
  libcurl4-openssl-dev libchafa-dev
```

FreeBSD (OpenSSL comes from the base system):

```sh
pkg install git meson ninja pkgconf glib perl5 utf8proc libgcrypt libotr curl chafa
```

Build, test and install:

```sh
git clone https://github.com/y-o-o-z/erssi.git && cd erssi
meson setup Build -Dprefix="$HOME/.local/opt/erssi" -Dwith-proxy=yes
ninja -C Build && meson test -C Build && ninja -C Build install
```

GLib (2.70 or newer) and OpenSSL are required, and Perl to build (the
build generates sources with it). Perl scripting (libperl), utf8proc,
libcurl + chafa (image preview) and libotr + libgcrypt (OTR) are detected
and used when present. For a system-wide install use
`-Dprefix=/usr/local` and `sudo ninja -C Build install`.
