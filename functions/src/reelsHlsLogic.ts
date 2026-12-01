/**
 * Pure rules for the reels HLS pipeline (functions/src/reelsHls.ts).
 * No cloud calls here, so they can be tested locally.
 */

/** The app's reel upload path: content/{uid}/{id}_post.mp4 (upload_service.dart). */
const SOURCE_PATH = /^content\/([A-Za-z0-9_-]{1,128})\/[A-Za-z0-9_.-]{1,200}_post\.mp4$/;

export const SAFE_ID = /^[A-Za-z0-9_-]{1,128}$/;

export type HlsJob = { sourceObject: string; coverMs: number };

/**
 * Decides whether a newly created post should be converted to HLS chunks,
 * and from which uploaded file. Returns null to skip.
 *
 * Only short videos the author uploaded through the app qualify: the source
 * must be the author's own `content/{authorId}/…_post.mp4` file, so a post
 * cannot point the job at someone else's upload.
 */
export function planHlsJob(contentId: string, data: Record<string, unknown> | undefined): HlsJob | null {
  if (!data || !SAFE_ID.test(contentId)) return null;
  if (data.type !== 'short_video') return null;
  if (data.hls !== undefined) return null; // already claimed or done
  const authorId = typeof data.authorId === 'string' ? data.authorId : '';
  if (!SAFE_ID.test(authorId)) return null;
  const paths = Array.isArray(data.storagePaths) ? data.storagePaths : [];
  const source = paths.find((p): p is string => typeof p === 'string' && SOURCE_PATH.test(p));
  if (!source) return null;
  const owner = SOURCE_PATH.exec(source)![1];
  if (owner !== authorId) return null;
  const meta = (data.mediaMetadata ?? {}) as Record<string, unknown>;
  const durationMs = Number(meta.durationMs ?? 0);
  // Ten minutes is the job's own limit; skip early to save a job run.
  if (durationMs > 10 * 60 * 1000) return null;
  const cover = Number(data.coverTimeMs ?? 0);
  return { sourceObject: source, coverMs: Number.isFinite(cover) && cover > 0 ? Math.round(cover) : 0 };
}
