/**
 * Scheduled lives.
 *
 *   lsSchedule({op: 'create', title, description?, category, mode, startAtMs,
 *               coverUrl?, audienceMode, platforms?: ['youtube']})
 *     → { scheduleId, youtube?: { status, watchUrl? } }
 *       Creates the public card, tells followers who have live alerts on, and
 *       creates the scheduled event on YouTube (upcoming on the channel, goes
 *       live by itself when Oneova starts sending video).
 *   lsSchedule({op: 'cancel', scheduleId})   host cancels; reminder people told.
 *   lsSchedule({op: 'started', scheduleId, streamId})
 *       host went live for it: card flips to live, everyone who tapped
 *       "Remind me" gets "X is live now", lsBroadcast adds the YouTube ingest.
 *   lsScheduleTick (every 5 min): "starts in 15 min" reminders, "time to go
 *       live" for the host, missed after 2 h, done when the live ended.
 *   lsScheduleReminderCount: keeps reminderCount on the card.
 *
 * Other platforms (Facebook, TikTok, Twitch, Instagram, Kick, RTMP) have no
 * public scheduling API for this; they restream from Live destinations the
 * moment the host goes live.
 */
import { google } from 'googleapis';
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { FieldValue, Timestamp, WriteBatch } from 'firebase-admin/firestore';
import * as logger from 'firebase-functions/logger';
import { db, requireString, requireUid } from './shared';
import { Paths } from './contracts';
import { googleAuthForService } from '../googleLink';
import {
  MAX_UPCOMING_PER_HOST,
  ScheduleError,
  ScheduleInput,
  ScheduleStatus,
  parseScheduleInput,
  startsInLabel,
  tickAction,
  toMs,
  youtubePrivacy,
} from './schedule_logic';

const SCHEDULES = 'live_schedules';
const PRIVATE = 'live_schedules_private';
const FOLLOWER_FANOUT_MAX = 2000;

const schedRef = (id: string) => db().collection(SCHEDULES).doc(id);
const privRef = (id: string) => db().collection(PRIVATE).doc(id);

interface YoutubeResult {
  status: 'scheduled' | 'failed' | 'notLinked';
  watchUrl?: string;
  error?: string;
}

/** Creates a scheduled YouTube broadcast + stream and binds them. */
async function scheduleOnYoutube(
  uid: string,
  scheduleId: string,
  input: ScheduleInput,
): Promise<YoutubeResult> {
  const g = await googleAuthForService(uid, 'youtube').catch(() => null);
  if (!g) return { status: 'notLinked', error: 'Turn on YouTube in Profile → Google services.' };
  const yt = google.youtube({ version: 'v3', auth: g.auth });
  try {
    const b = await yt.liveBroadcasts.insert({
      part: ['snippet', 'status', 'contentDetails'],
      requestBody: {
        snippet: {
          title: input.title.slice(0, 100),
          description: input.description || 'Live on Oneova',
          scheduledStartTime: new Date(input.startAtMs).toISOString(),
        },
        status: { privacyStatus: youtubePrivacy(input.audienceMode), selfDeclaredMadeForKids: false },
        contentDetails: { enableAutoStart: true, enableAutoStop: true, latencyPreference: 'low' },
      },
    });
    const broadcastId = b.data.id;
    if (!broadcastId) throw new Error('no broadcast id');
    const s = await yt.liveStreams.insert({
      part: ['snippet', 'cdn', 'contentDetails'],
      requestBody: {
        snippet: { title: `Oneova ${scheduleId}` },
        cdn: { ingestionType: 'rtmp', resolution: 'variable', frameRate: 'variable' },
        contentDetails: { isReusable: false },
      },
    });
    const ingest = s.data.cdn?.ingestionInfo;
    if (!s.data.id || !ingest?.ingestionAddress || !ingest.streamName) throw new Error('no ingest address');
    await yt.liveBroadcasts.bind({ id: broadcastId, part: ['id', 'contentDetails'], streamId: s.data.id });
    await privRef(scheduleId).set(
      {
        hostId: uid,
        youtube: {
          broadcastId,
          streamId: s.data.id,
          ingestUrl: `${ingest.ingestionAddress}/${ingest.streamName}`,
          googleSub: g.sub,
        },
        updatedAt: FieldValue.serverTimestamp(),
      },
      { merge: true },
    );
    return { status: 'scheduled', watchUrl: `https://www.youtube.com/watch?v=${broadcastId}` };
  } catch (e) {
    const msg = String((e as { message?: string }).message ?? e);
    logger.warn('[lsSchedule] youtube schedule failed', { scheduleId, error: msg });
    const friendly = /liveStreamingNotEnabled|not enabled for live/i.test(msg)
      ? 'Live streaming is not turned on for this YouTube channel yet (YouTube Studio → Go live).'
      : /insufficient|scope|permission/i.test(msg)
        ? 'Reconnect YouTube in Profile → Google services to allow live events.'
        : 'YouTube did not accept the event. Your Oneova live is still scheduled.';
    return { status: 'failed', error: friendly };
  }
}

