# Developer Guide

This document explains the live-squashfs clone architecture, edition configuration keys, chroot provisioning hooks, and procedures for extending Generic-OS.

Parent: [iso/README.md](../README.md)

## Live-Squashfs Clone Model

Calamares installs Generic-OS by cloning the live squashfs filesystem directly to the target disk (`unpackfs`). Every package, binary, service enablement, and `/etc/skel` configuration created during `lb build` ships offline inside the ISO.

```text
config.env (EDITIONS) -> build.sh -> for each edition x VARIANTS:
  editions/<name>.env -> sync dotfiles into config/includes.chroot/
                      -> stage stack lists + NVIDIA list (per variant)
                      -> stage Kali repo, verified key, pin, and tools (if KALI_REPO=1)
                      -> lb config (codename, archive areas, volume label)
                      -> lb build -> install package-lists
                                  -> execute chroot hooks (deploy/apps/kali/nvidia/services)
                                  -> compress squashfs + package Calamares ISO
                                  -> out/<suite>-<edition>-<variant>.iso
```

## Edition Configuration Keys (`editions/*.env`)

`build.sh` reads `EDITIONS` from `config.env`, sources each `editions/<name>.env`, and builds every listed GPU variant.

| Key | Purpose |
|---|---|
| `STACKS` | Space-separated stack names (`dev`, `security`, `gaming`) mapped to `variants/stacks/{30-dev,40-security,50-gaming}`. |
| `KALI_REPO` | Set to `1` to stage the pinned-low Kali repository and verified keyring for on-demand `apt install`. |
| `KALI_TOOLS` | Set to `1` to install the curated `extras/kali/kali-tools.list` during image build. |
| `BACKPORTS` | Set to `1` to stage official Debian backports (used for packages such as `gamescope`). |
| `APPS_TIERS` | Passed to `apps-cli.sh --tier` (empty installs all tiers; `1` installs core apps only). |
| `VARIANTS` | Space-separated GPU variants to build (`universal`, `nvidia`). |

## Chroot Hook and `/etc/skel` Pipeline

Because the target username is unknown at build time, user configurations deploy into `/etc/skel`, which Calamares copies into each new user's home directory.

`local_setup.sh` refuses to run as root and escalates via `sudo`. Because chroot hooks run as root, `0150-build-user` creates a temporary `lbbuild` user with `NOPASSWD` sudo and writable `/etc/skel`. Hooks execute `local_setup.sh` as `lbbuild` via `runuser`, and `9999-cleanup` restores root ownership and removes `lbbuild` plus its sudoers file.

| Hook / Stage | Responsibility |
|---|---|
| `build.sh` sync | Copies `dotfiles/config/system/` into `config/includes.chroot/` for `/etc` and `/usr/local`. |
| `0100-multiarch` | Enables `i386` multiarch and installs 32-bit packages that cannot run in early package lists. |
| `0150-build-user` | Creates temporary `lbbuild` user and sudoers entry for running `local_setup.sh`. |
| `0200-deploy-skel` | Runs `local_setup.sh deploy` as `lbbuild` with `HOME=/etc/skel` for configs, themes, and shell files. |
| `0300-deploy-apps` | Runs `scripts/apps-cli.sh validate && install` online so GPG and SHA-256 pins verify before embedding. |
| `0400-kali-tools` | Installs `extras/kali/kali-tools.list` per package (best-effort, `apt-mark manual`) when `KALI_TOOLS=1`. |
| `0450-gaming-extras` | Installs `gamescope` from `-t <suite>-backports` and `protontricks` into global `/opt/pipx` (no Flatpak). |
| `0500-terminal-skel` | Runs `local_setup.sh terminal` into `/etc/skel` for Oh My Zsh, TPM, Starship, and Neovim. |
| `0600-nvidia-bake` | Writes static NVIDIA cmdline, initramfs, and PM config using real `nvidia-current*` module names. |
| `0700-enable-services` | Runs `systemctl enable` only (never `systemctl start` inside chroot). |
| `0850-branding` | Hides KDE Welcome Center via `/etc/skel` `Hidden=true` override and rebrands Calamares to Generic OS. |
| `0860-offline-installer` | Replaces `calamares-bootloader-config` so offline installs do not call `apt-get` for GRUB, and widens `calamares-sources-final` to `contrib` and `non-free`. |
| `5025-nvidia-glx` | Verifies official NVIDIA `nvidia-open` GLVND (`nvidia.conf` `blacklist nouveau`) or restores Debian `glx -> /usr/lib/nvidia`, rebuilds initramfs, and verifies embedded NVIDIA modules. |
| `9999-cleanup` | Removes `lbbuild`, `/var/lib/dkms/mok.key`, `machine-id`, SSH host keys, and APT caches. |

## Extending Generic-OS

| Extension Task | Required Change |
|---|---|
| Add a third-party app | Add an entry to `../dotfiles/config/apps/apps.toml`; `0300-deploy-apps` installs it automatically. |
| Add Debian packages | Append to `config/package-lists/` (always-on) or `variants/stacks/` (per-edition). Put `:i386` packages in `0100-multiarch`. |
| Add a user config | Place the file under `../dotfiles/config/`; `0200-deploy-skel` deploys it into `/etc/skel`. |
| Modify an edition | Edit `editions/<name>.env`. `build.sh` stages named stack files non-destructively per run. |
| Add an edition | Create `editions/<name>.env` and append `<name>` to `EDITIONS` in `config.env`. |
| Add a GPU variant | Add `variants/<name>/` package lists and a staging branch in `build.sh` (`stage_lists`). |
| Curate Kali tools | Edit `extras/kali/kali-tools.list` (one package per line). |
| Tune bootloaders | Override templates in `config/bootloaders/isolinux/isolinux.cfg` (BIOS) and `config/bootloaders/grub-pc/config.cfg` (UEFI). Both default to 5-second auto-boot. |
| Customize branding | Update `0850-branding` or ship `includes.installer/etc/calamares/` (`settings.conf` + `branding/`). Volume IDs follow `GENOS_<EDITION>_<VAR>` in `auto/config`. |

## Related Developer Guides

- [BUILD-AND-RELEASE.md](BUILD-AND-RELEASE.md) — Container and host build procedures, speed tuning, suite upgrades, and zero-PII GitHub releases.
- [VALIDATION-AND-TROUBLESHOOTING.md](VALIDATION-AND-TROUBLESHOOTING.md) — Package verification, static and QEMU validation, Kali pin policy, Secure Boot MOK, and troubleshooting.
