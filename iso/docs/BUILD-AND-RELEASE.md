# Build and Release Pipeline

This guide covers containerized and host ISO builds, build speed optimization, upgrading `DEBIAN_SUITE`, and the zero-PII GitHub Actions release pipeline.

Parent: [DEVELOPER.md](DEVELOPER.md)

## Containerized Builds (`container-build.sh`)

Containerized builds are the recommended workflow because they isolate the `debian:trixie` `live-build` toolchain and produce consistent results on any Linux host.

1. Change to the `iso/` directory and run the container builder:
   ```bash
   cd iso
   sudo ./container-build.sh             # Build all editions -> out/*.iso
   sudo ./container-build.sh security    # Build one edition
   sudo ./container-build.sh clean       # Remove build artifacts and container; keep cache/
   sudo ./container-build.sh purge       # Also delete cache/ and the build image
   ```

`container-build.sh` builds an inline `debian:trixie` image with `live-build`, bind-mounts the repository at `/project`, and executes `./build.sh` inside a `--privileged --rm` container (`--privileged` is required for `mount`, `debootstrap`, and loop devices). Inside the container, the `dotfiles/` pull runs over HTTPS with `safe.directory '*'`, and finished ISOs in `out/` are chowned back to the invoking user.

## Direct Host Builds (`build.sh`)

Use direct host builds only on a machine running the exact `DEBIAN_SUITE` configured in `config.env`.

1. Install host prerequisites:
   ```bash
   sudo apt install live-build rsync gpg curl
   ```
2. Run `build.sh` from `iso/`:
   ```bash
   cd iso
   sudo ./build.sh                       # Build every edition in $EDITIONS
   sudo ./build.sh security              # Build one edition and all its GPU variants
   sudo ./build.sh clean                 # Reset the live-build working tree
   ```

> **Warning:** Pass environment overrides *after* `sudo` (for example, `sudo NO_UPDATE_DOTFILES=1 ./build.sh`). Sudo's default `env_reset` strips variables placed before `sudo`.

To build from the currently checked-out `dotfiles/` commit without pulling upstream `main`, pass `NO_UPDATE_DOTFILES=1`.

## Speed Tuning

A warm-cache build takes roughly 19–25 minutes per variant on a 4-core system (~11.5m package installation, ~3.5m hooks, ~3–4m zstd-12 squashfs, ~1m ISO creation). A cold build adds 1.5–2 GB of package downloads.

> **Note:** On laptops, battery power limits can throttle `mksquashfs` up to 10x (32 minutes versus 4 minutes on AC). Build on AC power using the performance profile.

| Knob | Command Example | Effect |
|---|---|---|
| `FAST=1` | `sudo FAST=1 ./container-build.sh gaming` | Lowers squashfs compression to zstd level 3 (~1m squashfs, larger ISO). Use for local iteration only. |
| `SQUASHFS_LEVEL` | `sudo SQUASHFS_LEVEL=12 ./container-build.sh gaming` | Sets explicit zstd compression level (overrides `FAST=1`; default `12` for releases). |
| `APT_PROXY` | `sudo APT_PROXY=http://localhost:3142 ./container-build.sh` | Reuses downloaded `.deb` packages across editions, rebuilds, and `purge` (`container-build.sh` adds `--network host`). |

To start a local `apt-cacher-ng` proxy, run `sudo ./extras/apt-cacher.sh`. `auto/config` switches the mirror URL to HTTP when `APT_PROXY` is set so packages cache properly while APT continues to verify GPG signatures. `cache/` persists across `clean` and is deleted only by `purge`. APT recommends stay enabled because KDE Plasma depends on them.

## Upgrading `DEBIAN_SUITE`

Follow this procedure when migrating to a newer Debian release (such as Debian 14):

1. Update `DEBIAN_SUITE` in `iso/config.env`.
2. Clean cached state:
   ```bash
   sudo ./iso/build.sh clean
   ```
3. Refresh pinned application checksums by running `dotfiles/scripts/refresh-pins.sh`.
4. Inspect deb822 `.sources` files under `dotfiles/config/system/etc/apt/` for hardcoded suite codenames.
5. Run `./iso/check-packages.sh` before starting a full build.

## Zero-PII GitHub Actions Release Pipeline

Pushing a tag matching `v*` (or dispatching manually with `edition` and `variant` inputs) runs `.github/workflows/release-iso.yml` on ephemeral `ubuntu-latest` GitHub-hosted runners.

The workflow builds inside a fresh `debian:trixie` container configured with `--hostname genericos`, `TZ=UTC`, and `KBUILD_BUILD_HOST=genericos`, and scrubs ISO volume headers, DKMS keys, and build logs so zero workstation metadata enters any published ISO.

## `<2 GiB` Multi-Part Packaging (`package-release.sh`)

GitHub Releases enforces a hard 2 GiB per-asset upload cap. `iso/package-release.sh` audits and packages every built ISO before publishing:

```bash
./package-release.sh [--out-dir DIR] [--max-part-mib 1900] [--forbid-token TOK ...] <iso ...>
./package-release.sh --selftest
```

| Action | Output / Verification |
|---|---|
| ISO 9660 PVD audit | Inspects the Primary Volume Descriptor at offset 32768 for leaked hostnames, `/home/<user>` paths, emails, MAC addresses, or `--forbid-token` strings. |
| Metadata & checksums | Generates `<name>.iso.sha256` and sanitized `<name>.iso.manifest.txt`. |
| Multi-part splitting | Splits ISOs larger than `--max-part-mib` (default `1900` MiB) into `<name>.iso.part00..NN` plus `<name>.iso.parts.sha256`. |
| Self-test | `--selftest` verifies PVD rejection, clean packaging, splitting, and SHA-256 reassembly. |
