#!/usr/bin/env bash
# One-time setup for the transcript harvest, from a fresh shell.
#
#   ./scripts/setup_harvest.sh
#
# Creates .venv, installs the harvest dependencies into it, and verifies the
# result. Safe to re-run: an existing .venv is reused, not rebuilt.
#
# Why a script: the manual sequence is four commands with a `source` in the
# middle, and forgetting the `source` leaves yt-dlp off PATH — which then reads
# as "harvest broken" rather than "venv not activated".
set -uo pipefail

ok()   { printf '  \033[1;32mOK\033[0m    %s\n' "$*"; }
fail() { printf '  \033[1;31mFAIL\033[0m  %s\n' "$*"; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die()  { fail "$*"; printf '\n'; exit 1; }

cd "$(dirname "${BASH_SOURCE[0]}")/.." || die "cannot find the repo root"

[ -f scripts/requirements-harvest.txt ] || die "not in the repo root (no scripts/requirements-harvest.txt) — cd into the clone first"
command -v python3 >/dev/null 2>&1 || die "python3 not found; install Python 3.9+"

step "Creating .venv"
if [ -x .venv/bin/python ]; then
  ok "already exists, reusing"
else
  python3 -m venv .venv || die "could not create .venv"
  ok "created"
fi

step "Installing harvest dependencies"
# Use the venv's pip directly rather than relying on `source`, so this works the
# same whether or not the caller activated anything.
if .venv/bin/python -m pip install --quiet --upgrade pip >/dev/null 2>&1; then
  ok "pip upgraded"
fi
if .venv/bin/python -m pip install --quiet -r scripts/requirements-harvest.txt; then
  ok "installed $(grep -cv '^\s*#' scripts/requirements-harvest.txt) requirement(s)"
else
  die "pip install failed — see the output above"
fi

step "Verifying"
YTDLP=".venv/bin/yt-dlp"
[ -x "$YTDLP" ] || die "yt-dlp missing from .venv after install"
ok "yt-dlp $("$YTDLP" --version 2>/dev/null)"
ok "python $(.venv/bin/python -c 'import sys;print("%d.%d"%sys.version_info[:2])')"

step "Next"
cat <<'EOF'
  Harvest commands need this venv active, because they call yt-dlp:

    source .venv/bin/activate
    ./scripts/check_harvest_env.sh
    ./scripts/harvest_playlists.sh --dry-run
    ./scripts/harvest_playlists.sh

  `.venv/` is gitignored, so it will never end up in a commit.
EOF
