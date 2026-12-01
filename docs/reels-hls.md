# Reels in small chunks (HLS)

Written 2026-12-02. Brings the smooth-playback work from the old `claude/reels-smooth-playback-cloud-a2f4cf` branch into the real Oneova app.

## What changes for people

- A reel starts as soon as you swipe to it, because its first 2 seconds are already on the phone.
- Much less data: for the next few reels the app fetches only the first 2 seconds instead of whole files. Reels you have watched replay from the phone with no download.
- Quality fits the connection: 540p on Wi-Fi (720p when the Wi-Fi is fast), 360p on mobile data, and it steps down by itself if a reel keeps stalling.
- New switch: **Settings › Reels & Playback › Data saver** (lowest quality, only the next reel's first chunk, no whole-file downloads ahead).
- Nothing breaks if a reel is not converted. It plays its original MP4, as today.

## How it works

```
Phone posts reel (MP4 to Firebase Storage, post saved in `content`)
  → reelsHlsOnCreate (Cloud Function) claims it once: hls.status = processing
  → reels-transcode (Cloud Run Job, our own FFmpeg container)
      360p / 540p / 720p, 2-second chunks, poster, tiny blurred preview
      → public bucket gs://mpepe-2b4bd-reels/reels/{postId}/…
  → post gets hls.status = ready + chunk playlist addresses
Feed: plays the chunks through a small cache on the phone; MP4 if anything is missing.
Post deleted → reelsHlsOnDelete removes its chunks.
```

| Piece | Where |
|---|---|
| Conversion job | `packages/reels_worker/` (`ladder.js`, `index.js`, `Dockerfile`, `deploy.sh`) |
| Start / clean-up functions | `functions/src/reelsHls.ts`, rules in `reelsHlsLogic.ts` |
| Only the server writes `hls` | `firestore.rules` (`content`) |
| Post model | `Content.hls` in `lib/backend/social/models/content.dart` |
| Quality choice + settings | `lib/feed/services/reel_hls.dart` |
| Chunk cache on the phone | `lib/feed/services/reel_segment_cache.dart` |
| Fetch-ahead | `lib/feed/services/reel_prefetcher.dart` |
| Player | `lib/backend/social/services/video_playback_manager.dart` |

Safety:
- The job converts only the post author's own upload (`content/{authorId}/…_post.mp4`).
- The app plays chunks only from allowed https hosts (`storage.googleapis.com` by default), never from a signed or unknown address.
- The phone cache only fetches from those hosts.
- Converted reels are public files, the same as the original MP4s are today (`storage.rules` lets anyone read `content/`).

## Settings you can change without an app update (Remote Config)

| Key | Default | Meaning |
|---|---|---|
| `reels_hls_enabled` | true | Off = every reel plays its MP4 |
| `reels_hls_hosts` | (empty) | Extra allowed hosts, comma-separated (for a CDN later) |
| `reels_hls_ahead_wifi` / `_cell` | 4 / 2 | Upcoming converted reels fetched ahead |
| `reels_hls_segments_wifi` / `_cell` | 2 / 1 | 2-second chunks fetched per upcoming reel |
| `reels_hls_cache_mb` | 300 | Phone space for chunks |
| `reels_start_rung_wifi` / `_cell` | 1 / 0 | Start quality: 0 = 360p, 1 = 540p, 2 = 720p |
| `reels_mp4_hot_wifi` / `_cell` | 5 / 3 | Not-yet-converted reels: whole files fetched right away (was 8 / 4) |
| `reels_mp4_deep_wifi` / `_cell` | 20 / 6 | Not-yet-converted reels: whole files fetched further ahead (was 55 / 18) |

On the server, setting `REELS_HLS_MODE=off` in `functions/.env.mpepe-2b4bd` stops new conversions.

## Live since 2026-12-02

- Job `reels-transcode` (us-central1), bucket `gs://mpepe-2b4bd-reels`, account `reels-worker`.
- Functions `reelsHlsOnCreate` and `reelsHlsOnDelete` (europe-west1, next to the database).
- Firestore rules with the `hls` lock.
- Test: reel `ujkh5UcXLZhziqNc0eM8` (8 s, 9.7 MB MP4) converted in about a minute. Its first 360p chunk is 129 KB.
- Deploy from a worktree needs `functions/.env.mpepe-2b4bd` with the `REELS_*` lines (it is not in git).
- `gcloud` must run as an account with access to the project (`syinfoc@gmail.com` works on this Mac).

## Deploy plan (done 2026-12-02, kept for redeploys)

1. **Job and bucket**: run `packages/reels_worker/deploy.sh`. It creates the public bucket `gs://mpepe-2b4bd-reels`, the `reels-worker` service account and the `reels-transcode` job, and lets Cloud Functions start it.
2. **Functions and rules only**:
   `firebase deploy --only functions:reelsHlsOnCreate,functions:reelsHlsOnDelete,firestore:rules`
3. **App**: the next Play internal build carries the app side. Old app versions keep playing MP4s.
4. **Check**: post a reel. Within about a minute its post should show `hls.status: ready`, and it should play from `127.0.0.1` in the app log.

Cost (estimate, not measured): one conversion of a 30-second reel takes about 20 to 40 seconds of a 4 vCPU job, well under a cent. Storage adds about 3 smaller copies per reel. Delivery should drop, since phones fetch about 2 seconds of upcoming reels instead of whole files.

## Later

- Convert existing reels (a one-off backfill). Until then they play as MP4s.
- Cloud CDN in front of the bucket, then add its host to `reels_hls_hosts`.
- Move originals to cheaper storage once old app versions (which play only the MP4) are gone.
