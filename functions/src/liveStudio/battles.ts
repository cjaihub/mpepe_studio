/**
 * LIVE STUDIO v2 — gift battles. Two hosts who are both live compete for
 * gifts for 5 minutes; gifts to each host add to their side's score
 * (lsGift). `live_battles/{id}` is readable by signed-in users, written only
 * here.
 *
 * `lsBattle({op})`:
 *  - invite  {streamId, opponentStreamId}  → status `invited` (60 s to answer)
 *  - accept  {battleId}                     → status `on`, 5-minute clock
 *  - decline {battleId} / cancel {battleId}
 *  - finish  {battleId}                     → after the clock: winner, `done`
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { FieldValue } from 'firebase-admin/firestore';
import { Paths } from './contracts';
import { db, rateLimit, requireString, requireUid } from './shared';
import { BATTLE_INVITE_MS, BATTLE_MS, BattleSide, battleWinner } from './gift_logic';
import { notifyMany } from './schedule';

const battles = () => db().collection('live_battles');

async function liveSide(streamId: string): Promise<BattleSide & { battleId?: string }> {
  const s = await db().doc(`${Paths.streams}/${streamId}`).get();
  if (!s.exists || s.get('status') !== 'live') throw new HttpsError('failed-precondition', 'That live is not on air.');
  return {
    uid: s.get('hostId') as string,
    streamId,
    name: (s.get('hostDisplayName') as string) || 'Host',
    avatarUrl: (s.get('hostAvatarUrl') as string) || '',
    score: 0,
    battleId: (s.get('battleId') as string | undefined) || undefined,
  };
}

async function busy(battleId: string | undefined): Promise<boolean> {
  if (!battleId) return false;
  const b = await battles().doc(battleId).get();
  if (!b.exists) return false;
  const st = b.get('status');
  return (st === 'on' && Date.now() < Number(b.get('endsAtMs') ?? 0)) ||
    (st === 'invited' && Date.now() < Number(b.get('inviteEndsAtMs') ?? 0));
}

function clearStreams(tx: FirebaseFirestore.Transaction, d: FirebaseFirestore.DocumentData, id: string) {
  for (const side of [d.a, d.b] as BattleSide[]) {
    if (side?.streamId) {
      tx.set(db().doc(`${Paths.streams}/${side.streamId}`), { battleId: FieldValue.delete() }, { merge: true });
    }
  }
  void id;
}

export const lsBattle = onCall(async (req) => {
  const uid = requireUid(req);
  const data = (req.data && typeof req.data === 'object' ? req.data : {}) as Record<string, unknown>;
  const op = data.op;
  const now = Date.now();

  if (op === 'invite') {
    const streamId = requireString(data.streamId, 'streamId', 128);
    const opponentStreamId = requireString(data.opponentStreamId, 'opponentStreamId', 128);
    if (streamId === opponentStreamId) throw new HttpsError('invalid-argument', 'Pick another live.');
    const [a, b] = await Promise.all([liveSide(streamId), liveSide(opponentStreamId)]);
    if (a.uid !== uid) throw new HttpsError('permission-denied', 'Only the host can start a battle.');
    if (b.uid === uid) throw new HttpsError('invalid-argument', 'Pick another host.');
    await rateLimit(streamId, uid, 'battle', 4, 60_000);
    if (await busy(a.battleId)) throw new HttpsError('failed-precondition', 'You are already in a battle.');
    if (await busy(b.battleId)) throw new HttpsError('failed-precondition', `${b.name} is already in a battle.`);
    const ref = battles().doc();
    const strip = ({ battleId: _x, ...s }: BattleSide & { battleId?: string }) => s;
    await ref.set({
      a: strip(a), b: strip(b), players: [a.uid, b.uid], status: 'invited',
      invitedAtMs: now, inviteEndsAtMs: now + BATTLE_INVITE_MS, durationMs: BATTLE_MS, createdAt: FieldValue.serverTimestamp(),
    });
    await Promise.all([
      db().doc(`${Paths.streams}/${streamId}`).set({ battleId: ref.id }, { merge: true }),
      db().doc(`${Paths.streams}/${opponentStreamId}`).set({ battleId: ref.id }, { merge: true }),
    ]);
    await notifyMany([b.uid], `battle_${ref.id}`, uid, {
      category: 'liveHost',
      title: `${a.name} challenged you to a gift battle`,
      body: 'Accept within a minute in your live.',
      deepLink: `/live/viewer/${opponentStreamId}`,
    }).catch(() => undefined);
    return { ok: true, battleId: ref.id };
  }

  const battleId = requireString(data.battleId, 'battleId', 128);
  const ref = battles().doc(battleId);
  return db().runTransaction(async (tx) => {
    const snap = await tx.get(ref);
    if (!snap.exists) throw new HttpsError('not-found', 'This battle no longer exists.');
    const d = snap.data()!;
    const status = d.status as string;
    if (op === 'accept') {
      if (d.b?.uid !== uid) throw new HttpsError('permission-denied', 'Only the invited host can accept.');
      if (status !== 'invited' || now > Number(d.inviteEndsAtMs ?? 0)) throw new HttpsError('failed-precondition', 'This invite has expired.');
      tx.update(ref, { status: 'on', startedAtMs: now, endsAtMs: now + BATTLE_MS });
      return { ok: true, endsAtMs: now + BATTLE_MS };
    }
    if (op === 'decline' || op === 'cancel') {
      if (!(d.players as string[]).includes(uid)) throw new HttpsError('permission-denied', 'Not your battle.');
      if (status !== 'invited' && status !== 'on') return { ok: true };
      tx.update(ref, { status: op === 'decline' ? 'declined' : 'cancelled', endedAtMs: now });
      clearStreams(tx, d, battleId);
      return { ok: true };
    }
    if (op === 'finish') {
      if (status === 'done') return { ok: true, winner: d.winner ?? null };
      if (status === 'invited' && now > Number(d.inviteEndsAtMs ?? 0)) {
        tx.update(ref, { status: 'cancelled', endedAtMs: now });
        clearStreams(tx, d, battleId);
        return { ok: true, winner: null };
      }
      if (status !== 'on') return { ok: true, winner: null };
      if (now < Number(d.endsAtMs ?? 0)) throw new HttpsError('failed-precondition', 'The battle is still on.');
      const winner = battleWinner(d.a as BattleSide, d.b as BattleSide);
      tx.update(ref, { status: 'done', winner, endedAtMs: now });
      clearStreams(tx, d, battleId);
      return { ok: true, winner };
    }
    throw new HttpsError('invalid-argument', 'Unknown battle action.');
  });
});
