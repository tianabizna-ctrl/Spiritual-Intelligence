#!/usr/bin/env bash
# Check everything the harvest needs, before you run it.
#
#   ./scripts/check_harvest_env.sh
#
# Prints one line per requirement with OK / FAIL, and for each failure the exact
# command that fixes it. Exits non-zero if anything blocking is missing.
#
# Written after a run failed with "no such file or directory" because the shell
# was in ~ instead of the repo. That error names the missing path but not the
# cause, so this checks the cause first.
set -uo pipefail

ok()   { printf '  \033[1;32mOK\033[0m    %s\n' "$*"; }
fail() { printf '  \033[1;31mFAIL\033[0m  %s\n' "$*"; }
warn() { printf '  \033[1;33mWARN\033[0m  %s\n' "$*"; }
hint() { printf '        %s\n' "$*"; }

BLOCKING=0

echo
echo "Harvest environment check"
echo "========================="
echo

# --- 1. right directory? -------------------------------------------------
if [ -f scripts/harvest_playlists.sh ] && [ -f data/catalog/playlists.json ]; then
  ok "in the repo: $(pwd)"
else
  fail "not in the repo root (no scripts/harvest_playlists.sh here)"
  hint "you are in: $(pwd)"
  hint "run:  cd /path/to/Spiritual-Intelligence"
  hint "if you have not cloned it yet:"
  hint "  git clone https://github.com/tianabizna-ctrl/Spiritual-Intelligence.git"
  hint "  cd Spiritual-Intelligence"
  BLOCKING=1
  # Nothing below can be checked meaningfully outside the repo.
  echo
  echo "Stopping: fix the directory first."
  exit 1
fi

# --- 2. python ----------------------------------------------------------
if command -v python3 >/dev/null 2>&1; then
  ok "python3 $(python3 -c 'import sys;print("%d.%d"%sys.version_info[:2])')"
else
  fail "python3 not found"
  hint "install Python 3.9+ (macOS: brew install python)"
  BLOCKING=1
fi

# --- 3. dependencies ----------------------------------------------------
if command -v yt-dlp >/dev/null 2>&1; then
  ok "yt-dlp $(yt-dlp --version 2>/dev/null)"
else
  fail "yt-dlp not on PATH"
  hint "install into a venv (recommended on macOS, which blocks system installs):"
  hint "  python3 -m venv .venv && source .venv/bin/activate"
  hint "  pip install -r scripts/requirements-harvest.txt"
  BLOCKING=1
fi

# PEP 668: a plain `pip install` on macOS system Python fails with
# "externally-managed-environment". Detect it so the advice is upfront.
if python3 -c "import sysconfig,os,sys; p=sysconfig.get_path('stdlib'); sys.exit(0 if os.path.exists(os.path.join(p,'EXTERNALLY-MANAGED')) else 1)" 2>/dev/null; then
  warn "this python is externally managed (PEP 668); use a venv, not --break-system-packages"
fi

# --- 4. network ---------------------------------------------------------
echo
probe() {  # probe <label> <url>
  local label="$1" url="$2" code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 12 -A \
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/126 Safari/537.36' \
    "$url" 2>/dev/null)
  case "$code" in
    200|301|302) ok "$label reachable (HTTP $code)" ;;
    403)         warn "$label refused the request (HTTP 403) — it may still work with cookies, or your IP is rate-limited" ;;
    000|"")      fail "$label unreachable (no response)" ; hint "check your connection, VPN, or a firewall" ;;
    *)           warn "$label answered HTTP $code" ;;
  esac
}
probe "youtube.com" "https://www.youtube.com"
probe "transcript service" "https://youtubetotranscript.com/robots.txt"

# --- 5. what would run --------------------------------------------------
echo
if command -v python3 >/dev/null 2>&1; then
  PENDING=$(python3 - <<'PY' 2>/dev/null
import json
try:
    doc = json.load(open("data/catalog/playlists.json"))
except Exception:
    print("?"); raise SystemExit
rows = doc["playlists"] if isinstance(doc, dict) else doc
pending = [r for r in rows if not r.get("done")]
total = sum(int(r.get("videoCount") or 0) for r in pending)
hidden = sum(int(r.get("hiddenCount") or 0) for r in pending)
print(f"{len(pending)} playlist(s) pending, {total} videos listed, {hidden} hidden, {total-hidden} transcribable")
PY
)
  ok "plan: $PENDING"
  hint "inspect it:  ./scripts/harvest_playlists.sh --dry-run"
fi

echo
if [ "$BLOCKING" -eq 0 ]; then
  printf '\033[1;32mReady.\033[0m Run:  ./scripts/harvest_playlists.sh --dry-run\n\n'
  exit 0
fi
printf '\033[1;31mBlocked.\033[0m Fix the FAIL lines above, then re-run this check.\n\n'
exit 1
