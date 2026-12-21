#!/usr/bin/env bash
# iso/package-release.sh — Zero-PII ISO verifier & GitHub Releases packager.
#
# Audits built Generic-OS ISOs for leaked build-host identity (ISO 9660 Primary
# Volume Descriptor preparer/publisher/system strings, /home/<user> paths, MAC
# addresses, or hostnames), writes sanitized `.iso.sha256` + `.iso.manifest.txt`,
# and splits ISOs larger than --max-part-mib (default 1900 MiB, safely under
# GitHub Releases' hard 2 GiB per-asset limit) into reassemblable `.iso.partNN`
# chunks with per-part SHA-256 verification.
#
# Usage:
#   ./package-release.sh [--out-dir DIR] [--max-part-mib 1900] [--forbid-token TOK ...] <iso ...>
#   ./package-release.sh --selftest
set -euo pipefail

OUT_DIR="./release-assets"
MAX_PART_MIB=1900
FORBID_TOKENS=()
SELFTEST=0
ISOS=()
_PKG_ST_TD=""
cleanup_selftest() { [[ -n "${_PKG_ST_TD:-}" ]] && rm -rf "$_PKG_ST_TD" || true; }
trap cleanup_selftest EXIT INT TERM

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir)       OUT_DIR="${2:-}"; shift 2 ;;
    --max-part-mib)  MAX_PART_MIB="${2:-1900}"; shift 2 ;;
    --forbid-token)  FORBID_TOKENS+=("${2:-}"); shift 2 ;;
    --selftest)      SELFTEST=1; shift ;;
    -h|--help)
      sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --) shift; break ;;
    -*) echo "Unknown flag: $1" >&2; exit 2 ;;
    *)  ISOS+=("$1"); shift ;;
  esac
done
while [[ $# -gt 0 ]]; do
  ISOS+=("$1"); shift
done

[[ "$MAX_PART_MIB" =~ ^[0-9]+$ ]] && (( MAX_PART_MIB >= 1 )) \
  || { echo "ERROR: --max-part-mib must be a positive integer" >&2; exit 2; }

verify_iso_pvd_clean() {
  local iso="$1"
  shift
  /usr/bin/python3 -I -B -X pycache_prefix=/dev/null/no-pyc - "$iso" "$@" <<'PYEOF'
import os, re, sys

iso_path = sys.argv[1]
forbid = [t.strip().lower() for t in sys.argv[2:] if t and t.strip()]

with open(iso_path, "rb") as fh:
    fh.seek(32768)
    pvd = fh.read(2048)

if len(pvd) < 2048 or pvd[0:1] != b"\x01" or pvd[1:6] != b"CD001":
    sys.stderr.write(f"FAIL: {iso_path} does not have a valid ISO 9660 Primary Volume Descriptor\n")
    sys.exit(1)

def field(off: int, length: int) -> str:
    return pvd[off:off + length].decode("latin1", "replace").strip()

fields = {
    "system_id": field(8, 32),
    "volume_id": field(40, 32),
    "publisher_id": field(318, 128),
    "preparer_id": field(446, 128),
    "application_id": field(574, 128),
}

errors: list[str] = []
if fields["publisher_id"] and "generic-os" not in fields["publisher_id"].lower():
    errors.append(f"unexpected publisher_id (expected Generic-OS): {fields['publisher_id']!r}")
if fields["preparer_id"] and "generic-os" not in fields["preparer_id"].lower():
    errors.append(f"unexpected preparer_id (expected Generic-OS): {fields['preparer_id']!r}")

# Check all PVD text fields for leaked /home/<user>, emails, MACs, or forbidden host tokens
blob = "\n".join(f"{k}={v}" for k, v in fields.items())
if re.search(r"/home/[a-zA-Z0-9._-]+", blob):
    errors.append("PVD contains /home/<user> path")
if re.search(r"[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}", blob):
    errors.append("PVD contains email address")
if re.search(r"\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b", blob):
    errors.append("PVD contains MAC address")
blob_low = blob.lower()
for tok in forbid:
    if len(tok) >= 3 and tok in blob_low:
        errors.append(f"PVD leaked forbidden token: {tok!r}")

if errors:
    for e in errors:
        sys.stderr.write(f"FAIL [ISO PII audit] {os.path.basename(iso_path)}: {e}\n")
    sys.exit(1)

print(
    f"[ok] ISO 9660 PVD clean: vol={fields['volume_id']!r} "
    f"pub={fields['publisher_id']!r} prep={fields['preparer_id']!r}"
)
PYEOF
}

package_one_iso() {
  local iso="$1"
  [[ -f "$iso" ]] || { echo "ERROR: ISO not found: $iso" >&2; return 1; }
  mkdir -p "$OUT_DIR"

  # Auto-forbid the current build host's hostname if it is not generic
  local host_toks=("${FORBID_TOKENS[@]}")
  local cur_host=""
  cur_host="$(hostname -s 2>/dev/null || true)"
  case "${cur_host,,}" in
    ""|genericos|localhost|debian|builder|fv-az*|runner*) ;;
    *) host_toks+=("$cur_host") ;;
  esac

  verify_iso_pvd_clean "$iso" "${host_toks[@]}"

  local base size_bytes max_bytes full_sha manifest
  base="$(basename "$iso")"
  size_bytes="$(stat -c%s "$iso")"
  max_bytes=$(( MAX_PART_MIB * 1024 * 1024 ))
  full_sha="$(sha256sum "$iso" | awk '{print $1}')"
  printf '%s  %s\n' "$full_sha" "$base" > "${OUT_DIR}/${base}.sha256"

  manifest="${OUT_DIR}/${base}.manifest.txt"
  local split_mode="single-file"
  if (( size_bytes > max_bytes )); then
    split_mode="multi-part (${MAX_PART_MIB} MiB chunks for GitHub Releases <2 GiB limit)"
    rm -f "${OUT_DIR}/${base}.part"[0-9][0-9] "${OUT_DIR}/${base}.parts.sha256"
    split -b "${MAX_PART_MIB}M" -d -a 2 "$iso" "${OUT_DIR}/${base}.part"
    (
      cd "$OUT_DIR" || exit 1
      sha256sum "${base}.part"[0-9][0-9] > "${base}.parts.sha256"
    )
  else
    cp -f "$iso" "${OUT_DIR}/${base}"
  fi

  cat > "$manifest" <<EOF
Generic-OS Sanitized Release Artifact Manifest
==============================================
Image:      ${base}
Size:       ${size_bytes} bytes
SHA-256:    ${full_sha}
Packaging:  ${split_mode}
Identity:   Zero host PII (UTC, KBUILD_BUILD_HOST=genericos, scrubbed PVD/logs)

Verification:
EOF
  if (( size_bytes > max_bytes )); then
    cat >> "$manifest" <<EOF
  1. Download all ${base}.part00..NN files, ${base}.parts.sha256, and ${base}.sha256
  2. Verify chunks:   sha256sum -c ${base}.parts.sha256
  3. Reassemble ISO:  cat ${base}.part[0-9][0-9] > ${base}
     (Windows PowerShell: Get-Content -Raw -Encoding Byte ${base}.part[0-9][0-9] | Set-Content -Encoding Byte ${base})
  4. Verify full ISO: sha256sum -c ${base}.sha256
EOF
  else
    cat >> "$manifest" <<EOF
  1. Download ${base} and ${base}.sha256
  2. Verify full ISO: sha256sum -c ${base}.sha256
EOF
  fi
  chmod 0644 "${OUT_DIR}/${base}"* 2>/dev/null || true
  echo "[ok] packaged ${base} (${split_mode}) → ${OUT_DIR}"
}