async function removeFromYoutube(scheduleId: string): Promise<void> {
  const p = await privRef(scheduleId).get();
  const broadcastId = p.get('youtube.broadcastId') as string | undefined;
  const hostId = p.get('hostId') as string | undefined;
  if (!broadcastId || !hostId) return;
  try {
    const g = await googleAuthForService(hostId, 'youtube');
    if (g) await google.youtube({ version: 'v3', auth: g.auth }).liveBroadcasts.delete({ id: broadcastId });
  } catch (e) {
    logger.warn('[lsSchedule] youtube delete failed', { scheduleId, error: String(e) });
  }
  await privRef(scheduleId).delete().catch(() => undefined);
}

/** RTMP URL of the YouTube event bound to this schedule, if any (for lsBroadcast). */
export async function scheduledIngestUrls(scheduleId: string | undefined | null): Promise<string[]> {
  if (!scheduleId) return [];
  const p = await privRef(scheduleId).get();
  const url = p.get('youtube.ingestUrl') as string | undefined;
  return url ? [url] : [];
}

type Note = { title: string; body: string; deepLink: string; category: string; image?: string | null };

/** One notification per person, idempotent per [key] (doc id). */
export async function notifyMany(uids: string[], key: string, actorId: string, note: Note): Promise<number> {
  let batch: WriteBatch = db().batch();
  let n = 0;
  let sent = 0;
  for (const uid of new Set(uids)) {
    if (!uid || (uid === actorId && note.category !== 'liveHost')) continue;
    batch.set(
      db().collection('notifications').doc(`${key}_${uid}`.slice(0, 1400)),
      {
        userId: uid,
        actorId,
        category: note.category,
        priority: 'high',
        title: note.title,
        body: note.body,
        deepLink: note.deepLink,
        payload: { route: note.deepLink, ...(note.image ? { thumbnailUrl: note.image } : {}) },
        isRead: false,
        createdAt: FieldValue.serverTimestamp(),
      },
      { merge: false },
    );
    n++;
    sent++;
    if (n === 400) {
      await batch.commit();
      batch = db().batch();
      n = 0;
    }
  }
  if (n) await batch.commit();
  return sent;
}

async function reminderUids(scheduleId: string): Promise<string[]> {
  const q = await schedRef(scheduleId).collection('reminders').limit(5000).get();
  return q.docs.map((d) => d.id);
}

async function liveAlertFollowers(hostId: string): Promise<string[]> {
  const q = await db()
    .collection('relationships')
    .where('followingId', '==', hostId)
    .where('status', '==', 'accepted')
    .limit(FOLLOWER_FANOUT_MAX)
    .get();
  return q.docs.filter((d) => d.get('alertLive') !== false).map((d) => d.get('followerId') as string);
}

function when(startAtMs: number): string {
  // Plain UTC label; the app shows the viewer's local time on the card.
  return new Date(startAtMs).toUTCString().replace(/:00 GMT$/, ' UTC');
}

