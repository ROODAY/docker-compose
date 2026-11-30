# Radarr/Sonarr: prefer the smallest acceptable 1080p release

Date: 2026-11-30
Host: intimidator (Radarr, Sonarr, Prowlarr, qBittorrent, recyclarr 9.0.0)

## Intent

When I pick releases by hand, the rule is:
1. Quality is 1080p.
2. The Peers column is blue, meaning **more than 10 seeders**. In both apps, `frontend/src/InteractiveSearch/Peers.tsx` colours 11–50 seeders light blue and 51+ dark blue; leechers don't count.
3. Out of what's left, take the **smallest file**.

I want Radarr and Sonarr to follow this rule on their own, both for new grabs and in one pass over the existing library. I want to keep recyclarr and TRaSH Guides doing the config, not write a custom script.

## Current state (read from the live system)

- recyclarr configs are in `/mnt/docker/recyclarr/configs/`. They are not in this repo.
  - `hd-bluray-web.yml` sets Radarr to the TRaSH HD Bluray + WEB profile (id 8). 503 of 508 movies use it.
  - `web-1080p.yml` sets Sonarr to the TRaSH WEB-1080p profile (id 9). All 198 series use it.
- Both profiles have `upgrade.allowed: false`.
- **Release-group tier scores of +1600 to +1800** dominate the ranking. Sonarr also gives +75 per streaming service.
- **x265 is blocked at 1080p** by `x265 (HD)` at -10000 in both apps. It comes from the "Golden Rule HD" group.
- **Quality definitions have no max or preferred size.** Radarr's minimum for Bluray-1080p is 50.8 MB/min (about 6 GB for a 2-hour film), so small Blu-ray encodes are rejected.
- **All indexers have minimum seeders set to 1.** TorrentLeech has priority 1 and the public indexers have 25.
- **Library:** movies total 3.4 TB (median 6 GB, 90th percentile 15 GB). TV totals 4.5 TB.

How releases are ranked (`DownloadDecisionComparer.cs`): quality → custom format score → protocol → indexer priority → indexer flags → seeders (rounded log10, so 11–31 and 32–316 are separate groups) → closeness to the preferred size. Size comes last, so "smallest" has to be expressed as custom format score to win over seeders.

## Goals / non-goals / anti-goals

- **Goal:** new grabs follow the 3-step rule without manual work.
- **Goal:** one pass that replaces existing large files, using built-in features (Cutoff Unmet → Search All, or Huntarr).
- **Goal:** everything is defined in recyclarr config, which stays the source of truth.
- **Non-goal:** 4K. The UHD profile (5 movies) and the "Any" profiles are left alone.
- **Anti-goal:** grabbing junk. Keep every TRaSH -10000 filter (LQ, BR-DISK, Upscaled, Bad Dual Groups, and so on) except `x265 (HD)`.
- **Anti-goal:** files being replaced over and over without end. The "upgrade until" score, set to the top size band, prevents this.

## Approaches considered

- **A. Keep TRaSH for filtering and rank by size with our own custom formats (chosen).** Keeps the junk filters, stays in recyclarr, and needs no script.
- **B. Switch to Profilarr/Dictionarry "efficient" profiles.** Rejected: it means changing tools, and recyclarr can already do everything here.
- **C. Drop the guides and configure by hand.** Rejected: loses the junk filtering and still needs A's size trick.

## Design

### Seeders (Prowlarr)
- Set Minimum Seeders to **11** for every indexer, in Prowlarr's app sync settings so it reaches both apps.
- Accepted downside: rare titles with 10 or fewer seeders won't be grabbed automatically and need a manual pick.

