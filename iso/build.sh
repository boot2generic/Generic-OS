#!/usr/bin/env bash
# Top-level ISO builder. Run from a Debian host matching $DEBIAN_SUITE.
#
#   sudo ./build.sh                  # build every edition in $EDITIONS (config.env)
#   sudo ./build.sh security         # build one edition (all its variants)
#   sudo ./build.sh gaming nvidia    # build one edition/variant only
#   sudo ./build.sh clean            # lb clean + drop synced includes/lists
#
# The dotfiles live in the `dotfiles/` git submodule (sibling of iso/). By
# default each build pulls the latest dotfiles (submodule tracks main) so
# ISOs always reflect the newest pushed dotfiles — and ABORTS if that pull
# can't complete (offline, dirty/diverged checkout) rather than silently
# building from stale dotfiles. Set NO_UPDATE_DOTFILES=1 to explicitly build
# from whatever is currently checked out.
#
# An edition is defined in editions/<name>.env (stacks, app tiers, Kali
# settings, GPU variants). Output: out/<suite>-<edition>-<variant>.iso
set -euo pipefail

ISO_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$ISO_DIR/.." && pwd)"
REPO_DIR="$PROJECT_DIR/dotfiles"            # the dotfiles git submodule
cd "$ISO_DIR"
# shellcheck source=/dev/null
. ./config.env

[[ $EUID -eq 0 ]] || { echo "build.sh must run as root (live-build needs it)"; exit 1; }
command -v lb >/dev/null || { echo "install live-build: apt install live-build"; exit 1; }

# When an apt cache proxy is configured, also route the bootstrap (debootstrap)
# stage through it — debootstrap honors http_proxy, and auto/config drops the
# mirror to http so the proxy can actually cache. apt GPG-verifies regardless.
# Only http_proxy: apt-cacher-ng is an apt cache, not a general HTTPS forward
# proxy, so exporting https_proxy would break the HTTPS git pull below and any
# TLS third-party repo. The dotfiles pull is shielded from it explicitly.
# Deterministic, zero-PII build environment so no host hostname, timezone,
# or build-user identity leaks into ISO headers, kernel/DKMS logs, or timestamps.
export TZ="UTC"
export LC_ALL="C.UTF-8"
export HOSTNAME="genericos"
export KBUILD_BUILD_USER="builder"
export KBUILD_BUILD_HOST="genericos"
if [[ -z "${SOURCE_DATE_EPOCH:-}" ]]; then
  SOURCE_DATE_EPOCH="$(git -C "$PROJECT_DIR" log -1 --format=%ct 2>/dev/null || echo 1735689600)"
  export SOURCE_DATE_EPOCH
fi

if [[ -n "${APT_PROXY:-}" ]]; then
  export http_proxy="$APT_PROXY"
fi

# --- progress / logging helpers -------------------------------------------
if [[ -t 1 ]]; then
  c_b=$'\033[1;36m'; c_g=$'\033[1;32m'; c_y=$'\033[1;33m'; c_0=$'\033[0m'
else
  c_b=; c_g=; c_y=; c_0=
fi
ts()   { date +%H:%M:%S; }
say()  { printf '%s[%s]%s %s\n' "$c_b" "$(ts)" "$c_0" "$*"; }
ok()   { printf '%s[%s] ✓ %s%s\n' "$c_g" "$(ts)" "$*" "$c_0"; }
warn() { printf '%s[%s] ! %s%s\n' "$c_y" "$(ts)" "$*" "$c_0"; }

