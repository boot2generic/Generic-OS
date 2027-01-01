# Generic-OS

Generic-OS builds custom Debian 13 (`trixie`) installable ISOs with a themed KDE Plasma 6 Wayland desktop, applications, services, and dotfiles preinstalled. Fresh installations boot into a configured system and install with zero internet access.

The online build host downloads current packages and embeds them into a Debian `live-build` squashfs image. Calamares installs the operating system by cloning that live filesystem to disk. User dotfiles live in the `dotfiles/` Git submodule (`boot2generic/dotfiles`, branch `main`) and are staged into `/etc/skel`.

## Included Security Architecture

Every edition includes the 37-check `org.dotfiles.securitypanel` desktop HUD, the `sectop` terminal console, and the Bubblewrap `sbx` sandbox. Live-USB sessions keep `usbguard.service` disabled and omit build-host MOK and policy private keys so unknown hardware does not lock out input devices. After installation, run `./local_setup.sh harden` from `/opt/dotfiles` to activate full hardware-bound hardening.

## Edition Matrix

Each edition is defined declaratively in `iso/editions/<name>.env` and separated by machine role (`desktop`, `server`, `vm`) alongside specialist workstation builds (`everything`, `security`, `gaming`).

| Edition | Role / Desktop | Telemetry Mode | Stacks | App Tiers | GPU Variants |
|---|---|---|---|---|---|
| `desktop` | Workstation (Plasma 6 Wayland) | `workstation` | `dev` | Tier 1 | `universal`, `nvidia` |
| `server` | Headless Server (zero X11/Wayland) | `server` (raw) | Core security + SSH | None | `universal` |
| `vm` | Development VM (i3 + Xorg + SPICE) | `workstation` | `dev` | Tier 1 | `universal` |
| `everything` | Full Workstation (Plasma 6 Wayland) | `workstation` | `dev`, `security`, `gaming` | All | `universal`, `nvidia` |
| `security` | Security Workstation (Plasma 6 + Kali) | `workstation` | `dev`, `security` (+ Kali) | All | `universal` |
| `gaming` | Gaming Workstation (Plasma 6 + Steam) | `workstation` | `dev`, `gaming` | Tier 1 | `universal`, `nvidia` |

The Kali repository uses low APT pin priorities (`-1` and `50`) so Debian packages keep precedence while Kali-only tools install on demand.

## Clone and Quick Container Build

Containerized builds keep the host clean and require only a container runtime (`container-build.sh` installs `podman` if missing).

1. Clone this repository with its `dotfiles/` submodule:
   ```bash
   git clone --recurse-submodules <this-repo-url> Generic-OS
   # Or initialize the submodule after cloning:
   git submodule update --init --remote dotfiles
   ```
2. Build all editions or a single edition in a `debian:trixie` container:
   ```bash
   cd iso
   sudo ./container-build.sh             # Build all editions -> iso/out/*.iso
   sudo ./container-build.sh security    # Build one edition
   sudo ./container-build.sh clean       # Remove build artifacts (keep cache/)
   ```
3. To build directly on a Debian `trixie` host instead:
   ```bash
   sudo apt install live-build rsync gpg curl
   cd iso
   sudo ./build.sh                       # Or: sudo ./build.sh security
   ```

> **Note:** Each build pulls the latest `dotfiles/` submodule by default. To build from the pinned commit, pass `NO_UPDATE_DOTFILES=1` after `sudo` (for example, `sudo NO_UPDATE_DOTFILES=1 ./container-build.sh`).

## Release ISO Verification and Multi-Part Reassembly

Tagging `v*` triggers `.github/workflows/release-iso.yml` on ephemeral GitHub-hosted runners inside a clean `debian:trixie` container (`--hostname genericos`, `TZ=UTC`, `KBUILD_BUILD_HOST=genericos`). Before upload, `iso/package-release.sh` audits ISO 9660 volume headers for zero workstation identity, generates `.iso.sha256` and `.iso.manifest.txt`, and splits ISOs larger than 1900 MiB into `.iso.partNN` files.

Verify and reassemble multi-part release ISOs before writing USB media:

```bash
sha256sum -c <name>.iso.parts.sha256
cat <name>.iso.part[0-9][0-9] > <name>.iso
sha256sum -c <name>.iso.sha256
```

## Documentation Index

| Document | Scope |
|---|---|
| [iso/README.md](iso/README.md) | ISO builder quick start, edition overview, validation commands, and layout |
| [iso/docs/USER.md](iso/docs/USER.md) | Selecting an ISO, USB creation, offline Calamares install, software list, and post-install hardening |
| [iso/docs/DEVELOPER.md](iso/docs/DEVELOPER.md) | Live-squashfs clone model, edition keys, chroot hook pipeline, and extending Generic-OS |
| [iso/docs/BUILD-AND-RELEASE.md](iso/docs/BUILD-AND-RELEASE.md) | Container and host builds, speed tuning, suite upgrades, and zero-PII GitHub releases |
| [iso/docs/VALIDATION-AND-TROUBLESHOOTING.md](iso/docs/VALIDATION-AND-TROUBLESHOOTING.md) | Package checks, static and QEMU validation, Kali pinning, Secure Boot MOK, and troubleshooting |

## License

This repository is licensed under **AGPL-3.0-or-later** (see [LICENSE](LICENSE)) with mandatory attribution, trademark reservation, and an aggregate ISO package notice in [NOTICE](NOTICE).

For closed-source, proprietary, OEM, or commercial licensing without AGPL-3.0 obligations, contact `boot2generic` at [https://github.com/boot2generic](https://github.com/boot2generic).
