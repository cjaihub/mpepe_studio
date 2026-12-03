/**
 * Admin tool for test money (admins only; the admin page at
 * oneova.site/admin calls it). Real money is never touched here.
 *
 *   payTestMoneyTool({ action: 'report' })
 *       how many accounts hold money in the real and the test balances, and
 *       which countries are on real money. Reads only.
 *   payTestMoneyTool({ action: 'move_old', confirm: 'MOVE' })
 *       one time, before any country is on real money: every amount in the
 *       real balances (all test money so far, from the sandbox) moves to the
 *       matching test balance. Refused once any country is on real money.
 *   payTestMoneyTool({ action: 'close', confirm: 'CLOSE' })
 *       empties every test balance (available and pending; money held for a
 *       withdrawal still in progress stays), so testers start again from zero.
 *
 * Each account is moved in its own transaction with a ledger record whose id
 * makes a retry harmless.
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import * as logger from 'firebase-functions/logger';
import { getFirestore, FieldValue } from 'firebase-admin/firestore';
import { requireAdmin } from '../guard/protect';
import { balanceEntries, emptyBalanceLines, ledgerBalanced } from './payLogic';
import { balanceRef, businessBalanceRef, ledgerRef, writeLedger } from './ledger';
import { payRuntime } from './payConfig';

const db = () => getFirestore();
const KINDS = [
  { kind: 'personal' as const, real: 'pay_balances', test: 'pay_test_balances', prefix: 'user' },
  { kind: 'business' as const, real: 'pay_business_balances', test: 'pay_test_business_balances', prefix: 'biz' },
];
const MAX_ACCOUNTS = 2000;

async function report() {
  const out: Record<string, { accounts: number; withMoney: number }> = {};
  for (const k of KINDS) {
    for (const col of [k.real, k.test]) {
      const snap = await db().collection(col).limit(MAX_ACCOUNTS).get();
      out[col] = { accounts: snap.size, withMoney: snap.docs.filter((d) => balanceEntries(d.data()).length > 0).length };
    }
  }
  return out;
}

/** Moves one account's old balance (real documents) into its test balance. */
async function moveOld(k: typeof KINDS[number], uid: string): Promise<boolean> {
  const txnId = `oldtest_${k.kind}_${uid}`;
  return db().runTransaction(async (tx) => {
    const realRef = k.kind === 'business' ? businessBalanceRef(uid, 'real') : balanceRef(uid, 'real');
    const testRef = k.kind === 'business' ? businessBalanceRef(uid, 'test') : balanceRef(uid, 'test');
    const [real, posted] = await Promise.all([tx.get(realRef), tx.get(ledgerRef(txnId))]);
    const entries = balanceEntries(real.data());
    if (posted.exists || !entries.length) return false;
    const account = `${k.prefix}:${uid}`;
    // Out of the real balance and into the test one: two sides of one record.
    const lines = [
      ...entries.map((e) => ({ account, currency: e.currency, amountMinor: -e.amountMinor, bucket: e.bucket })),
      ...entries.map((e) => ({ account: `test:${account}`, currency: e.currency, amountMinor: e.amountMinor, bucket: e.bucket })),
    ];
    if (!ledgerBalanced(lines)) throw new Error(`unbalanced move ${txnId}`);
    const realSide: Record<string, Record<string, FirebaseFirestore.FieldValue>> = {};
    const testSide: Record<string, Record<string, FirebaseFirestore.FieldValue>> = {};
    for (const e of entries) {
      (realSide[e.currency] ??= {})[e.bucket] = FieldValue.increment(-e.amountMinor);
      (testSide[e.currency] ??= {})[e.bucket] = FieldValue.increment(e.amountMinor);
    }
    tx.set(realRef, { ...realSide, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    tx.set(testRef, { ...testSide, updatedAt: FieldValue.serverTimestamp() }, { merge: true });
    tx.set(ledgerRef(txnId), {
      kind: 'old_money_to_test', test: true, uid, balance: k.kind,
      lines,
      note: 'Balances from before test money was kept apart: all sandbox money.',
      createdAt: FieldValue.serverTimestamp(),
    });
    return true;
  });
}

/** Empties one account's test balance (available and pending only). */
async function closeTest(k: typeof KINDS[number], uid: string, day: string): Promise<boolean> {
  const txnId = `testclose_${day}_${k.kind}_${uid}`;
  return db().runTransaction(async (tx) => {
    const ref = k.kind === 'business' ? businessBalanceRef(uid, 'test') : balanceRef(uid, 'test');
    const [bal, posted] = await Promise.all([tx.get(ref), tx.get(ledgerRef(txnId))]);
    const entries = balanceEntries(bal.data(), ['available', 'pending']);
    if (posted.exists || !entries.length) return false;
    writeLedger(tx, txnId, false, 'test_money_closed', emptyBalanceLines(`${k.prefix}:${uid}`, entries, 'test:closed'), { uid, balance: k.kind }, 'test');
    return true;
  });
}

export const payTestMoneyTool = onCall({ timeoutSeconds: 540 }, async (req) => {
  const admin = await requireAdmin(req);
  const action = String(req.data?.action ?? 'report');
  const rt = await payRuntime();
  const liveCountries = rt.cfg.liveCountries ?? [];
  if (action === 'report') return { liveCountries, balances: await report() };

  if (action === 'move_old') {
    if (req.data?.confirm !== 'MOVE') throw new HttpsError('invalid-argument', 'Send confirm: "MOVE" to move the old balances.');
    if (liveCountries.length) {
      throw new HttpsError('failed-precondition', `Real money is already on in ${liveCountries.join(', ')}, so old balances can't be treated as test money any more.`);
    }
    let moved = 0;
    for (const k of KINDS) {
      const snap = await db().collection(k.real).limit(MAX_ACCOUNTS).get();
      for (const d of snap.docs) if (await moveOld(k, d.id)) moved++;
    }
    logger.info('old balances moved to test money', { by: admin, moved });
    return { moved };
  }

  if (action === 'close') {
    if (req.data?.confirm !== 'CLOSE') throw new HttpsError('invalid-argument', 'Send confirm: "CLOSE" to empty the test balances.');
    const day = new Date().toISOString().slice(0, 10);
    let closed = 0;
    for (const k of KINDS) {
      const snap = await db().collection(k.test).limit(MAX_ACCOUNTS).get();
      for (const d of snap.docs) if (await closeTest(k, d.id, day)) closed++;
    }
    logger.info('test balances closed', { by: admin, closed });
    return { closed };
  }
  throw new HttpsError('invalid-argument', 'Unknown action.');
});
