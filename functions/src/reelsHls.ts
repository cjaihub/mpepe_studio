/**
 * Reels HLS pipeline: makes reels start instantly and use less data.
 *
 * reelsHlsOnCreate: when a short video is posted, claims it once
 * (`hls.status: 'processing'`) and starts the `reels-transcode` Cloud Run Job
 * (our own FFmpeg container, packages/reels_worker). The job writes
 * 360p / 540p / 720p HLS chunks to the public reels bucket and sets
 * `hls.status: 'ready'` with the playlist URLs. The original MP4 stays the
 * post's `mediaUrl`, so anything that is not converted keeps playing as before.
 *
 * reelsHlsOnDelete: deletes a post's chunks when the post is deleted.
 *
 * Only these functions and the job write `hls` (firestore.rules).
 */
import { onDocumentCreated, onDocumentDeleted } from 'firebase-functions/v2/firestore';
import { defineString } from 'firebase-functions/params';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { google } from 'googleapis';
import { planHlsJob, SAFE_ID } from './reelsHlsLogic';

const reelsJobName = defineString('REELS_JOB_NAME', { default: 'reels-transcode' });
const reelsJobRegion = defineString('REELS_JOB_REGION', { default: 'us-central1' });
const reelsBucket = defineString('REELS_BUCKET', { default: 'mpepe-2b4bd-reels' });
// 'off' stops new conversions without a redeploy of the app.
const reelsHlsMode = defineString('REELS_HLS_MODE', { default: 'on' });

const OPTS = { memory: '256MiB' as const, timeoutSeconds: 60, secrets: [] as string[] };

export const reelsHlsOnCreate = onDocumentCreated({ document: 'content/{contentId}', ...OPTS }, async (e) => {
  if (reelsHlsMode.value() === 'off') return;
  const contentId = e.params.contentId;
  const job = planHlsJob(contentId, e.data?.data());
  if (!job) return;
  const ref = getFirestore().doc(`content/${contentId}`);

  // Claim once: duplicate event delivery must not start a second job.
  const claimed = await getFirestore().runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists || snap.get('hls') !== undefined) return false;
    tx.update(ref, { hls: { status: 'processing', startedAt: FieldValue.serverTimestamp() } });
    return true;
  });
  if (!claimed) return;

  try {
    const project = process.env.GCLOUD_PROJECT ?? process.env.GCP_PROJECT;
    const bucket = getStorage().bucket().name;
    const auth = new google.auth.GoogleAuth({ scopes: ['https://www.googleapis.com/auth/cloud-platform'] });
    const run = google.run({ version: 'v2', auth });
    await run.projects.locations.jobs.run({
      name: `projects/${project}/locations/${reelsJobRegion.value()}/jobs/${reelsJobName.value()}`,
      requestBody: {
        overrides: {
          containerOverrides: [{
            env: [
              { name: 'SOURCE_BUCKET', value: bucket },
              { name: 'SOURCE_OBJECT', value: job.sourceObject },
              { name: 'CONTENT_ID', value: contentId },
              { name: 'COVER_MS', value: String(job.coverMs) },
            ],
          }],
        },
      },
    });
    logger.info('Reel HLS job started', { contentId });
  } catch (err) {
    logger.error('Could not start reel HLS job', { contentId, err: String(err) });
    await ref.update({ 'hls.status': 'failed', 'hls.error': 'could_not_start' }).catch(() => undefined);
  }
});

export const reelsHlsOnDelete = onDocumentDeleted({ document: 'content/{contentId}', ...OPTS }, async (e) => {
  const contentId = e.params.contentId;
  if (!SAFE_ID.test(contentId) || e.data?.get('hls') === undefined) return;
  try {
    await getStorage().bucket(reelsBucket.value()).deleteFiles({ prefix: `reels/${contentId}/` });
  } catch (err) {
    logger.warn('Could not delete reel HLS files', { contentId, err: String(err) });
  }
});
