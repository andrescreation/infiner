#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/4] Checking for forbidden dropped files & directories..."
FORBIDDEN_FILES="$(find . \
  -path './.git' -prune -o \
  -path './node_modules' -prune -o \
  -path './.next' -prune -o \
  \( \
    -path './.vscode' -o \
    -path './.idea' -o \
    -name '*.bat' -o \
    -name '*.cmd' -o \
    -name '*.ps1' -o \
    -name '*.vbs' -o \
    -name '*.exe' -o \
    -name '*.dll' -o \
    -name '*.scr' -o \
    -name '*.msi' -o \
    -name '*.com' -o \
    -name '*.pif' \
  \) -print)"

if [[ -n "$FORBIDDEN_FILES" ]]; then
  echo "[FAIL] Forbidden files or directories found:"
  echo "$FORBIDDEN_FILES"
  exit 1
fi

UNAUTHORIZED_SH="$(find . \
  -path './.git' -prune -o \
  -path './node_modules' -prune -o \
  -path './.next' -prune -o \
  -path './scripts' -prune -o \
  -name '*.sh' -print)"

if [[ -n "$UNAUTHORIZED_SH" ]]; then
  echo "[FAIL] Unauthorized .sh scripts found outside scripts/:"
  echo "$UNAUTHORIZED_SH"
  exit 1
fi

echo "==> [2/4] Checking for remote code injection & arbitrary execution..."
SOURCE_DIRS=(app components hooks lib)
INJECTION_HITS="$(grep -RInE '(\beval\s*\(|new\s+Function\s*\(|child_process|\bexecSync\b|\bspawnSync\b|setTimeout\s*\(\s*["'\''`]|setInterval\s*\(\s*["'\''`]|(curl|wget)\s+[^|]*\|\s*(ba)?sh|dangerouslySetInnerHTML)' "${SOURCE_DIRS[@]}" 2>/dev/null || true)"

if [[ -n "$INJECTION_HITS" ]]; then
  echo "[FAIL] Arbitrary execution or unsafe code injection pattern detected:"
  echo "$INJECTION_HITS"
  exit 1
fi

echo "==> [3/4] Checking for obfuscated or malformed code..."
HEX_UNICODE_HITS="$(grep -RInE '((\\x[0-9a-fA-F]{2}){8,}|(\\u00[0-9a-fA-F]{2}){8,}|Buffer\.from\([^)]*base64[^)]*\)\s*\.\s*toString|atob\s*\([^)]*\)\s*\))' "${SOURCE_DIRS[@]}" 2>/dev/null || true)"
if [[ -n "$HEX_UNICODE_HITS" ]]; then
  echo "[FAIL] Obfuscated hex/unicode escape chains or base64 execution detected:"
  echo "$HEX_UNICODE_HITS"
  exit 1
fi

BIDI_HITS="$(python3 -c '
import pathlib, sys
bidi = {"\u202a","\u202b","\u202c","\u202d","\u202e","\u2066","\u2067","\u2068","\u2069"}
hits = []
for base in ["app", "components", "hooks", "lib", "scripts"]:
    p = pathlib.Path(base)
    if not p.exists():
        continue
    for f in p.rglob("*"):
        if f.is_file() and f.suffix in {".ts", ".tsx", ".js", ".jsx", ".mjs", ".json", ".css", ".md", ".sh"}:
            txt = f.read_text(errors="ignore")
            for idx, line in enumerate(txt.splitlines(), 1):
                if any(ch in line for ch in bidi):
                    hits.append(f"{f}:{idx}: Trojan-Source bidirectional Unicode character")
                if len(line) > 4000:
                    hits.append(f"{f}:{idx}: Single-line obfuscated blob (>4000 chars: {len(line)})")
if hits:
    print("\n".join(hits))
' || true)"

if [[ -n "$BIDI_HITS" ]]; then
  echo "[FAIL] Trojan-Source Unicode or single-line obfuscated blob detected:"
  echo "$BIDI_HITS"
  exit 1
fi

echo "==> [4/4] Checking supply-chain hooks & secret leaks..."
LIFECYCLE_HITS="$(python3 -c '
import json
pkg = json.load(open("package.json"))
scripts = pkg.get("scripts", {})
bad = [k for k in ("preinstall", "install", "postinstall", "prepublish", "prepare") if k in scripts]
if bad:
    print("Forbidden lifecycle hooks in package.json:", ", ".join(bad))
' || true)"

if [[ -n "$LIFECYCLE_HITS" ]]; then
  echo "[FAIL] $LIFECYCLE_HITS"
  exit 1
fi

if [[ -f "pnpm-lock.yaml" ]]; then
  LOCK_HITS="$(grep -nE '(http://|git\+|\bfile:|tarball\s*:)' pnpm-lock.yaml || true)"
  if [[ -n "$LOCK_HITS" ]]; then
    echo "[FAIL] Non-HTTPS or custom tarball URLs found in pnpm-lock.yaml:"
    echo "$LOCK_HITS"
    exit 1
  fi
fi

SECRET_HITS="$(grep -RInE '(sk_live_[0-9a-zA-Z]+|SUPABASE_SERVICE_ROLE_KEY\s*=\s*["'\'']?eyJ|ghp_[0-9a-zA-Z]{20,}|AIza[0-9A-Za-z\-_]{35}|-----BEGIN (RSA |EC |OPENSSH |PRIVATE )?KEY-----)' "${SOURCE_DIRS[@]}" next.config.mjs package.json 2>/dev/null || true)"
if [[ -n "$SECRET_HITS" ]]; then
  echo "[FAIL] Hardcoded secret prefix detected:"
  echo "$SECRET_HITS"
  exit 1
fi

echo "[PASS] All anti-malware, anti-obfuscation, and supply-chain checks passed cleanly."