export const lsSchedule = onCall({ timeoutSeconds: 60 }, async (req) => {
  const uid = requireUid(req);
  const data = (req.data && typeof req.data === 'object' ? req.data : {}) as Record<string, unknown>;
  const op = data.op;

  if (op === 'create') {
    let input: ScheduleInput;
    try {
      input = parseScheduleInput(data, Date.now());
    } catch (e) {
      if (e instanceof ScheduleError) throw new HttpsError('invalid-argument', e.message);
      throw e;
    }
    const upcoming = await db().collection(SCHEDULES).where('hostId', '==', uid).where('status', '==', 'upcoming').get();
    if (upcoming.size >= MAX_UPCOMING_PER_HOST) {
      throw new HttpsError('resource-exhausted', `You can have up to ${MAX_UPCOMING_PER_HOST} upcoming lives.`);
    }
    const user = await db().collection('users').doc(uid).get();
    const hostName = String(user.get('displayName') || user.get('username') || 'A creator').slice(0, 80);
    const hostAvatarUrl = String(user.get('photoUrl') || user.get('avatarUrl') || user.get('profileImageUrl') || '');
    const ref = db().collection(SCHEDULES).doc();
    await ref.set({
      id: ref.id,
      hostId: uid,
      hostName,
      hostAvatarUrl,
      title: input.title,
      description: input.description,
      category: input.category,
      mode: input.mode,
      coverUrl: input.coverUrl,
      audienceMode: input.audienceMode,
      startAt: Timestamp.fromMillis(input.startAtMs),
      status: 'upcoming' as ScheduleStatus,
      reminderCount: 0,
      platforms: {},
      createdAt: FieldValue.serverTimestamp(),
    });

    let youtube: YoutubeResult | undefined;
    if (input.platforms.includes('youtube')) {
      youtube = await scheduleOnYoutube(uid, ref.id, input);
      await ref.set({ platforms: { youtube: { status: youtube.status, watchUrl: youtube.watchUrl ?? null, error: youtube.error ?? null } } }, { merge: true });
    }

    // Followers with live alerts on hear about it once, now.
    const followers = await liveAlertFollowers(uid);
    await notifyMany(followers, `livesched_${ref.id}`, uid, {
      category: 'liveScheduled',
      title: `${hostName} scheduled a live`,
      body: `${input.title} · ${when(input.startAtMs)}. Tap to get a reminder.`,
      deepLink: `/live/schedule/${ref.id}`,
      image: input.coverUrl ?? (hostAvatarUrl || null),
    }).catch((e) => logger.warn('[lsSchedule] follower fan-out failed', { error: String(e) }));

    return { scheduleId: ref.id, youtube: youtube ? { status: youtube.status, watchUrl: youtube.watchUrl ?? null, error: youtube.error ?? null } : null };
  }

  const scheduleId = requireString(data.scheduleId, 'scheduleId', 128);
  const snap = await schedRef(scheduleId).get();
  if (!snap.exists || snap.get('hostId') !== uid) throw new HttpsError('not-found', 'This scheduled live was not found.');
  const title = String(snap.get('title') ?? 'Live');
  const hostName = String(snap.get('hostName') ?? 'A creator');

  if (op === 'cancel') {
    if (snap.get('status') !== 'upcoming') return { ok: true };
    await snap.ref.set({ status: 'cancelled', cancelledAt: FieldValue.serverTimestamp() }, { merge: true });
    await removeFromYoutube(scheduleId);
    await notifyMany(await reminderUids(scheduleId), `livesched_cancel_${scheduleId}`, uid, {
      category: 'liveScheduled',
      title: `${hostName} cancelled a live`,
      body: `“${title}” won't happen as planned.`,
      deepLink: `/profile/${uid}`,
    });
    return { ok: true };
  }

  if (op === 'started') {
    const streamId = requireString(data.streamId, 'streamId', 128);
    const stream = await db().doc(`${Paths.streams}/${streamId}`).get();
    if (!stream.exists || stream.get('hostId') !== uid) throw new HttpsError('not-found', 'This live was not found.');
    const status = snap.get('status') as ScheduleStatus;
    if (status !== 'upcoming' && status !== 'missed') return { ok: true };
    await snap.ref.set({ status: 'live', streamId, startedAt: FieldValue.serverTimestamp() }, { merge: true });
    await stream.ref.set({ scheduleId }, { merge: true });
    await notifyMany(await reminderUids(scheduleId), `livesched_live_${scheduleId}`, uid, {
      category: 'live',
      title: `${hostName} is live now`,
      body: title,
      deepLink: `/live/viewer/${streamId}`,
      image: (snap.get('coverUrl') as string | null) ?? null,
    });
    return { ok: true };
  }

  throw new HttpsError('invalid-argument', 'op must be create, cancel or started.');
});

