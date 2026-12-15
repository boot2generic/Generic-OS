# User guide

A ready-to-use Debian 13 KDE Plasma desktop, themed and fully configured. No
internet needed during installation.

## Pick your ISO (`out/`)
ISOs are named `trixie-<edition>-<gpu>.iso`.

**Edition** (what's installed):
- **`everything`** — dev + security + gaming + all apps. The Kali repo is present
  (for `apt install <tool>`) but only a light set of security tools is preinstalled.
- **`security`** — security research: developer tooling + security tools + the Kali
  repo with a curated set of common Kali tools (metasploit, burpsuite, ffuf, …) baked in.
- **`gaming`** — gaming + developer tooling + core apps. No security tooling.

**GPU** (`<gpu>`):
- **`universal`** — AMD or Intel graphics. Works out of the box.
- **`nvidia`** — NVIDIA graphics. Driver is preinstalled. (Not built for `security`.)

> NVIDIA + Secure Boot: if the desktop boots to a black screen, disable Secure
> Boot in your firmware during initial installation. (The ISO strips the
> build-time DKMS signing private key before shipping; to keep Secure Boot
> enabled after installing, run `cd /opt/dotfiles && ./local_setup.sh enroll-mok`
> to generate a fresh per-machine kernel-module-only MOK, re-sign NVIDIA DKMS
> modules, reboot, and complete the blue MokManager prompt.) Or use the
> universal ISO on the integrated GPU first.

## Install
1. Write the ISO to a USB stick:
   - Linux: `sudo dd if=out/trixie-everything-nvidia.iso of=/dev/sdX bs=4M status=progress conv=fsync`
   - Or use Etcher / Ventoy / Rufus.
2. Boot from the USB (you may need to disable Secure Boot — see above).
3. The live desktop loads. Launch **Install** (Calamares) from the desktop.
4. Follow the prompts: language → disk (**enable "Encrypt system" (LUKS2) for full-disk encryption**; initramfs is automatically locked to `0600` with `UMASK=0077`) → **create your user** → install. No network required.
5. Reboot, remove the USB. Log in — your desktop is fully themed and ready, with live autologin removed, `os-prober` kept disabled, and `qemu-guest-agent` host-exec RPCs locked down.

## What's included (all editions)
- **Desktop:** KDE Plasma 6 (Wayland), cyberpunk theme, `org.dotfiles.securitypanel`
  37-check live security HUD + `sectop` terminal console, i3-style shortcuts
  (Meta+Return terminal, Meta+1–4 desktops, Meta+/ cheatsheet).
- **Terminal & Sandboxing:** zsh (default shell, per-pane isolated history) +
  oh-my-zsh, tmux, neovim, starship, alacritty, and `sbx` / `sbx-offline`
  Bubblewrap credential/persistence sandboxing.
- **Development:** Node, Python, clang/gdb, build tools, direnv.

By edition, additionally:
- **security / everything:** nmap, wireshark, tcpdump, radare2, binwalk, john, hashcat,
  sqlmap, aircrack-ng, hydra, gobuster — plus the **Kali repo** (security bakes in
  metasploit, burpsuite, ffuf, seclists, and more).
- **gaming / everything:** Steam, Lutris, Wine, GameMode, MangoHud, gamescope (from
  official Debian backports), and protontricks (SHA-256 hash-pinned wheels in `/opt/pipx/venvs/protontricks`). The official
  **backports** repo is preconfigured (pinned low) for newer packages on demand.
- **Apps:** KeePassXC, browsers, and (everything/security) Signal, Obsidian, Thunderbird,
  Syncthing, etc. — see `config/apps/apps.toml`.

## First steps after install
- **Connect to network** (NetworkManager tray applet) — needed only now, for updates.
- **Updates:** `sudo apt update && sudo apt full-upgrade`.
- **Arm defense-in-depth hardening on your installed hardware:**
  ```bash
  cd /opt/dotfiles
  ./local_setup.sh harden          # narrow sudo, UFW, RFC1918 egress guard, AppArmor, USBGuard, auditd, DoT
  ./local_setup.sh enroll-mok      # optional: enroll DKMS MOK for Secure Boot + NVIDIA lockdown=integrity
  ./local_setup.sh yubikey-enroll  # optional: enroll hardware FIDO2/YubiKey for sudo touch
  ./local_setup.sh policy-key      # optional: enroll offline-passphrase Ed25519 Policy Seal
  ```
  *(Live-USB sessions intentionally keep `usbguard.service` disabled so unknown
  hardware never locks out keyboards; `harden` arms USBGuard against your
  installed machine's attached peripherals with a zero-lockout HID guard.)*
- **More Kali tools** (security/everything): the Kali repo is preconfigured and pinned so
  Debian stays primary — install any tool on demand with `sudo apt install <tool>`
  (e.g. `sudo apt install ghidra wpscan`).
- **Per-machine tweaks:** drop overrides in `~/.config/dotfiles-local/` (see main README).

## Help
- Hotkey cheatsheet: press **Meta + /**.
- Health check: `~/path/to/dotfiles/local_setup.sh validate` or `scripts/dotfiles-doctor.sh`.
