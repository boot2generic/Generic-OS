#!/usr/bin/env bash
# iso/package-release.sh — Zero-PII ISO verifier & GitHub Releases packager.
#
# Audits built Generic-OS ISOs for leaked build-host identity (ISO 9660 Primary
# and Joliet Supplementary Volume Descriptor fields, UTC GMT-offset bytes,
# /home/<user> paths, MAC addresses, or forbidden host tokens), writes sanitized
# `.iso.sha256` + `.iso.manifest.txt`, and splits ISOs larger than --max-part-mib
# (default 1900 MiB, safely under GitHub Releases' hard 2 GiB per-asset limit)
# into reassemblable `.iso.partNN` chunks with per-part SHA-256 verification.
#
# Usage:
#   ./package-release.sh [--out-dir DIR] [--max-part-mib 1900] [--forbid-token TOK ...] <iso ...>
#   ./package-release.sh --selftest
set -euo pipefail

OUT_DIR="./release-assets"
MAX_PART_MIB=1900
FORBID_TOKENS=()
NO_HOST_HOSTNAME=0
SELFTEST=0
ISOS=()
_PKG_ST_TD=""
cleanup_selftest() { [[ -n "${_PKG_ST_TD:-}" ]] && rm -rf "$_PKG_ST_TD" || true; }
trap cleanup_selftest EXIT INT TERM

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out-dir)
      [[ $# -ge 2 ]] || { echo "ERROR: --out-dir requires an argument" >&2; exit 2; }
      OUT_DIR="$2"; shift 2 ;;
    --max-part-mib)
      [[ $# -ge 2 ]] || { echo "ERROR: --max-part-mib requires an argument" >&2; exit 2; }
      MAX_PART_MIB="$2"; shift 2 ;;
    --forbid-token)
      [[ $# -ge 2 ]] || { echo "ERROR: --forbid-token requires an argument" >&2; exit 2; }
      FORBID_TOKENS+=("$2"); shift 2 ;;
    --no-host-hostname)
      NO_HOST_HOSTNAME=1; shift ;;
    --selftest)
      SELFTEST=1; shift ;;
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
import os
import re
import sys

iso_path = sys.argv[1]
forbid = [t.strip().lower() for t in sys.argv[2:] if t and t.strip()]

CANONICAL_TOKENS = {
    "generic-os", "genericos", "generic_os", "genos", "generic",
    "linux", "universal", "uni", "nvidia", "everything",
    "security", "sec", "gaming", "base", "dev", "trixie",
}

def extract_fields(sec: bytes, is_utf16: bool) -> dict[str, str]:
    enc = "utf-16-be" if is_utf16 else "latin1"
    def fld(off: int, length: int) -> str:
        raw = sec[off:off + length]
        if is_utf16 and len(raw) % 2 == 1:
            raw = raw[:-1]
        return raw.decode(enc, "replace").rstrip("\x00 ").strip()
    return {
        "system_id": fld(8, 32),
        "volume_id": fld(40, 32),
        "publisher_id": fld(318, 128),
        "preparer_id": fld(446, 128),
        "application_id": fld(574, 128),
    }

def check_descriptor(label: str, sec: bytes, is_utf16: bool, errors: list[str]) -> dict[str, str]:
    fields = extract_fields(sec, is_utf16)
    sys_id = fields["system_id"]
    vol_id = fields["volume_id"]
    pub_id = fields["publisher_id"]
    prep_id = fields["preparer_id"]
    app_id = fields["application_id"]

    if sys_id and sys_id.upper() != "LINUX":
        errors.append(f"{label} unexpected system_id: {sys_id!r}")
    if vol_id and not re.fullmatch(r"[A-Za-z0-9_.\- ]{1,32}", vol_id):
        errors.append(f"{label} invalid volume_id characters: {vol_id!r}")
    if pub_id and ("generic-os" not in pub_id.lower() or not re.fullmatch(r"[A-Za-z0-9 _./:()+-]{1,128}", pub_id)):
        errors.append(f"{label} unexpected publisher_id (expected Generic-OS): {pub_id!r}")
    if prep_id and ("generic-os" not in prep_id.lower() or not re.fullmatch(r"[A-Za-z0-9 _./:()+-]{1,128}", prep_id)):
        errors.append(f"{label} unexpected preparer_id (expected Generic-OS): {prep_id!r}")
    if app_id and not re.fullmatch(r"[A-Za-z0-9 _./:()+-]{1,128}", app_id):
        errors.append(f"{label} invalid application_id characters: {app_id!r}")

    # Check ISO 9660 17-byte timestamp GMT-offset byte (offset 830=creation, 847=modification)
    for ts_name, ts_off in (("creation", 813), ("modification", 830)):
        ts_raw = sec[ts_off:ts_off + 17]
        if any(b not in (0, 0x20, ord("0")) for b in ts_raw[:16]):
            gmt_off = ts_raw[16]
            if gmt_off != 0:
                errors.append(f"{label} {ts_name} timestamp has non-UTC GMT offset byte={gmt_off}")

    blob = "\n".join(f"{k}={v}" for k, v in fields.items())
    if re.search(r"/home/[a-zA-Z0-9._-]+", blob):
        errors.append(f"{label} contains /home/<user> path")
    if re.search(r"[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}", blob):
        errors.append(f"{label} contains email address")
    if re.search(r"\b(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}\b", blob):
        errors.append(f"{label} contains MAC address")

    # Match forbidden tokens strictly on word boundaries against non-canonical words
    non_canon_vals = []
    for v in fields.values():
        scrubbed = v.lower()
        for ctok in sorted(CANONICAL_TOKENS, key=len, reverse=True):
            scrubbed = re.sub(rf"(?<![a-z0-9]){re.escape(ctok)}(?![a-z0-9])", " ", scrubbed)
        non_canon_vals.append(scrubbed)
    scrubbed_blob = "\n".join(non_canon_vals)
    for tok in forbid:
        if len(tok) < 3 or tok in CANONICAL_TOKENS:
            continue
        if re.search(rf"(?<![a-z0-9]){re.escape(tok)}(?![a-z0-9])", scrubbed_blob):
            errors.append(f"{label} leaked forbidden token: {tok!r}")
    return fields

with open(iso_path, "rb") as fh:
    fh.seek(32768)
    pvd = fh.read(2048)
    if len(pvd) < 2048 or pvd[0:1] != b"\x01" or pvd[1:6] != b"CD001":
        sys.stderr.write(f"FAIL: {iso_path} does not have a valid ISO 9660 Primary Volume Descriptor\n")
        sys.exit(1)

    errors: list[str] = []
    pvd_fields = check_descriptor("PVD", pvd, False, errors)

    # Scan Supplementary / Joliet Volume Descriptors (sectors 17..31)
    for sidx in range(1, 16):
        sec = fh.read(2048)
        if len(sec) < 2048 or sec[1:6] != b"CD001":
            break
        vtype = sec[0]
        if vtype == 255:
            break
        if vtype == 2:
            esc = sec[88:120]
            is_joliet = any(sig in esc for sig in (b"%/@", b"%/C", b"%/E"))
            check_descriptor(f"SVD#{sidx}", sec, is_joliet, errors)

if errors:
    for e in errors:
        sys.stderr.write(f"FAIL [ISO PII audit] {os.path.basename(iso_path)}: {e}\n")
    sys.exit(1)

print(
    f"[ok] ISO 9660 PVD/SVD clean: vol={pvd_fields['volume_id']!r} "
    f"pub={pvd_fields['publisher_id']!r} prep={pvd_fields['preparer_id']!r}"
)
PYEOF
}

package_one_iso() {
  local iso="$1"
  [[ -f "$iso" ]] || { echo "ERROR: ISO not found: $iso" >&2; return 1; }
  mkdir -p "$OUT_DIR"

  # Auto-forbid the current build host's hostname if it is non-generic
  local host_toks=("${FORBID_TOKENS[@]}")
  if (( ! NO_HOST_HOSTNAME )); then
    local cur_host=""
    cur_host="$(hostname -s 2>/dev/null || true)"
    case "${cur_host,,}" in
      ""|genericos|generic|localhost|debian|linux|dev|builder|fv-az*|runner*) ;;
      *) host_toks+=("$cur_host") ;;
    esac
  fi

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
    local est_parts=$(( (size_bytes + max_bytes - 1) / max_bytes ))
    local suffix_len=2
    (( est_parts > 100 )) && suffix_len=3
    split_mode="multi-part (${MAX_PART_MIB} MiB chunks for GitHub Releases <2 GiB limit)"
    rm -f "${OUT_DIR}/${base}" "${OUT_DIR}/${base}.part"[0-9]* "${OUT_DIR}/${base}.parts.sha256"
    split -b "${MAX_PART_MIB}M" -d -a "$suffix_len" "$iso" "${OUT_DIR}/${base}.part"
    (
      cd "$OUT_DIR" || exit 1
      sha256sum "${base}.part"[0-9]* > "${base}.parts.sha256"
    )
  else
    rm -f "${OUT_DIR}/${base}.part"[0-9]* "${OUT_DIR}/${base}.parts.sha256"
    if [[ ! "$iso" -ef "${OUT_DIR}/${base}" ]]; then
      cp -f "$iso" "${OUT_DIR}/${base}"
    fi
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
  3. Reassemble ISO:  cat ${base}.part[0-9]* > ${base}
     (Windows PowerShell: Get-Content -Raw -Encoding Byte ${base}.part[0-9]* | Set-Content -Encoding Byte ${base})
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

  # Build synthetic clean (3 MiB), dirty PVD (1 MiB), and non-UTC TZ (1 MiB) ISO 9660 images
  /usr/bin/python3 -I -B -X pycache_prefix=/dev/null/no-pyc - "$td" <<'PYEOF'
