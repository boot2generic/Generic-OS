#!/usr/bin/env bash
# iso/verify-ci.sh — Local 1:1 mirror of Generic-OS/.github/workflows/ci.yml.
# Runs every lint, syntax, packaging selftest, dotfiles audit, and Debian
# package-candidate check locally before pushing. Never silently skips CI tools.
set -euo pipefail

ISO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${ISO_DIR}/.." && pwd)"
cd "$REPO_ROOT"

resolve_tool() {
  local name="$1"
  if command -v "$name" >/dev/null 2>&1; then
    command -v "$name"
    return 0
  fi
  if [[ -x "${HOME}/.nix-profile/bin/${name}" ]]; then
    printf '%s\n' "${HOME}/.nix-profile/bin/${name}"
    return 0
  fi
  return 1
}

SC_BIN="$(resolve_tool shellcheck || true)"
if [[ -z "$SC_BIN" ]]; then
  echo "ERROR: shellcheck is required for Generic-OS CI parity (install via apt or nix profile install nixpkgs#shellcheck)" >&2
  exit 1
fi

echo "=== [1/5] ShellCheck (-S warning, exact ci.yml list) ==="
mapfile -t SC_FILES < <(/usr/bin/python3 -I -B -X pycache_prefix=/dev/null/no-pyc - "$REPO_ROOT/.github/workflows/ci.yml" <<'PYEOF'
import re, shlex, sys
from pathlib import Path

wf = Path(sys.argv[1])
collapsed = re.sub(r"\\\r?\n[ \t]*", " ", wf.read_text(encoding="utf-8", errors="ignore"))
files: list[str] = []
for m in re.finditer(r"(?m)^[ \t]*shellcheck\b([^\n]+)$", collapsed):
    toks = shlex.split(m.group(1))
    skip_next = False
    for t in toks:
        if skip_next:
            skip_next = False
            continue
        if t in ("-S", "-s", "-e", "-i", "-f", "-P"):
            skip_next = True
            continue
        if not t.startswith("-") and t not in files:
            files.append(t)
for f in files:
    print(f)
PYEOF
)

if [[ ${#SC_FILES[@]} -eq 0 ]]; then
  echo "ERROR: could not extract shellcheck targets from .github/workflows/ci.yml" >&2
  exit 1
fi

for f in "${SC_FILES[@]}"; do
  if [[ ! -f "$f" ]]; then
    echo "FAIL: ci.yml shellcheck target missing: $f" >&2
    exit 1
  fi
  if git -C "$REPO_ROOT" check-ignore -q -- "$f" 2>/dev/null; then
    echo "FAIL: ci.yml shellcheck target is gitignored (missing from iso/.gitignore whitelist?): $f" >&2
    exit 1
  fi
done
"$SC_BIN" -S warning "${SC_FILES[@]}"
echo "[ok] shellcheck -S warning passed (${#SC_FILES[@]} scripts/hooks)"

echo
echo "=== [2/5] Python syntax (iso/validate-boot.py) ==="
python3 -m py_compile iso/validate-boot.py
echo "[ok] iso/validate-boot.py compiled cleanly"

echo
echo "=== [3/5] Zero-PII package-release.sh selftest ==="
./iso/package-release.sh --selftest

echo
echo "=== [4/5] Debian package-list candidate resolution ==="
./iso/check-packages.sh

echo
echo "=== [5/5] Dotfiles submodule tests & security audit ==="
if [[ "${SKIP_SUBMODULE_CI:-0}" == "1" ]]; then
  echo "[*] skipped submodule checks (SKIP_SUBMODULE_CI=1)"
elif [[ -x dotfiles/tests/run-tests.sh && -x dotfiles/scripts/security-audit.sh ]]; then
  ./dotfiles/tests/run-tests.sh
  ./dotfiles/scripts/security-audit.sh --ci --skip-drift
else
  echo "WARN: dotfiles submodule is not initialized or lacks tests/run-tests.sh" >&2
fi

echo
echo "[ok] Generic-OS local CI parity PASSED."