export const lsScheduleTick = onSchedule({ schedule: 'every 5 minutes', timeoutSeconds: 300 }, async () => {
  const now = Date.now();
  const soon = await db()
    .collection(SCHEDULES)
    .where('status', '==', 'upcoming')
    .where('startAt', '<=', Timestamp.fromMillis(now + 16 * 60_000))
    .orderBy('startAt')
    .limit(300)
    .get();
  for (const d of soon.docs) {
    const startAtMs = toMs(d.get('startAt')) ?? now;
    const action = tickAction(
      { status: 'upcoming', startAtMs, reminded: !!d.get('remindedAt'), startNoticeSent: !!d.get('startNoticeAt') },
      now,
    );
    const id = d.id;
    const hostId = String(d.get('hostId'));
    const hostName = String(d.get('hostName') ?? 'A creator');
    const title = String(d.get('title') ?? 'Live');
    try {
      if (action === 'remind') {
        await d.ref.set({ remindedAt: FieldValue.serverTimestamp() }, { merge: true });
        await notifyMany(await reminderUids(id), `livesched_soon_${id}`, hostId, {
          category: 'liveScheduled',
          title: `${hostName} goes live ${startsInLabel(startAtMs, now)}`,
          body: title,
          deepLink: `/live/schedule/${id}`,
          image: (d.get('coverUrl') as string | null) ?? null,
        });
        await notifyMany([hostId], `livesched_hostsoon_${id}`, hostId, {
          category: 'liveHost',
          title: `Your live starts ${startsInLabel(startAtMs, now)}`,
          body: `${title} · ${d.get('reminderCount') ?? 0} people want a reminder. Tap to get ready.`,
          deepLink: `/live/setup?schedule=${id}`,
        });
      } else if (action === 'startNow') {
        await d.ref.set({ startNoticeAt: FieldValue.serverTimestamp() }, { merge: true });
        await notifyMany([hostId], `livesched_hostnow_${id}`, hostId, {
          category: 'liveHost',
          title: 'Time to go live',
          body: `${title} · your viewers are waiting.`,
          deepLink: `/live/setup?schedule=${id}`,
        });
      } else if (action === 'missed') {
        await d.ref.set({ status: 'missed' }, { merge: true });
        await removeFromYoutube(id);
      }
    } catch (e) {
      logger.warn('[lsScheduleTick] schedule failed', { id, error: String(e) });
    }
  }

  // Live → done once the stream ended.
  const live = await db().collection(SCHEDULES).where('status', '==', 'live').limit(200).get();
  for (const d of live.docs) {
    const streamId = d.get('streamId') as string | undefined;
    if (!streamId) continue;
    const s = await db().doc(`${Paths.streams}/${streamId}`).get();
    const st = s.get('status');
    if (!s.exists || st === 'ended' || st === 'abandoned') {
      await d.ref.set({ status: 'done', endedAt: FieldValue.serverTimestamp() }, { merge: true });
      await privRef(d.id).delete().catch(() => undefined);
    }
  }
});

export const lsScheduleReminderCount = onDocumentWritten(`${SCHEDULES}/{id}/reminders/{uid}`, async (event) => {
  const before = event.data?.before.exists ?? false;
  const after = event.data?.after.exists ?? false;
  if (before === after) return;
  await schedRef(event.params.id)
    .set({ reminderCount: FieldValue.increment(after ? 1 : -1) }, { merge: true })
    .catch(() => undefined);
});