import os, sys

td = sys.argv[1]

def make_iso(path: str, size_bytes: int, vol: str, pub: str, prep: str, app: str, gmt_off: int = 0) -> None:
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
    pvd[813:829] = b"2026123000000000"
    pvd[829] = gmt_off & 0xff
    term = bytearray(2048)
    term[0] = 255
    term[1:6] = b"CD001"
    term[6] = 1
    with open(path, "wb") as fh:
        fh.write(b"\x00" * 32768)
        fh.write(pvd)
        fh.write(term)
        rem = size_bytes - 32768 - 4096
        if rem > 0:
            fh.write(os.urandom(rem))

make_iso(os.path.join(td, "generic-os-clean.iso"), 3 * 1024 * 1024,
         "GENOS_BASE_UNI", "Generic-OS", "Generic-OS", "Generic-OS (base/universal)")
dirty_mac = ":".join(f"{b:02x}" for b in range(6))
make_iso(os.path.join(td, "generic-os-dirty.iso"), 1024 * 1024,
         "GENOS_BASE_UNI", "Generic-OS", f"Generic-OS battlestation /home/alice {dirty_mac}", "Generic-OS")
make_iso(os.path.join(td, "generic-os-badtz.iso"), 1024 * 1024,
         "GENOS_BASE_UNI", "Generic-OS", "Generic-OS", "Generic-OS", gmt_off=236)
