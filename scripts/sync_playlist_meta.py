#!/usr/bin/env python3
"""Fill in real playlist titles and video counts in the playlist registry.

The registry at data/catalog/playlists.json holds a slug, a display title and a
playlist id per collection. Writing the titles by hand meant placeholder names
("Playlist 4"), which would have shown up on the Collections cards.

This script reads each playlist's title and video count from its YouTube page and
writes them back. It does not touch transcripts or the app.

    python3 scripts/sync_playlist_meta.py            # update the registry in place
    python3 scripts/sync_playlist_meta.py --dry-run  # report only

Getting the page needs a host that can reach YouTube. This sandbox cannot (the
TLS handshake is dropped at the SNI), so in practice this runs where YouTube is
reachable, or the titles are filled in from a page fetch.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.request

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
REGISTRY = os.path.join(ROOT_DIR, "data", "catalog", "playlists.json")

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
    ),
    "Accept-Language": "en-US,en;q=0.9",
}


def scrape_meta(playlist_id: str, timeout: int = 45) -> dict:
    """Return {title, videoCount, hiddenCount} for a playlist, or {} on failure."""
    url = f"https://www.youtube.com/playlist?list={playlist_id}"
    req = urllib.request.Request(url, headers=HEADERS)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            html = resp.read().decode("utf-8", "replace")
    except Exception as exc:
        print(f"  fetch failed: {exc}", file=sys.stderr)
        return {}

    meta: dict = {}

    # <meta property="og:title" content="PLAYLIST NAME">
    m = re.search(r'<meta\s+property="og:title"\s+content="([^"]*)"', html)
    if m:
        title = m.group(1).replace(" - YouTube", "").strip()
        if title:
            meta["title"] = title

    # "37 videos" / "9 videos" in the playlist header.
    m = re.search(r'(\d+)\s+videos?\b', html)
    if m:
        meta["videoCount"] = int(m.group(1))

    # "2 unavailable videos are hidden" — those can never yield a transcript.
    m = re.search(r'(\d+)\s+unavailable videos?', html)
    if m:
        meta["hiddenCount"] = int(m.group(1))

    return meta


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    with open(REGISTRY, "r", encoding="utf-8") as f:
        doc = json.load(f)

    changed = 0
    for pl in doc["playlists"]:
        print(f"{pl['slug']:<18} {pl['playlistId']}")
        meta = scrape_meta(pl["playlistId"])
        if not meta:
            print("  (no metadata; keeping current values)")
            continue
        if meta.get("title") and meta["title"] != pl.get("title"):
            print(f"  title: {pl.get('title')!r} -> {meta['title']!r}")
            pl["title"] = meta["title"]
            changed += 1
        for key in ("videoCount", "hiddenCount"):
            if key in meta and meta[key] != pl.get(key):
                print(f"  {key}: {pl.get(key)} -> {meta[key]}")
                pl[key] = meta[key]
                changed += 1

    if changed and not args.dry_run:
        with open(REGISTRY, "w", encoding="utf-8") as f:
            json.dump(doc, f, ensure_ascii=False, indent=2)
            f.write("\n")
        print(f"\nupdated {changed} field(s) in {os.path.relpath(REGISTRY, ROOT_DIR)}")
    else:
        print(f"\n{changed} change(s); nothing written" if args.dry_run else "\nnothing to update")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