# Ensure the dotfiles submodule is present and (by default) up to date.
update_dotfiles() {
  if [[ ! -e "$REPO_DIR/local_setup.sh" ]]; then
    echo "dotfiles submodule not initialized — run: git -C '$PROJECT_DIR' submodule update --init"
    exit 1
  fi
  if [[ "${NO_UPDATE_DOTFILES:-0}" == 1 ]]; then
    say "dotfiles: using checked-out submodule (NO_UPDATE_DOTFILES=1)"
    return 0
  fi
  # Run git as the invoking user: the repo is user-owned (avoids git's
  # "dubious ownership" refusal under sudo) and uses that user's config.
  # GIT_TERMINAL_PROMPT=0 → never block on a credential prompt.
  # http_proxy= https_proxy= : never route the github HTTPS fetch through the
  # apt cache proxy (it can't CONNECT to arbitrary TLS hosts) — that would make
  # the pull fail and silently fall back to stale dotfiles.
  local git_as=(env GIT_TERMINAL_PROMPT=0 http_proxy= https_proxy= git)
  [[ -n "${SUDO_USER:-}" ]] && git_as=(sudo -u "$SUDO_USER" env GIT_TERMINAL_PROMPT=0 http_proxy= https_proxy= git)

  # Pull over HTTPS instead of the configured SSH URL. SSH under sudo HANGS:
  # sudo strips SSH_AUTH_SOCK (no agent) and the BatchMode env, so git's ssh
  # blocks on a host-key/auth prompt until the timeout fires. The repo is
  # public, so HTTPS needs no keys/agent and can't prompt. .gitmodules is left
  # untouched (clones still use SSH); we only override the URL for this fetch.
  local url https
  url=$(git config -f "$PROJECT_DIR/.gitmodules" submodule.dotfiles.url 2>/dev/null || true)
  https=$(printf '%s' "$url" | sed -E 's#^git@github\.com:#https://github.com/#; s#^ssh://git@github\.com/#https://github.com/#')
  case "$https" in
    https://*) ;;
    *) warn "can't derive an https URL for dotfiles ($url) — using checked-out version"; return 0 ;;
  esac

  # HARD-FAIL when the update can't complete: a warn-and-continue here once
  # shipped ISOs from silently stale dotfiles (dirty tree/offline made the
  # ff-only merge fail and nobody noticed the warn scroll past). Building
  # from the current checkout is still available — but only as an EXPLICIT
  # choice via NO_UPDATE_DOTFILES=1.
  say "dotfiles: pulling latest over https (≤60s)…"
  "${git_as[@]}" -C "$REPO_DIR" checkout -q main 2>/dev/null || true
  if ! timeout 60 "${git_as[@]}" -C "$REPO_DIR" \
        -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 \
        fetch --quiet "$https" main; then
    echo "ERROR: could not fetch latest dotfiles from $https (offline?)."
    echo "       To build from the current checkout instead: sudo NO_UPDATE_DOTFILES=1 ./build.sh …"
    exit 1
  fi
  if ! "${git_as[@]}" -C "$REPO_DIR" merge --ff-only --quiet FETCH_HEAD; then
    echo "ERROR: dotfiles checkout cannot fast-forward to the fetched main (dirty or diverged):"
    "${git_as[@]}" -C "$REPO_DIR" status --short | sed 's/^/         /' | head -10
    echo "       Commit/stash + push in dotfiles/, or build the current checkout with NO_UPDATE_DOTFILES=1."
    exit 1
  fi
  ok "dotfiles at $("${git_as[@]}" -C "$REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')"
}

LISTS="config/package-lists"
INC="config/includes.chroot"
INC_BP="config/includes.chroot_before_packages"   # staged, build-only (force-unsafe-io)
GENERATED_LISTS="10-desktop-plasma 10-desktop-i3 10-server-headless 20-gpu-universal 25-gpu-nvidia 30-dev 40-security 50-gaming"

clear_generated_lists() { for l in $GENERATED_LISTS; do rm -f "$LISTS/$l.list.chroot"; done; }
# live.list.chroot is lb-config-generated too (container-build.sh's clean and
# .gitignore already treat it that way) — drop it on clean for consistency.
clean() { ./auto/clean || true; rm -rf "${INC:?}/etc" "${INC:?}/usr" "${INC:?}/opt" "${INC_BP:?}"; clear_generated_lists; rm -f "$LISTS/live.list.chroot"; }

stack_file() { case "$1" in dev) echo 30-dev;; security) echo 40-security;; gaming) echo 50-gaming;; *) return 1;; esac; }

