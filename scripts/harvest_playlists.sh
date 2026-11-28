#!/usr/bin/env bash
# Harvest every playlist in data/catalog/playlists.json, in one run.
#
#   ./scripts/harvest_playlists.sh                    # all playlists not marked done
#   ./scripts/harvest_playlists.sh --only mindset     # just one (repeatable)
#   ./scripts/harvest_playlists.sh --refresh          # re-download everything
#   ./scripts/harvest_playlists.sh --dry-run          # list what would run
#
# Needs a machine where YouTube is reachable. GitHub runners are not: they get
# HTTP 403 from the transcript service and a bot wall on YouTube itself, so this
# runs from a normal connection.
#
# Why a loop and not ten commands: the playlists overlap heavily (Spiritual Realm
# and Trusting God share videos, Recomfort repeats Brokenness), so a per-playlist
# run would import the same teaching several times under different collections.
# This keeps one canonical home per video: the first playlist in registry order
# claims it, and later ones record a skip instead of a duplicate.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

REGISTRY="data/catalog/playlists.json"
WORK_DIR="${HARVEST_WORK_DIR:-.harvest}"
ONLY=()
REFRESH=0
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY+=("$2"); shift 2 ;;
    --refresh) REFRESH=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$REGISTRY" ] || die "missing $REGISTRY"
command -v python3 >/dev/null 2>&1 || die "python3 not found"

# Emit "slug<TAB>playlistId<TAB>title<TAB>done" for the playlists in scope.
python3 - "$REGISTRY" "${ONLY[@]+"${ONLY[@]}"}" <<'PY' > /tmp/pl-scope.txt
import json, sys
reg, *only = sys.argv[1:]
doc = json.load(open(reg))
rows = doc["playlists"] if isinstance(doc, dict) else doc
want = set(only)
for r in rows:
    if want and r["slug"] not in want:
        continue
    if not want and r.get("done"):
        continue        # already complete; --only overrides
    print("\t".join([r["slug"], r["playlistId"], r["title"], str(bool(r.get("done"))).lower()]))
PY

TOTAL=$(wc -l < /tmp/pl-scope.txt | tr -d ' ')
[ "$TOTAL" -gt 0 ] || { echo "nothing in scope (all playlists are marked done)"; exit 0; }

say "$TOTAL playlist(s) in scope"
cat /tmp/pl-scope.txt | while IFS=$'\t' read -r slug pid title done; do
  printf '  %-18s %-34s %s\n' "$slug" "$pid" "$title"
done

if [ "$DRY_RUN" = "1" ]; then
  echo; echo "dry run: stopping before any network call"
  exit 0
fi

# Checked after the dry run so the plan can be inspected without the toolchain.
command -v yt-dlp >/dev/null 2>&1 || die "yt-dlp not found — run: python3 -m pip install -r scripts/requirements-harvest.txt"

mkdir -p "$WORK_DIR"
SUCCEEDED=()
FAILED=()

while IFS=$'\t' read -r slug pid title done; do
  say "Playlist: $title  ($slug)"
  MANIFEST="$WORK_DIR/manifest-$slug.json"
  RAW_DIR="$WORK_DIR/raw-$slug"

  # 1. enumerate
  if [ "$REFRESH" = "1" ] || [ ! -s "$MANIFEST" ]; then
    if ! python3 scripts/yt/playlist.py \
           "https://www.youtube.com/playlist?list=$pid" -o "$MANIFEST"; then
      warn "$slug: could not enumerate the playlist"
      FAILED+=("$slug (enumerate)")
      continue
    fi
  else
    echo "reusing $MANIFEST"
  fi

  COUNT=$(python3 -c "import json;d=json.load(open('$MANIFEST'));print(len(d if isinstance(d,list) else d.get('videos') or []))")
  if [ "$COUNT" -eq 0 ]; then
    warn "$slug: playlist resolved to 0 videos (private or deleted?)"
    FAILED+=("$slug (empty)")
    continue
  fi
  echo "  $COUNT videos"

  # 2. captions -- resumable; existing files are skipped unless --refresh
  if [ "$REFRESH" = "1" ] && [ -d "$RAW_DIR" ]; then
    rm -rf "$RAW_DIR"
  fi
  set +e
  python3 scripts/harvest_thirdparty.py "$MANIFEST" -o "$RAW_DIR" \
    --workers 2 --delay 1.5 --report "$WORK_DIR/report-$slug.json" 2>&1 | tail -6
  set -e

  # 3. honest tally before importing anything
  set +e
  python3 - "$RAW_DIR" "$COUNT" "$slug" <<'PY'
import json, os, sys
raw, expected, slug = sys.argv[1], int(sys.argv[2]), sys.argv[3]
ok = blocked = empty = 0
for name in os.listdir(raw) if os.path.isdir(raw) else []:
    if not name.endswith(".json"):
        continue
    try:
        rec = json.load(open(os.path.join(raw, name)))
    except Exception:
        empty += 1
        continue
    if rec.get("status") == "ok" and rec.get("text"):
        ok += 1
    elif rec.get("status") == "blocked":
        blocked += 1
    else:
        empty += 1
print(f"  harvest: ok {ok} / blocked {blocked} / empty {empty} / playlist {expected}")
if ok:
    sys.exit(0)
sys.exit(1 if blocked else 3)   # 1 = bot wall, 3 = nothing usable
PY
  TALLY=$?
  set -e

  if [ "$TALLY" -eq 1 ]; then
    warn "$slug: every request was refused (HTTP 403). Datacenter IP, or the"
    warn "      service is down. Nothing imported for this playlist."
    FAILED+=("$slug (403)")
    continue
  fi
  if [ "$TALLY" -ne 0 ]; then
    warn "$slug: nothing usable harvested; not importing"
    FAILED+=("$slug (empty harvest)")
    continue
  fi

  # 4. import, then immediately rebuild so dedupe sees the previous playlists
  python3 scripts/import_transcripts.py \
    --src "$RAW_DIR" --collection "$slug" --manifest "$MANIFEST" || {
      warn "$slug: import failed"
      FAILED+=("$slug (import)")
      continue
    }
  python3 scripts/harvest_drive.py --build-ts
  SUCCEEDED+=("$slug")
done < /tmp/pl-scope.txt

# Final index build so the committed file reflects every playlist.
say "Final index build"
python3 scripts/harvest_drive.py --build-ts

say "Summary"
printf '  harvested: %s\n' "${SUCCEEDED[*]:-none}"
printf '  failed:    %s\n' "${FAILED[*]:-none}"
[ ${#FAILED[@]} -eq 0 ] || exit 1

cat <<'EOF'

Next:
  npm run build && npm run smoke:ui
  python3 scripts/generate_docx_packages.py
  git add -A && git commit -m "feat(transcripts): harvest curated playlists"
EOF