### Radarr (`hd-bluray-web.yml`)
- **Tier scores:** set `HD Bluray Tier 01–03` and `WEB Tier 01–03` to 0 through `score` overrides.
- **x265:** remove `x265 (HD)` from the Golden Rule HD `select`, which also drops the group.
- **Size bands:** add local custom formats through `resource_providers` (`type: custom-formats`, a local folder under `/mnt/docker/recyclarr/`). Radarr's size custom format checks `min < size <= max` in GB and scores existing files on their real size, so the downgrade pass works. Proposed bands (my call, easy to adjust):

  | Custom format | Size | Score |
  |---|---|---|
  | Size ≤3GB | 0–3 GB | +400 |
  | Size 3–5GB | 3–5 GB | +300 |
  | Size 5–8GB | 5–8 GB | +200 |
  | Size 8–12GB | 8–12 GB | +100 |
  | larger than 12 GB | (no custom format) | 0 |

- **Profile:** `upgrade.allowed: true` and `until_score: 400`. Minimum custom format score stays 0, so -10000 junk is still rejected.
- **Quality definitions:** lower the Bluray-1080p minimum to around the WEB level (12.5 MB/min) so small Blu-ray encodes are allowed. Set preferred size near the minimum, which makes it the final tiebreaker. Set a max of about 2× today's median. Use recyclarr's per-quality overrides if v9 supports them; the builder should check, and otherwise use `preferred_ratio` plus a note.
- **Result:** 1080p only → highest size-band score → TorrentLeech before public indexers → seeders group → closest to the small preferred size.

### Sonarr (`web-1080p.yml`): approved
Size custom formats don't work cleanly for TV. Sonarr scores a release on its total size (`DownloadDecisionMaker.cs` passes `Release.Size`), so season packs would always rank below single episodes. Existing files are scored one episode at a time.

**Season packs are a must** (user requirement): when I grab TV by hand, I usually take season packs. Sonarr's ranking already prefers full-season packs, right after custom format score: quality → score → protocol → **full season** → episode count → indexer priority → seeders → size. So only the custom format score can push a pack below single episodes. An x265 bonus on its own would let an x265 single episode beat an x264 pack, so packs get the same bonus.

- **Tier and streaming scores:** set the tier, WEB Scene and per-service +75 scores to 0.
- **x265:** remove `x265 (HD)`. Add the TRaSH `x265` custom format (from the Miscellaneous group) at **+100**, as a stand-in for "smaller". A 1080p HEVC episode is usually about half the size of x264.
- **Season Pack:** add the TRaSH `Season Pack` custom format (the "[Optional] Season Packs" group, already listed but commented out in the yml) at **+110**. That is slightly more than x265, so a Repack/Proper bonus (+5 to +7) on a single episode can't tip it over a pack. Results:
  - x265 pack scores 210, which beats everything.
  - An x264 pack (110) beats an x265 single episode (100).
  - An x264 single episode scores 0.
- **Profile:** `upgrade.allowed: true`, `until_score: 210`. The downgrade pass swaps x264 single-episode files for packs or x265, and x264 packs for x265 packs, as long as there are 11+ seeders.
- **Builder check:** confirm that existing episode files keep the release type they came from, so files imported from a pack score the Season Pack +100 and aren't "upgraded" to a single x265 episode. Also check the Media Management setting for when a pack counts as an upgrade (all episodes vs a threshold) and pick a sensible value.
- **Quality definitions:** preferred size near the minimum and a max cap. These limits are per minute, which works correctly for packs.
- **Known gap:** between two x264 releases, more seeders beats a smaller size, because seeders are compared before preferred size.

### One-pass downgrade
- After recyclarr syncs, check in the UI that big files show a low score, then use Wanted → Cutoff Unmet → Search All.
- To avoid hitting TorrentLeech's rate limits with about 480 movies and 198 series, consider Huntarr (paced searching) or searching in batches. The builder decides, but should look at the size of the Cutoff Unmet list first.
- Disk space: replaced torrents keep seeding through the hardlink until qBittorrent removes them. TorrentLeech has seed ratio 99999 in Prowlarr, so TorrentLeech originals seed indefinitely and their space isn't freed until you remove them in qBittorrent. /mnt/storage has 20 TB free, so this is not urgent.

