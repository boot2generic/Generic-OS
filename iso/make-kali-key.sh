#!/usr/bin/env bash
# Download the Kali archive keyring (online, build host) and hard-fail unless
# the pinned fingerprint is present — same trust discipline as the repo's
# Mullvad/LibreWolf installers. Writes the verified keyring to cache/.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=/dev/null
. ./config.env

OUT=cache/kali-archive-keyring.gpg
mkdir -p cache

echo "[kali-key] downloading $KALI_KEYRING_URL"
curl -fsSL --proto '=https' --tlsv1.2 "$KALI_KEYRING_URL" -o "$OUT"

echo "[kali-key] verifying fingerprint $KALI_KEY_FPR"
pub_count=$(gpg --show-keys --with-colons "$OUT" 2>/dev/null | awk -F: '/^pub:/{c++} END{print c+0}')
if [ "$pub_count" -ne 1 ]; then
  echo "[kali-key] FATAL: expected exactly 1 public key in downloaded keyring, found $pub_count" >&2
  rm -f "$OUT"
  exit 1
fi
primary_fpr=$(gpg --show-keys --with-colons "$OUT" 2>/dev/null \
  | awk -F: '/^pub:/{p=1;next} /^sub:/{p=0} /^fpr:/ && p{print $10; p=0}')
if [ "$primary_fpr" != "$KALI_KEY_FPR" ]; then
  echo "[kali-key] FATAL: primary key fingerprint mismatch (got '${primary_fpr:-none}', expected '$KALI_KEY_FPR')" >&2
  echo "[kali-key] update KALI_KEY_FPR in config.env per" >&2
  echo "           https://www.kali.org/blog/new-kali-archive-signing-key/" >&2
  rm -f "$OUT"
  exit 1
fi
echo "[kali-key] OK → $OUT"
