'use strict';
/**
 * Reels transcode job (Cloud Run Job, one execution per reel).
 *
 * Started by the `reelsHlsOnCreate` Cloud Function (functions/src/reelsHls.ts)
 * after the app posts a reel. It turns the uploaded MP4 into small HLS chunks
 * in 360p / 540p / 720p so the app can start a reel from its first 2-second
 * chunk instead of downloading the whole file.
 *
 * Env set per run by the function:
 *   SOURCE_BUCKET, SOURCE_OBJECT (content/{uid}/..._post.mp4), CONTENT_ID,
 *   COVER_MS (optional, the creator's chosen cover moment)
 * Env set on the job once (packages/reels_worker/deploy.sh):
 *   REELS_BUCKET    public bucket for the chunks, e.g. mpepe-2b4bd-reels
 *   REELS_CDN_BASE  public base URL (default https://storage.googleapis.com/<REELS_BUCKET>)
 *
 * The original MP4 stays as the post's `mediaUrl`, so older app versions and
 * any reel that fails here keep playing exactly as before.
 */
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');
const admin = require('firebase-admin');
const { Storage } = require('@google-cloud/storage');
const {
  parseProbe, chooseRungs, buildHlsArgs, buildPosterArgs, sourceOwner, readyHlsDoc,
} = require('./ladder');

const run = promisify(execFile);
const IMMUTABLE = 'public, max-age=31536000, immutable';
const MAX_SECONDS = 600;

function env(name, fallback) {
  const v = process.env[name] ?? fallback;
  if (v === undefined || v === '') throw new Error(`missing env ${name}`);
  return v;
}

function contentTypeFor(file) {
  if (file.endsWith('.m3u8')) return 'application/vnd.apple.mpegurl';
  if (file.endsWith('.ts')) return 'video/mp2t';
  if (file.endsWith('.jpg')) return 'image/jpeg';
  return 'application/octet-stream';
}

async function listFiles(dir) {
  const out = [];
  for (const entry of await fs.readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) out.push(...(await listFiles(full)));
    else out.push(full);
  }
  return out;
}

/**
 * Uploads with a small worker pool (segments are many small files).
 * Playlists go last, so a player never sees a playlist before its chunks.
 */
async function uploadAll(bucket, localDir, prefix) {
  const files = await listFiles(localDir);
  const isPlaylist = (f) => f.endsWith('.m3u8');
  const upload = async (file) => {
    const rel = path.relative(localDir, file).split(path.sep).join('/');
    await bucket.upload(file, {
      destination: `${prefix}/${rel}`,
      resumable: false,
      metadata: { contentType: contentTypeFor(file), cacheControl: IMMUTABLE },
    });
  };
  async function pool(list) {
    let next = 0;
    const worker = async () => {
      while (next < list.length) await upload(list[next++]);
    };
    await Promise.all(Array.from({ length: 16 }, worker));
  }
  await pool(files.filter((f) => !isPlaylist(f)));
  await pool(files.filter(isPlaylist));
}

async function main() {
  const sourceBucket = env('SOURCE_BUCKET');
  const sourceObject = env('SOURCE_OBJECT');
  const contentId = env('CONTENT_ID');
  const coverSeconds = Number(process.env.COVER_MS || 0) / 1000;
  const reelsBucketName = env('REELS_BUCKET');
  const cdnBase = env('REELS_CDN_BASE', `https://storage.googleapis.com/${reelsBucketName}`)
    .replace(/\/+$/, '');

  if (!/^[A-Za-z0-9_-]{1,128}$/.test(contentId)) throw new Error('bad_content_id');
  const ownerId = sourceOwner(sourceObject);
  if (!ownerId) throw new Error('bad_source_path');

  admin.initializeApp();
  const db = admin.firestore();
  const storage = new Storage();
  const ref = db.collection('content').doc(contentId);
  const prefix = `reels/${contentId}`;
  const reelsBucket = storage.bucket(reelsBucketName);

  const work = await fs.mkdtemp(path.join(os.tmpdir(), 'reel-'));
  const input = path.join(work, 'input');
  const out = path.join(work, 'out');
  await fs.mkdir(out);

  try {
    // The source must belong to the post's author.
    const before = await ref.get();
    if (!before.exists) throw new Error('post_deleted');
    if (before.get('authorId') !== ownerId) throw new Error('owner_mismatch');

    await storage.bucket(sourceBucket).file(sourceObject).download({ destination: input });

    const { stdout } = await run('ffprobe', [
      '-v', 'error', '-show_streams', '-show_format', '-of', 'json', input,
    ]);
    const probe = parseProbe(JSON.parse(stdout));
    if (!(probe.duration > 0)) throw new Error('no_duration');
    if (probe.duration > MAX_SECONDS) throw new Error('too_long');
    const rungs = chooseRungs(probe.width, probe.height);

    await run('ffmpeg', buildHlsArgs(input, out, rungs, probe.hasAudio, probe.fps), {
      maxBuffer: 64 * 1024 * 1024,
    });
    await run('ffmpeg', buildPosterArgs(
      input, path.join(out, 'poster.jpg'), path.join(work, 'tiny.jpg'), probe.duration, coverSeconds,
    ));

    const tinyBase64 = (await fs.readFile(path.join(work, 'tiny.jpg'))).toString('base64');
    const firstSegment = await fs.stat(path.join(out, 'v0', 'seg_000.ts'));

    await uploadAll(reelsBucket, out, prefix);

    const hls = readyHlsDoc({
      base: `${cdnBase}/${prefix}`, rungs, probe, tinyBase64, firstSegmentBytes: firstSegment.size,
    });

    // The post may have been deleted while we worked: clean up instead.
    const written = await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return false;
      const update = {
        hls: { ...hls, readyAt: admin.firestore.FieldValue.serverTimestamp() },
        'mediaMetadata.isAdaptiveBitrate': true,
        'mediaMetadata.resolutions': rungs.map((r) => `${Math.min(r.width, r.height)}p`),
        'mediaMetadata.posterFrameUrl': hls.posterUrl,
      };
      // Keep a cover the creator chose; fill one in when there is none.
      const meta = snap.get('mediaMetadata') || {};
      if (!meta.thumbnailUrl) update['mediaMetadata.thumbnailUrl'] = hls.posterUrl;
      tx.update(ref, update);
      return true;
    });
    if (!written) {
      await reelsBucket.deleteFiles({ prefix: `${prefix}/` }).catch(() => {});
      console.log(JSON.stringify({ msg: 'reel deleted while processing', contentId }));
      return;
    }
    console.log(JSON.stringify({ msg: 'reel ready', contentId, rungs: rungs.length }));
  } catch (err) {
    const reason = String(err && err.message ? err.message : err).slice(0, 200);
    console.error(JSON.stringify({ msg: 'reel failed', contentId, err: reason }));
    await ref.update({
      'hls.status': 'failed',
      'hls.error': reason,
      'hls.failedAt': admin.firestore.FieldValue.serverTimestamp(),
    }).catch(() => {});
    // A post that is gone or not this user's is not worth a retry.
    if (!['post_deleted', 'owner_mismatch', 'too_long', 'no_duration'].includes(reason)) {
      process.exitCode = 1;
    }
  } finally {
    await fs.rm(work, { recursive: true, force: true });
  }
}

main();
