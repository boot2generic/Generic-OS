# Validation and Troubleshooting

This page explains how to validate package candidates, static ISO structure, and live QEMU boots, and documents Kali pinning, Secure Boot MOK handling, and common build issues.

Parent: [DEVELOPER.md](DEVELOPER.md)

## Package Candidate Check (`check-packages.sh`)

Run `check-packages.sh` on a host or container matching `DEBIAN_SUITE` before starting a build. No root privileges are required.

```bash
cd iso
./check-packages.sh
```

The script checks every entry in `config/package-lists/*.list.chroot`, `variants/stacks/*.list.chroot`, and `variants/nvidia/*.list.chroot` using `apt-cache policy` to confirm a real `Candidate:` exists (`apt-cache show` is insufficient because it succeeds for uninstallable metadata entries). Backports and Kali hook packages are skipped. CI (`.github/workflows/ci.yml`) also runs `shellcheck` and candidate verification.

## Static ISO and Squashfs Validation (`validate-iso.sh`)

Run `validate-iso.sh` to inspect ISO structure and mounted squashfs contents without booting a VM.

```bash
./validate-iso.sh                     # Structural checks only (no root required)
sudo ./validate-iso.sh                # Structural + squashfs content checks for all out/*.iso
sudo ./validate-iso.sh out/a.iso      # Validate specific ISO file(s)
./validate-iso.sh --boot out/a.iso    # Validate and launch manual QEMU preview
```

Output writes to `validate.log` (override with `VALIDATE_LOG`). Structural checks verify ISO 9660 headers, El Torito boot records, EFI boot images, and squashfs presence. Content checks mount the squashfs to verify Plasma 6, `zsh`, `neovim`, Calamares, GRUB packages, Kali repo/tools, Steam, NVIDIA drivers, themed `/etc/skel`, branding overrides, and removal of temporary build files.

## QEMU Live Boot Validation (`validate-boot.sh`)

Run `validate-boot.sh` to boot every built ISO inside QEMU/KVM, take a desktop screenshot, and run in-guest checks through `qemu-guest-agent`.

> **Note:** Boot validation requires `qemu-system-x86_64`, `python3`, `xorriso`, and `/dev/kvm` access (join the `kvm` group or run with `sudo`). ISOs must be built from current source containing `qemu-guest-agent` and live autologin.

```bash
./validate-boot.sh                    # Boot-validate all out/*.iso
./validate-boot.sh out/a.iso          # Boot-validate specific ISO(s)
python3 validate-boot.py out/a.iso --firmware uefi   # Test real UEFI bootloader + 5s auto-boot (needs ovmf)
python3 validate-boot.py out/a.iso --firmware bios   # Test real BIOS isolinux + 5s auto-boot
```

In-guest checks verify that `org.dotfiles.securitypanel` is present (`~/.local/share/plasma/plasmoids/org.dotfiles.securitypanel/metadata.json`), the cyberpunk theme is applied (`~/.config/kdeglobals`), `~/.zshrc` exists, and apps launch. Screenshots (`<name>.png`) and reports (`<name>.report.txt`) write to `out/boot-validate/`.

### Manual Offline Install Check

1. Boot the ISO in a VM with networking disabled (`-nic none`) and confirm the live desktop and Calamares launch.
2. Complete Calamares installation offline and reboot into the installed disk.
3. Verify themed Plasma, `zsh`, edition tools (`apt-cache policy metasploit-framework` on `security`, Steam/Lutris on `gaming`), and run `/opt/dotfiles/local_setup.sh validate`.
4. On NVIDIA hardware, verify `nvidia-smi`, KMS, and a working Wayland session.

## Kali Repository Pinning Policy

- `make-kali-key.sh` downloads `archive-key.asc`, verifies the pinned primary `KALI_KEY_FPR` from `config.env`, and dearmors it to `kali-archive-keyring.gpg` (failing the build on mismatch). Update `KALI_KEY_FPR` when Kali rotates keys.
- `build.sh` stages `extras/kali/kali.sources` (deb822 with `Signed-By`), `kali-pin.pref`, and the verified keyring into `includes.chroot/`.
- Pin priorities `-1` (core Debian packages) and `50` (all other packages) prevent Kali from replacing Debian base packages while allowing on-demand `apt install <tool>` without mixed-release conflicts.
- `0400-kali-tools` installs `extras/kali/kali-tools.list` per package using `apt-mark manual`. Expect a slower `apt update` because `kali-rolling` metadata is large.

## Secure Boot and NVIDIA MOK Notes

DKMS signs NVIDIA kernel modules during build with a temporary MOK. Before sealing the squashfs, `9999-cleanup.hook.chroot` deletes `/var/lib/dkms/mok.key` and keeps only `/var/lib/dkms/mok.pub` so no shared private signing key ships on any ISO.

After installation, either enroll `/var/lib/dkms/mok.pub` with `sudo mokutil --import /var/lib/dkms/mok.pub`, or run `cd /opt/dotfiles && ./local_setup.sh enroll-mok` to generate a fresh per-machine MOK and re-sign modules. Reboot and complete the MOK Manager prompt. AMD and Intel (`universal`) systems are unaffected.

## Troubleshooting

| Issue | Cause & Resolution |
|---|---|
| Installed disk fails to boot or `/etc/default/grub` missing | Squashfs must include `grub-efi`, `grub-efi-amd64`, `grub-efi-amd64-signed`, `grub-pc-bin`, `grub2-common`, `shim-signed`, `efibootmgr`, and `keyutils` in `00-base`. Do not add `grub-pc` (conflicts with `grub-efi-amd64`); `0860-offline-installer` handles BIOS installs offline using `grub-pc-bin`. |
| Hook-installed packages disappear from final ISO | Mark hook-installed packages with `apt-mark manual` to prevent `live-build` pruning (Debian Bug#1062641). |
| Hook fails when starting a service | Never run `systemctl start` inside a chroot hook; use `systemctl enable` only. |
| Package unavailable in Debian stable | Follow the native sourcing policy (no Flatpak): use official backports (`BACKPORTS=1`), the pinned Kali repo, or `pipx` for pure-Python CLIs. |
| `FAST=1` or `APT_PROXY` ignored | Place variable assignments *after* `sudo` (`sudo FAST=1 ./container-build.sh`), not before, because `env_reset` strips leading variables. |
| Stale ISO warning in validators | Both `validate-iso.sh` and `validate-boot.sh` warn when an ISO predates source edits. Rebuild before investigating test failures. |