### One 1080p tier (added during planning)
Both TRaSH profiles rank by quality first, and the HD Bluray + WEB profile puts `Bluray-1080p` above the `WEB 1080p` group. A 10 GB Blu-ray encode would beat a 3 GB WEB-DL before size is ever compared. Your rule is just "1080p", so both profiles get a single quality group:
- **Radarr:** group `1080p` = Bluray-1080p + WEBDL-1080p + WEBRip-1080p. Bluray-720p is disallowed (my call: your rule says 1080p). That affects 2 movies and the handful of DVDs, which become "cutoff unmet" and get picked up by the pass.
- **Sonarr:** group `1080p` = WEBDL-1080p + WEBRip-1080p + Bluray-1080p (my call: TRaSH excludes Blu-ray for TV, but your rule is just 1080p, and older shows are often only available as Blu-ray packs). HDTV-1080p stays disallowed.
- `until_quality: 1080p` in both.

### Fix recyclarr first (found during planning)
recyclarr 9.0.0 was automerged on about 2026-11-29 and has crashed on start since then: `Set RECYCLARR_API_KEY or RECYCLARR_API_KEY_FILE`. v9 runs as a server and needs a key of at least 32 characters, plus `restart: unless-stopped`. Nothing syncs until this is fixed.

## Constraints

- recyclarr configs are on intimidator, not in git. Back up `configs/` before editing. recyclarr runs in server mode and reads local folders at startup, so restart the container after adding custom format JSON.
- Use `recyclarr sync --preview` before the real sync.
- Indexer minimum seeders are set in Prowlarr, which syncs them to the apps.

## Left to the builder
- Exact quality-definition numbers, and whether recyclarr 9 supports per-quality size overrides.
- The custom format JSON schema for the size spec (check against an existing Radarr export).
- How to pace the downgrade pass.

## Implementation notes (2026-11-30, as built on intimidator and engager)

- **recyclarr 9 fixed** (PR #60): `RECYCLARR_API_KEY` from `.env` plus `restart: unless-stopped`. The server syncs daily at 00:00 local time.
- **Host files** (not in git; same on both hosts). Paths are under `/mnt/docker/recyclarr` on intimidator and `~/docker-compose/engager/data/recyclarr` on engager:
  - `configs/hd-bluray-web.yml`, `configs/web-1080p.yml`
  - `settings.yml` (`resource_providers` for both local custom-format folders)
  - `custom-formats/radarr/size-*.json` (size bands, in GiB: Radarr compares against `min`/`max` GiB)
  - `custom-formats/{radarr,sonarr}/lq-allow-small.json`
  - Originals: `configs.bak-2026-11-30/`, `settings.yml.bak-2026-11-30`
- **TRaSH group defaults:** Golden Rule HD, HD/UHD boost and Sonarr's Streaming Services General sync *by default*, so they are under `skip`. LQ is a default in the Unwanted group, so it is under `exclude`.
- **LQ exception (user decision):** TRaSH LQ was replaced by a local copy named "LQ (small groups allowed)", at -10000, that drops YTS/YIFY, PSA, Pahe, MeGusta and (Radarr) Tigole. YTS was most of the existing small files. The copy does **not** follow guide updates; regenerate it from `trash-guides/.../json/{radarr,sonarr}/cf/lq.json` if TRaSH changes LQ. To block a group again, add its spec back and sync. Existing files from that group then score -10000 and are replaced on the next search.
- **Minimum seeders 11**: `torrentBaseSettings.appMinimumSeeders` on every Prowlarr indexer (5 on intimidator, 4 on engager), synced to both apps.
- **Radarr Cutoff Unmet ignores custom format score** (`MovieCutoffService.cs` is quality-only), so the movie downgrade pass searches movies whose file scores below 400 with `MoviesSearch`, 50 at a time. Sonarr's Cutoff Unmet does include score, so TV uses the built-in `CutoffUnmetEpisodeSearch`. Driver: `~/arr-downgrade/pass.py` on each host (log next to it).
- **Verified:** existing movie files score by size; episodes from season packs carry Season Pack; spot check on a 14.3 GiB movie ranked a 2.3 GiB YTS release (47 seeders) first.