sync_dotfiles() {                   # $1=variant
  local var="${1:-universal}"
  mkdir -p "$INC/etc" "$INC/usr" "$INC/opt/dotfiles"
  # System drop-ins (/etc, /usr/local) baked verbatim with root:root ownership
  # and group/world-write stripped (immune to host umask/virtiofs mode drift).
  rsync -a --delete --chown=root:root --chmod=Dg-w,Fg-w,o-w "$REPO_DIR/config/system/etc/" "$INC/etc/"
  rsync -a --delete --chown=root:root --chmod=Dg-w,Fg-w,o-w "$REPO_DIR/config/system/usr/" "$INC/usr/"
  rsync -a --delete --chown=root:root --chmod=Dg-w,Fg-w,o-w \
    --exclude='.git' --exclude='bundle/' --exclude='.research/' \
    --exclude='config/apps/.locks/' \
    --exclude='__pycache__/' --exclude='*.pyc' --exclude='*.log' \
    --exclude='/diagnostic.sh' --exclude='/fix-wayland.sh' --exclude='/preflight-wayland.sh' \
    "$REPO_DIR/" "$INC/opt/dotfiles/"

  # Ensure staged system helper scripts are executable even if rsynced from a
  # filesystem that stripped mode bits.
  chmod 0755 \
    "$INC/usr/local/bin/cyberpunk-dock-handler.sh" \
    "$INC/usr/local/lib/dotfiles/seclog-append" \
    "$INC/usr/local/lib/dotfiles/critfile-hashes" \
    "$INC/usr/local/lib/dotfiles/disk-boot-probe" \
    "$INC/usr/local/lib/dotfiles/net-defense-probe" \
    "$INC/usr/local/lib/dotfiles/allowlist-ledgerctl" \
    "$INC/usr/local/lib/dotfiles/threat-intel-update" \
    "$INC/usr/local/lib/dotfiles/apt-post-invoke-sync" \
    "$INC/usr/local/lib/dotfiles/nvidia-open-dkms-compat.sh" \
    "$INC/usr/lib/systemd/system-sleep/cyberpunk-suspend.sh" \
    "$INC/opt/dotfiles/local_setup.sh" \
    "$INC/opt/dotfiles/config/conky/capture_data.py" \
    "$INC/opt/dotfiles/config/conky/inbound_data.py" \
    "$INC/opt/dotfiles/config/conky/allowlists_data.py" \
    "$INC/opt/dotfiles/config/conky/sectop.py" \
    "$INC/opt/dotfiles/config/plasma/configure-power.sh" \
    "$INC/opt/dotfiles/config/plasma/configure-steam-wayland.sh" \
    "$INC/opt/dotfiles/config/plasma/sync-lockscreen-wallpaper.py" \
    "$INC/opt/dotfiles/config/plasma/kscreen-baseline.py" \
    "$INC/opt/dotfiles/config/i3/scripts/toggle-notes.sh" \
    "$INC/opt/dotfiles/config/i3/scripts/power-policy.sh" \
    "$INC/opt/dotfiles/config/i3/scripts/toggle-sectop.sh" \
    "$INC/opt/dotfiles/config/polybar/scripts/security-status.sh" \
    "$INC/opt/dotfiles/config/plasma/securitypanel/poller.py" \
    "$INC/opt/dotfiles/config/plasma/securitypanel/auto_baseline.py" \
    "$INC/opt/dotfiles/scripts/apps-cli.sh" \
    "$INC/opt/dotfiles/scripts/audit.sh" \
    "$INC/opt/dotfiles/scripts/dotfiles-doctor.sh" \
    "$INC/opt/dotfiles/scripts/egress-lan-ctl.sh" \
    "$INC/opt/dotfiles/scripts/install-apps.sh" \
    "$INC/opt/dotfiles/scripts/install-deps.sh" \
    "$INC/opt/dotfiles/scripts/install-nvidia.sh" \
    "$INC/opt/dotfiles/scripts/install-shell.sh" \
    "$INC/opt/dotfiles/scripts/provision-server.sh" \
    "$INC/opt/dotfiles/scripts/verify-pins.sh" \
    "$INC/opt/dotfiles/scripts/yubikey-pam.sh" \
    "$INC/opt/dotfiles/scripts/sandbox-run.sh" \
    "$INC/opt/dotfiles/scripts/usbguard-ctl.sh" \
    "$INC/opt/dotfiles/scripts/secureboot-mok.sh" \
    "$INC/opt/dotfiles/scripts/policy-auth.sh" \
    "$INC/opt/dotfiles/scripts/forensic-scan.sh" \
    "$INC/opt/dotfiles/scripts/notes-ctl.sh" \
    "$INC/opt/dotfiles/scripts/security-audit.sh" \
    "$INC/opt/dotfiles/scripts/install-ai-tools.sh" \
    "$INC/opt/dotfiles/tests/run-tests.sh" \
    2>/dev/null || true

  # Stage offline CLI/TUI server installer into /usr/local/sbin so headless
  # server ISOs can install offline without Calamares or X11.
  if [[ -f "$ISO_DIR/extras/installer/generic-os-install" ]]; then
    install -D -m 0755 -o root -g root "$ISO_DIR/extras/installer/generic-os-install" \
      "$INC/usr/local/sbin/generic-os-install"
  fi

  # Stage canonical zero-PII /etc/hostname and /etc/hosts in includes.chroot so
  # live-build never leaves a 0-byte /etc/hosts or leaks build-host hostname.
  printf 'genericos\n' > "$INC/etc/hostname"
  cat > "$INC/etc/hosts" <<'EOF'
127.0.0.1	localhost
127.0.1.1	genericos

::1     localhost ip6-localhost ip6-loopback
ff02::1 ip6-allnodes
ff02::2 ip6-allrouters
EOF

  # Stage NVIDIA Wayland environment drop-in ONLY on the nvidia variant;
  # shipping __GLX_VENDOR_LIBRARY_NAME=nvidia on universal (AMD/Intel) ISOs
  # breaks GLX/EGL initialization.
  if [[ "$var" != nvidia ]]; then
    rm -f "$INC/etc/environment.d/95-nvidia-wayland.conf"
  fi

  # Do NOT pre-bake the app apt-source descriptors from config/system: they're
  # templates the apps adapter deploys itself (with $(distro_codename)
  # substitution) during the 0300 hook. Baking them raw puts an unsubstituted
  # mullvad source into /etc/apt, which breaks apt-get update in earlier hooks.
  # The adapter recreates the correct sources for whatever apps it installs;
  # our kali/backports sources are staged separately after this.
  rm -f "$INC"/etc/apt/sources.list.d/*.sources "$INC"/etc/apt/sources.list.d/*.list 2>/dev/null || true

  # Build-only: non-interactive dpkg conffile handling. A package installed in a
  # hook (e.g. kali-defaults) may ship a file we already deployed to /etc/skel
  # (.zshrc) — dpkg would then block on an interactive conffile prompt, which
  # has no stdin in the build and aborts. Keep OUR version (confold) silently.
  # Removed from the final image by 9999-cleanup so the installed system's apt
  # behaves normally.
  mkdir -p "$INC/etc/apt/apt.conf.d"
  cat > "$INC/etc/apt/apt.conf.d/90dotfiles-build" <<'EOF'
Dpkg::Options { "--force-confdef"; "--force-confold"; };
Dpkg::Use-Pty "0";
Acquire::Languages "none";
EOF

  # With an apt cache proxy, apt's https method falls back to the http proxy
  # setting and tries to CONNECT-tunnel TLS repos (Mullvad, Signal) through
  # apt-cacher-ng — which denies it (403), so those repos never refresh during
  # hooks. Pin https to DIRECT for the build: TLS repos bypass the cache (it
  # couldn't cache them anyway). Removed with the rest of this file by 9999.
  if [[ -n "${APT_PROXY:-}" ]]; then
    printf 'Acquire::https::Proxy "DIRECT";\n' >> "$INC/etc/apt/apt.conf.d/90dotfiles-build"
  fi

  # Build-only speed: tell dpkg to skip fsync during the build (the chroot is
  # ephemeral, so durability doesn't matter). Big win on package install/config.
  # Staged in includes.chroot_before_packages so it's active for the BASE
  # install too; removed from the image by 9999-cleanup.
  mkdir -p "$INC_BP/etc/dpkg/dpkg.cfg.d"
  printf 'force-unsafe-io\n' > "$INC_BP/etc/dpkg/dpkg.cfg.d/force-unsafe-io"

  # Stage NVIDIA open DKMS Linux 6.12.100+ pci_resize_resource compat shim BEFORE
  # package installation so DKMS postinst succeeds even on Debian 13 6.12.117+.
  if [[ -f "$REPO_DIR/config/system/etc/dkms/nvidia-current-open.conf" \
        && -f "$REPO_DIR/config/system/usr/local/lib/dotfiles/nvidia-open-dkms-compat.sh" ]]; then
    install -D -m 0644 "$REPO_DIR/config/system/etc/dkms/nvidia-current-open.conf" \
      "$INC_BP/etc/dkms/nvidia-current-open.conf"
    install -D -m 0755 "$REPO_DIR/config/system/usr/local/lib/dotfiles/nvidia-open-dkms-compat.sh" \
      "$INC_BP/usr/local/lib/dotfiles/nvidia-open-dkms-compat.sh"
  fi
}

stage_lists() {                     # $1=stacks  $2=variant  $3=desktop
  local s f desktop="${3:-plasma}"
  clear_generated_lists
  case "$desktop" in
    plasma)
      cp "variants/desktops/10-desktop-plasma.list.chroot" "$LISTS/"
      cp "variants/desktops/20-gpu-universal.list.chroot" "$LISTS/"
      ;;
    i3)
      cp "variants/desktops/10-desktop-i3.list.chroot" "$LISTS/"
      cp "variants/desktops/20-gpu-universal.list.chroot" "$LISTS/"
      ;;
    headless)
      cp "variants/desktops/10-server-headless.list.chroot" "$LISTS/"
      ;;
    *)
      echo "build.sh: unknown DESKTOP '$desktop' (have: plasma, i3, headless)"
      exit 1
      ;;
  esac
  # Hard-fail on an unknown/typo'd stack rather than silently shipping an ISO
  # missing that stack's packages.
  for s in $1; do
    f=$(stack_file "$s") || { echo "build.sh: unknown stack '$s' in edition (have: dev security gaming)"; exit 1; }
    cp "variants/stacks/$f.list.chroot" "$LISTS/"
  done
  [[ "$2" == nvidia ]] && cp variants/nvidia/25-gpu-nvidia.list.chroot "$LISTS/"
  return 0
}

stage_kali() {                      # $1=KALI_REPO  $2=KALI_TOOLS
  [[ "$1" == 1 ]] || return 0
  ./make-kali-key.sh
  install -D -m0644 cache/kali-archive-keyring.gpg "$INC/etc/apt/keyrings/kali-archive-keyring.gpg"
  install -D -m0644 extras/kali/kali.sources       "$INC/etc/apt/sources.list.d/kali.sources"
  install -D -m0644 extras/kali/kali-pin.pref      "$INC/etc/apt/preferences.d/kali-pin"
  [[ "$2" == 1 ]] && install -D -m0644 extras/kali/kali-tools.list "$INC/etc/dotfiles-kali-tools.list"
  return 0
}

stage_backports() {                 # $1=BACKPORTS
  [[ "$1" == 1 ]] || return 0
  # Official Debian backports (no key/pin needed — debian-archive-keyring +
  # apt's auto NotAutomatic pin). Codename templated from DEBIAN_SUITE.
  mkdir -p "$INC/etc/apt/sources.list.d"
  sed "s/@SUITE@/${DEBIAN_SUITE}/g" extras/backports/backports.sources.in \
    > "$INC/etc/apt/sources.list.d/backports.sources"
  return 0
}

stage_nvidia_repo() {               # $1=variant
  [[ "$1" == nvidia && "$DEBIAN_SUITE" == trixie ]] || return 0
  local kr="$INC/etc/apt/keyrings/nvidia-cuda-keyring.asc"
  local want_fp="02182E60104FCDC26EAE1B8597A5D4CB8793F200"
  if [[ ! -f "$kr" ]]; then
    echo "FATAL: $kr missing — cannot stage official NVIDIA Debian 13 repository" >&2
    exit 1
  fi
  local fps nkeys
  fps="$(gpg --show-keys --with-colons "$kr" 2>/dev/null \
    | awk -F: '/^pub:/ {p=1; next} /^sub:/ {p=0} /^fpr:/ && p {print $10; p=0}')"
  nkeys="$(printf '%s\n' "$fps" | grep -c .)"
  if [[ "$nkeys" -ne 1 || "$fps" != "$want_fp" ]]; then
    echo "FATAL: $kr GPG fingerprint mismatch (got '${fps:-<empty>}', want '${want_fp}')" >&2
    exit 1
  fi
  mkdir -p "$INC/etc/apt/sources.list.d" "$INC/etc/apt/preferences.d"
  cat > "$INC/etc/apt/sources.list.d/nvidia-cuda.sources" <<'EOF'
# Managed by Generic-OS iso/build.sh (stage_nvidia_repo).
# Official NVIDIA Debian 13 repository (latest Wayland explicit-sync open drivers).
Types: deb
URIs: https://developer.download.nvidia.com/compute/cuda/repos/debian13/x86_64/
Suites: /
Signed-By: /etc/apt/keyrings/nvidia-cuda-keyring.asc
EOF
  cat > "$INC/etc/apt/preferences.d/50-dotfiles-nvidia-cuda" <<'EOF'
# Managed by Generic-OS iso/build.sh (stage_nvidia_repo).
Package: dkms dh-dkms dkms-*
Pin: origin developer.download.nvidia.com
Pin-Priority: 100

Package: *
Pin: origin developer.download.nvidia.com
Pin-Priority: 995
EOF
  chmod 0644 "$INC/etc/apt/sources.list.d/nvidia-cuda.sources" \
             "$INC/etc/apt/preferences.d/50-dotfiles-nvidia-cuda"
  return 0
}

stage_env() {                       # $1=edition $2=app-tiers $3=kali-tools $4=backports $5=gaming $6=variant $7=role $8=desktop $9=telemetry-mode
  printf 'EDITION=%s\nAPPS_TIERS=%s\nKALI_TOOLS=%s\nBACKPORTS=%s\nGAMING=%s\nVARIANT=%s\nSUITE=%s\nROLE=%s\nDESKTOP=%s\nTELEMETRY_MODE=%s\n' \
    "$1" "${2:-}" "${3:-0}" "${4:-0}" "${5:-0}" "${6:-universal}" "$DEBIAN_SUITE" \
    "${7:-desktop}" "${8:-plasma}" "${9:-workstation}" > "$INC/etc/dotfiles-iso.env"
}

build_one() {                       # $1=edition  [$2=variant (default: all)]
  local e="$1" want="${2:-}" v gaming=0
  ROLE="desktop"; DESKTOP="plasma"; TELEMETRY_MODE="workstation"
  STACKS=""; KALI_REPO=0; KALI_TOOLS=0; BACKPORTS=0; APPS_TIERS=""; VARIANTS=""
  # shellcheck source=/dev/null
  . "editions/$e.env"
  if [[ -n "$want" && " $VARIANTS " != *" $want "* ]]; then
    echo "build.sh: edition '$e' has no variant '$want' (have: $VARIANTS)"; exit 1
  fi
  [[ " $STACKS " == *" gaming "* ]] && gaming=1
  for v in ${want:-$VARIANTS}; do
    local t0=$SECONDS
    printf '%s\n%s═══ %s / %s  (role=%s desktop=%s suite=%s)  stacks:[%s] kali:%s ═══%s\n' \
      "" "$c_b" "$e" "$v" "$ROLE" "$DESKTOP" "$DEBIAN_SUITE" "$STACKS" "$KALI_REPO" "$c_0"
    say "[1/5] cleaning previous build state…";            ./auto/clean || true
    say "[2/5] syncing dotfiles into chroot tree…";        sync_dotfiles "$v"
    say "[3/5] staging package lists + Kali/backports/extras…"; stage_lists "$STACKS" "$v" "$DESKTOP"; stage_kali "$KALI_REPO" "$KALI_TOOLS"; stage_backports "$BACKPORTS"; stage_nvidia_repo "$v"; stage_env "$e" "$APPS_TIERS" "$KALI_TOOLS" "$BACKPORTS" "$gaming" "$v" "$ROLE" "$DESKTOP" "$TELEMETRY_MODE"
    say "[4/5] lb config (resolving live-build tree)…";    EDITION="$e" VARIANT="$v" ./auto/config
    say "[5/5] lb build — the long stage: bootstrap → packages → hooks → squashfs → ISO"
    say "      (progress streams below + heartbeat every 30s; full log: iso/build.log)"
    ./auto/build
    mkdir -p out
    local iso="out/${DEBIAN_SUITE}-${e}-${v}.iso"
    mv -f live-image-*.iso "$iso"
    # Built under sudo → root-owned; hand back to the invoking user.
    [[ -n "${SUDO_USER:-}" ]] && chown "$SUDO_USER":"$(id -gn "$SUDO_USER")" "$iso" 2>/dev/null || true
    ok "$e/$v built in $(( (SECONDS-t0)/60 ))m$(( (SECONDS-t0)%60 ))s → $iso"
  done
}

case "${1:-}" in
  clean) clean; exit 0 ;;
  "")    update_dotfiles; for e in $EDITIONS; do build_one "$e"; done ;;
  *)     # Extra args beyond <edition> [<variant>] used to be silently ignored
         # (…and '<edition> nvidia' built BOTH variants) — reject them instead.
         [[ $# -le 2 ]] || { echo "usage: sudo ./build.sh [<edition> [<variant>] | clean]"; exit 1; }
         if [[ -f "editions/$1.env" ]]; then update_dotfiles; build_one "$1" "${2:-}";
         else echo "unknown edition '$1' (have: $(cd editions && echo *.env | sed 's/\.env//g'))"; exit 1; fi ;;
esac
