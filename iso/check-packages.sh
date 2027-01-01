#!/usr/bin/env bash
# Verify every package referenced in the Debian package lists actually has an
# install candidate in the configured apt suite (catches packages that exist
# in metadata but can't be installed — e.g. removed-from-testing). Run on a
# host matching DEBIAN_SUITE with the same archive-areas. No root needed.
#
# NOTE: `apt-cache show` is NOT sufficient — it succeeds for packages with no
# installation candidate. We check the Candidate line, like apt-get install.
#
# When run unprivileged on a host whose /etc/apt lacks contrib/non-free for
# DEBIAN_SUITE, automatically spins up an isolated temporary apt sandbox
# (no root required) matching config.env's DEBIAN_SUITE + ARCHIVE_AREAS.
#
# Kali tools (extras/kali/kali-tools.list) are not checked: they resolve only
# against the Kali repo, which isn't on the build/validation host.
set -euo pipefail
cd "$(dirname "$0")"

if [ -f ./config.env ]; then
  # shellcheck source=/dev/null
  . ./config.env
fi
SUITE="${DEBIAN_SUITE:-trixie}"
AREAS="${ARCHIVE_AREAS:-main contrib non-free non-free-firmware}"
MIRROR="${DEBIAN_MIRROR:-https://deb.debian.org/debian}"

APT_OPTS=()
_SANDBOX_DIR=""
_cleanup_sandbox() { [ -n "${_SANDBOX_DIR:-}" ] && rm -rf "$_SANDBOX_DIR" || true; }
trap _cleanup_sandbox EXIT

# Detect whether host apt already indexes contrib + non-free for $SUITE.
# If not, spin up a zero-root isolated apt state dir mirroring CI's debian.sources.
host_has_nonfree=0
if apt-cache policy nvidia-driver 2>/dev/null | awk '/Candidate:/{print $2}' | grep -vqE '^(|\(none\))$'; then
  host_has_nonfree=1
fi
if [ "$host_has_nonfree" = 0 ] && [ "$(id -u)" != 0 ]; then
  _SANDBOX_DIR="$(mktemp -d /tmp/genericos-apt-chk.XXXXXX)"
  mkdir -p "$_SANDBOX_DIR/lists/partial" "$_SANDBOX_DIR/sources.list.d" "$_SANDBOX_DIR/cache/archives/partial"
  printf 'deb %s %s %s\n' "$MIRROR" "$SUITE" "$AREAS" > "$_SANDBOX_DIR/sources.list"
  APT_OPTS=(
    -o "Dir::Etc::sourcelist=$_SANDBOX_DIR/sources.list"
    -o "Dir::Etc::sourceparts=$_SANDBOX_DIR/sources.list.d"
    -o "Dir::State::lists=$_SANDBOX_DIR/lists"
    -o "Dir::State::status=/var/lib/dpkg/status"
    -o "Dir::Cache=$_SANDBOX_DIR/cache"
  )
  apt-get "${APT_OPTS[@]}" update -qq
fi

mapfile -t lists < <(ls config/package-lists/*.list.chroot \
                        variants/desktops/*.list.chroot \
                        variants/stacks/*.list.chroot \
                        variants/nvidia/*.list.chroot 2>/dev/null)
pkgs=$(cat "${lists[@]}" 2>/dev/null | grep -vE '^\s*#' | sed 's/#.*//' \
        | tr -d ' \t' | grep -vE '^$' | sort -u)

bad=()
for p in $pkgs; do
  cand=$(apt-cache "${APT_OPTS[@]}" policy "$p" 2>/dev/null | awk '/Candidate:/{print $2}')
  if [ -z "$cand" ] || [ "$cand" = "(none)" ]; then bad+=("$p"); fi
done

n=$(printf '%s\n' "$pkgs" | grep -c .)
if [ ${#bad[@]} -eq 0 ]; then
  echo "OK: all $n Debian packages have an install candidate ($SUITE: $AREAS)."
else
  echo "FAIL: ${#bad[@]}/$n package(s) have NO install candidate:"
  printf '  - %s\n' "${bad[@]}"
  exit 1
fi