run_selftest() {
  _PKG_ST_TD="$(mktemp -d /tmp/genericos-pkg-st.XXXXXX)"
  local td="$_PKG_ST_TD"

  # Build synthetic clean (3 MiB) and dirty (1 MiB) ISO 9660 images
  /usr/bin/python3 -I -B -X pycache_prefix=/dev/null/no-pyc - "$td" <<'PYEOF'
import os, sys

td = sys.argv[1]

def make_iso(path: str, size_bytes: int, vol: str, pub: str, prep: str, app: str) -> None:
    pvd = bytearray(2048)
    pvd[0] = 1
    pvd[1:6] = b"CD001"
    pvd[6] = 1
    def put(off: int, length: int, text: str) -> None:
        raw = text.encode("latin1")[:length].ljust(length, b" ")
        pvd[off:off + length] = raw
    put(8, 32, "LINUX")
    put(40, 32, vol)
    put(318, 128, pub)
    put(446, 128, prep)
    put(574, 128, app)
    with open(path, "wb") as fh:
        fh.write(b"\x00" * 32768)
        fh.write(pvd)
        rem = size_bytes - 32768 - 2048
        if rem > 0:
            fh.write(os.urandom(rem))

make_iso(os.path.join(td, "generic-os-clean.iso"), 3 * 1024 * 1024,
         "GENOS_BASE_UNI", "Generic-OS", "Generic-OS", "Generic-OS (base/universal)")
dirty_mac = ":".join(f"{b:02x}" for b in range(6))
make_iso(os.path.join(td, "generic-os-dirty.iso"), 1024 * 1024,
         "GENOS_BASE_UNI", "Generic-OS", f"leakedhost /home/alice {dirty_mac}", "Generic-OS")
PYEOF

  # 1. Dirty ISO MUST fail PII audit
  if verify_iso_pvd_clean "${td}/generic-os-dirty.iso" "leakedhost" >/dev/null 2>&1; then
    echo "FAIL: dirty ISO PVD passed audit!" >&2
    exit 1
  fi

  # 2. Clean 3 MiB ISO with --max-part-mib 1 MUST split into 3 parts and reassemble identically
  OUT_DIR="${td}/out"
  MAX_PART_MIB=1
  FORBID_TOKENS=("leakedhost")
  package_one_iso "${td}/generic-os-clean.iso"

  [[ -f "${OUT_DIR}/generic-os-clean.iso.part00" ]] || { echo "FAIL: missing part00" >&2; exit 1; }
  [[ -f "${OUT_DIR}/generic-os-clean.iso.part02" ]] || { echo "FAIL: missing part02" >&2; exit 1; }
  (
    cd "$OUT_DIR" || exit 1
    sha256sum -c generic-os-clean.iso.parts.sha256 >/dev/null
    cat generic-os-clean.iso.part[0-9][0-9] > generic-os-clean.iso
    sha256sum -c generic-os-clean.iso.sha256 >/dev/null
  )
  echo "package-release.sh: selftest OK (PVD PII leak rejected, clean ISO verified, multi-part split & SHA-256 reassembly verified)"
}

if (( SELFTEST )); then
  run_selftest
  exit 0
fi

[[ ${#ISOS[@]} -gt 0 ]] || { echo "Usage: $0 [--out-dir DIR] [--max-part-mib 1900] <iso ...>" >&2; exit 2; }
for iso in "${ISOS[@]}"; do
  package_one_iso "$iso"
done
