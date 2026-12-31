#!/usr/bin/env bash
# Runtime validation: boot each ISO in QEMU, screenshot the live desktop, and
# run in-guest checks (conky/plasma running, theme applied, dotfiles in the live
# user's home, apps present). Complements validate-iso.sh (which checks the ISO
# on disk without booting).
#
#   ./validate-boot.sh                 # boot-validate all out/*.iso
#   ./validate-boot.sh out/x.iso ...   # specific ISOs
#
# Needs qemu-system-x86_64 and access to /dev/kvm (be in the 'kvm' group, or run
# with sudo). Requires ISOs built with qemu-guest-agent + live autologin (the
# current source). Artifacts (PNGs + <name>.report.txt) land in out/boot-validate/.
set -uo pipefail
CALLER_PWD="$(pwd)"
cd "$(dirname "$0")" || exit 2

_resolve_caller_path() {
  local p="$1"
  if [[ "$p" == /* ]]; then
    printf '%s' "$p"
  elif [ -e "${CALLER_PWD}/${p}" ]; then
    printf '%s' "${CALLER_PWD}/${p}"
  else
    printf '%s' "$p"
  fi
}

if [ -n "${OUT:-}" ] && [[ "$OUT" != /* ]]; then
  OUT="${CALLER_PWD}/${OUT}"
fi
OUT="${OUT:-out/boot-validate}"; mkdir -p "$OUT"
LOG="$OUT/boot-validate.log"; exec > >(tee "$LOG") 2>&1

command -v qemu-system-x86_64 >/dev/null || { echo "need qemu: sudo apt install qemu-system-x86"; exit 1; }
command -v python3 >/dev/null           || { echo "need python3"; exit 1; }
command -v xorriso >/dev/null            || { echo "need xorriso: sudo apt install xorriso"; exit 1; }
[ -r /dev/kvm ] || echo "WARN: /dev/kvm not accessible — boots will be very slow (TCG). Add yourself to the 'kvm' group or use sudo."

isos=()
for _arg in "$@"; do
  isos+=("$(_resolve_caller_path "$_arg")")
done
[ "${#isos[@]}" -gt 0 ] || isos=(out/*.iso)
rc=0 ran=0
for iso in "${isos[@]}"; do
  # A missing ISO is a failure, not a skip: with an empty out/ the default
  # glob stays literal ('out/*.iso'), and a typo'd explicit path used to make
  # the script validate NOTHING yet still exit 0 — a false green.
  [ -f "$iso" ] || { echo "FAIL (not found): $iso"; rc=1; continue; }
  ran=1
  python3 validate-boot.py "$iso" --out "$OUT" || rc=1
done
[ "$ran" = 1 ] || { echo "ERROR: no ISOs were validated"; rc=1; }
echo
echo "==== boot validation done. Screenshots + reports in: $OUT/ ===="
ls -1 "$OUT"/*.png "$OUT"/*.report.txt 2>/dev/null | sed 's/^/  /'
exit "$rc"
