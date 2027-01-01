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