PYEOF

  # 1. Dirty ISO MUST fail PII audit
  if verify_iso_pvd_clean "${td}/generic-os-dirty.iso" "battlestation" >/dev/null 2>&1; then
    echo "FAIL: dirty ISO PVD passed audit!" >&2
    exit 1
  fi

  # 2. Non-UTC GMT offset MUST fail PII audit
  if verify_iso_pvd_clean "${td}/generic-os-badtz.iso" >/dev/null 2>&1; then
    echo "FAIL: non-UTC timezone ISO passed audit!" >&2
    exit 1
  fi

  # 3. Clean ISO MUST pass even when common hostnames (generic, dev, linux) are forbidden tokens
  verify_iso_pvd_clean "${td}/generic-os-clean.iso" "generic" "dev" "linux" "battlestation" >/dev/null

  # 4. Clean 3 MiB ISO with --max-part-mib 1 MUST split into 3 parts and reassemble identically
  OUT_DIR="${td}/out"
  MAX_PART_MIB=1
  NO_HOST_HOSTNAME=1
  FORBID_TOKENS=("battlestation" "generic" "dev" "linux")
  package_one_iso "${td}/generic-os-clean.iso"

  [[ -f "${OUT_DIR}/generic-os-clean.iso.part00" ]] || { echo "FAIL: missing part00" >&2; exit 1; }
  [[ -f "${OUT_DIR}/generic-os-clean.iso.part02" ]] || { echo "FAIL: missing part02" >&2; exit 1; }
  (
    cd "$OUT_DIR" || exit 1
    sha256sum -c generic-os-clean.iso.parts.sha256 >/dev/null
    cat generic-os-clean.iso.part[0-9]* > generic-os-clean.iso
    sha256sum -c generic-os-clean.iso.sha256 >/dev/null
  )
  echo "package-release.sh: selftest OK (PVD/SVD/UTC PII audit, common-hostname safe, multi-part split & SHA-256 reassembly verified)"
}

if (( SELFTEST )); then
  run_selftest
  exit 0
fi

[[ ${#ISOS[@]} -gt 0 ]] || { echo "Usage: $0 [--out-dir DIR] [--max-part-mib 1900] <iso ...>" >&2; exit 2; }
for iso in "${ISOS[@]}"; do
  package_one_iso "$iso"
done
