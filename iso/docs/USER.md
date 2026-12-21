# User Guide

This guide explains how to select a Generic-OS ISO, create bootable USB media, install offline with Calamares, and arm post-install security hardening.

Parent: [iso/README.md](../README.md)

## Select an ISO

Built images live in `iso/out/` and use the naming pattern `trixie-<edition>-<gpu>.iso`.

| Component | Option | Description |
|---|---|---|
| `<edition>` | `everything` | Developer, security, and gaming stacks plus all apps; includes pinned Kali repo without bulk Kali tools. |
| `<edition>` | `security` | Developer and security stacks, all apps, and pinned Kali repo with curated tools preinstalled (`metasploit`, `burpsuite`, `ffuf`, `seclists`). |
| `<edition>` | `gaming` | Developer and gaming stacks plus Tier 1 core apps; omits security tooling. |
| `<gpu>` | `universal` | Mesa open-source graphics for AMD and Intel GPUs; works out of the box. |
| `<gpu>` | `nvidia` | Preinstalled NVIDIA proprietary driver (built for `everything` and `gaming`, not `security`). |

> **Warning:** On systems with NVIDIA GPUs and Secure Boot enabled, the live desktop may boot to a black screen because the ISO removes the build-time DKMS signing private key before shipping. Disable Secure Boot in firmware during initial installation, or boot the `universal` ISO on integrated graphics first. After installation, run `./local_setup.sh enroll-mok` to generate a per-machine MOK and re-enable Secure Boot.

## Create Bootable USB Media

Write the verified ISO image to a USB drive using `dd` or a flashing tool such as Etcher, Ventoy, or Rufus.

1. Identify your USB block device (for example `/dev/sdX`) and ensure it is unmounted.
2. Write the ISO directly to the USB device:
   ```bash
   sudo dd if=out/trixie-everything-nvidia.iso of=/dev/sdX bs=4M status=progress conv=fsync
   ```

## Install Offline with Calamares

No network connection is required during installation.

1. Boot the target machine from the USB drive.
2. Wait for the live KDE Plasma desktop to load, then open **Install** (Calamares) from the desktop.
3. Select language, timezone, and keyboard layout.
4. On the disk step, enable **Encrypt system** (LUKS2) for full-disk encryption. Initramfs permissions are locked to `0600` (`UMASK=0077`) automatically.
5. Create your user account and start the installation.
6. Reboot and remove the USB drive when finished.

On first boot, live autologin is removed, `os-prober` remains disabled, and `qemu-guest-agent` host-exec RPCs are locked down.

## Included Software by Edition

| Scope | Included Software |
|---|---|
| All editions | KDE Plasma 6 (Wayland), cyberpunk theme, `org.dotfiles.securitypanel` (37-check HUD), `sectop` console, i3-style keybindings (`Meta+Return` terminal, `Meta+1`–`4` desktops, `Meta+/` cheatsheet). |
| Terminal & Sandboxing | `zsh` (default shell with per-pane isolated history), Oh My Zsh, `tmux`, `neovim`, `starship`, `alacritty`, and `sbx` / `sbx-offline` Bubblewrap sandboxes. |
| Development | Node.js, Python, `clang`, `gdb`, build tools, and `direnv`. |
| `security` & `everything` | `nmap`, `wireshark`, `tcpdump`, `radare2`, `binwalk`, `john`, `hashcat`, `sqlmap`, `aircrack-ng`, `hydra`, `gobuster`, and pinned Kali repo (`security` also embeds `metasploit`, `burpsuite`, `ffuf`, `seclists`). |
| `gaming` & `everything` | Steam, Lutris, Wine, GameMode, MangoHud, `gamescope` (from Debian backports), SHA-256 pinned `protontricks` in `/opt/pipx/venvs/protontricks`, and low-priority Debian backports repo. |
| Desktop Apps | KeePassXC and browsers on all editions; Signal, Obsidian, Thunderbird, and Syncthing on `everything` and `security` (see `config/apps/apps.toml`). |

## Post-Install Hardening and First Steps

> **Note:** Live-USB sessions keep `usbguard.service` disabled so unknown USB hardware does not lock out keyboards. Running `harden` arms USBGuard against the peripherals currently attached to your installed machine with a zero-lockout HID rule.

1. Connect to your network through the NetworkManager tray applet.
2. Update system packages:
   ```bash
   sudo apt update && sudo apt full-upgrade
   ```
3. Run the post-install hardening commands from `/opt/dotfiles`:
   ```bash
   cd /opt/dotfiles
   ./local_setup.sh harden          # Enable narrow sudo, UFW, RFC1918 egress guard, AppArmor, USBGuard, auditd, and DoT
   ./local_setup.sh enroll-mok      # Optional: generate and enroll a per-machine DKMS MOK for Secure Boot + NVIDIA
   ./local_setup.sh yubikey-enroll  # Optional: enroll a FIDO2/YubiKey token for sudo touch
   ./local_setup.sh policy-key      # Optional: enroll an offline-passphrase Ed25519 Policy Seal
   ```
4. Install additional Kali tools on demand on `security` or `everything` editions:
   ```bash
   sudo apt install ghidra wpscan
   ```
5. Place per-machine configuration overrides in `~/.config/dotfiles-local/`.

## Help and Diagnostics

- Press **Meta + /** to open the desktop hotkey cheatsheet.
- Run `/opt/dotfiles/local_setup.sh validate` or `/opt/dotfiles/scripts/dotfiles-doctor.sh` to verify desktop health.
