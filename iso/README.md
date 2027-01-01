# Generic-OS ISO Builder

This hub documents the Debian 13 (`trixie`) ISO builder under `iso/`, including quick build commands, editions, validation entry points, and directory layout.

Parent: [README.md](../README.md)

## Quick Build

Containerized builds are recommended because the `debian:trixie` live-build toolchain runs isolated inside a `--privileged --rm` container (`container-build.sh` installs `podman` if missing).

```bash
cd iso
sudo ./container-build.sh             # Build all editions -> out/*.iso
sudo ./container-build.sh security    # Build one edition
sudo ./container-build.sh clean       # Remove build artifacts, keep cache/
sudo ./container-build.sh purge       # Remove build artifacts, cache/, and build image
```

To build directly on a Debian `trixie` host:

```bash
sudo apt install live-build rsync gpg curl
sudo ./build.sh                       # Build all editions in $EDITIONS -> out/*.iso
sudo ./build.sh security              # Build one edition
sudo ./build.sh clean                 # Reset the build tree
```

Default builds produce role-separated and specialist ISOs named `out/<suite>-<edition>-<variant>.iso`: `desktop` (`universal`, `nvidia`), `server` (`universal`), `vm` (`universal`), `everything` (`universal`, `nvidia`), `security` (`universal`), and `gaming` (`universal`, `nvidia`). Warm rebuilds reuse `cache/`, compress squashfs with zstd (`SQUASHFS_LEVEL`), and enable `dpkg` `force-unsafe-io` during chroot installation.

## Editions

Each edition is defined declaratively in `editions/<name>.env` and listed in `EDITIONS` inside `config.env`.

| Edition | Role / Desktop | Telemetry Mode | Stacks | App Tiers | GPU Variants |
|---|---|---|---|---|---|
| `desktop` | Workstation (Plasma 6) | `workstation` | `dev` | Tier 1 | `universal`, `nvidia` |
| `server` | Headless Server (no GUI) | `server` (raw) | Core security + SSH | None | `universal` |
| `vm` | Development VM (i3 + SPICE) | `workstation` | `dev` | Tier 1 | `universal` |
| `everything` | Full Workstation (Plasma 6) | `workstation` | `dev`, `security`, `gaming` | All | `universal`, `nvidia` |
| `security` | Security Workstation (Plasma 6) | `workstation` | `dev`, `security` (+ Kali) | All | `universal` |
| `gaming` | Gaming Workstation (Plasma 6) | `workstation` | `dev`, `gaming` | Tier 1 | `universal`, `nvidia` |

To update desktop configs or applications, edit files under `../dotfiles/config/` or `../dotfiles/config/apps/apps.toml` and rebuild.

## Quick Validation

Run static and runtime validation after building ISOs.

```bash
./check-packages.sh                   # Verify every Debian package list entry has an install Candidate
sudo ./validate-iso.sh                # Check ISO structure (no sudo) + squashfs contents (with sudo)
./validate-boot.sh                    # Boot each ISO in QEMU/KVM, capture screenshots, run guest checks
```

`validate-boot.sh` requires `qemu-system-x86_64`, `python3`, `xorriso`, and `/dev/kvm` access (`kvm` group or `sudo`). It saves `<name>.png` and `<name>.report.txt` under `out/boot-validate/`.

## Directory Layout

| Path | Purpose |
|---|---|
| `config.env` | Global build parameters (`DEBIAN_SUITE`, architecture, `EDITIONS`, `SQUASHFS_LEVEL`, `KALI_KEY_FPR`). |
| `editions/*.env` | Declarative edition definitions (stacks, app tiers, Kali flags, backports, GPU variants). |
| `container-build.sh` | Containerized builder (`podman`/`docker`); runs `build.sh` inside a `debian:trixie` image. |
| `build.sh` | Main orchestrator: syncs dotfiles, stages package lists and repos, runs `lb config` and `lb build`. |
| `auto/` | `live-build` `config`, `build`, and `clean` scripts. |
| `config/package-lists/*.list.chroot` | Always-on package lists (base, Plasma 6, universal GPU). |
| `config/hooks/normal/*.hook.chroot` | Chroot provisioning hooks (skel deploy, apps, Kali, gaming, NVIDIA, branding, cleanup). |
| `config/includes.chroot/` | Files copied directly into the live squashfs (populated during `build.sh`). |
| `variants/stacks/` | Optional package lists (`30-dev`, `40-security`, `50-gaming`) staged per edition. |
| `variants/nvidia/` | NVIDIA-only package list. |
| `extras/kali/` | Kali deb822 source file, low-priority pin (`-1` / `50`), and curated tool list. |
| `make-kali-key.sh` | Downloads and fingerprint-verifies the Kali archive signing key at build time. |
| `package-release.sh` | Audits ISO 9660 volume headers for zero PII, writes checksums/manifests, and splits `>1900 MiB` ISOs. |
| `out/` | Built ISO images and `boot-validate/` outputs. |

## Documentation Index

| Document | Scope |
|---|---|
| [docs/USER.md](docs/USER.md) | Selecting an ISO, creating USB media, offline installation, software catalog, and hardening |
| [docs/DEVELOPER.md](docs/DEVELOPER.md) | Live-squashfs architecture, edition keys, chroot hooks, and extending Generic-OS |
| [docs/BUILD-AND-RELEASE.md](docs/BUILD-AND-RELEASE.md) | Container/host build details, speed tuning, suite upgrades, and GitHub release packaging |
| [docs/VALIDATION-AND-TROUBLESHOOTING.md](docs/VALIDATION-AND-TROUBLESHOOTING.md) | Package checks, static and QEMU boot validation, Kali pins, MOK notes, and troubleshooting |
