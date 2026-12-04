/**
 * Oneova Pay double-entry ledger.
 *
 *   pay_ledger/{txnId}     one posting: lines that sum to zero per currency.
 *                          The id is the idempotency key: a posting is written
 *                          once, so a retried webhook can't move money twice.
 *   pay_balances/{uid}     a user's balances per currency:
 *                          { KES: { available, pending, locked }, ... }
 *                          Only the server writes either collection.
 *   pay_test_balances/{uid}, pay_test_business_balances/{uid}
 *                          the same, for test money (sandbox, partner test
 *                          keys). Test postings are marked `test: true`, move
 *                          only these balances and are never sent to the
 *                          Postgres ledger (the real books).
 *
 * Firestore transactions need every read before any write, so callers read
 * `ledgerRef(txnId)` first and pass `exists` to `writeLedger`.
 */
import { getFirestore, FieldValue, Transaction } from 'firebase-admin/firestore';
import { LedgerLine, MoneyMode, businessOf, ledgerBalanced, userOf } from './payLogic';
import { ledgerOutbox } from '../ledger/outbox';

const db = () => getFirestore();

export const ledgerRef = (txnId: string) => db().doc(`pay_ledger/${txnId}`);
/** A user's personal balance: real money, or test money in its own document. */
export const balanceRef = (uid: string, mode: MoneyMode) => db().doc(`${mode === 'test' ? 'pay_test_balances' : 'pay_balances'}/${uid}`);
/** A business owner's business balance (shop sales, scan to pay). */
export const businessBalanceRef = (uid: string, mode: MoneyMode) =>
  db().doc(`${mode === 'test' ? 'pay_test_business_balances' : 'pay_business_balances'}/${uid}`);
export const balanceRefOf = (kind: 'personal' | 'business', uid: string, mode: MoneyMode) =>
  (kind === 'business' ? businessBalanceRef(uid, mode) : balanceRef(uid, mode));

/**
 * Writes the posting (when it isn't there yet) and moves user balances.
 * [mode] says which money it is: test postings move only the test balances.
 * Returns false when it already existed (nothing written).
 */
export function writeLedger(
  tx: Transaction,
  txnId: string,
  exists: boolean,
  kind: string,
  lines: LedgerLine[],
  meta: Record<string, unknown>,
  mode: MoneyMode,
): boolean {
  if (exists) return false;
  if (!ledgerBalanced(lines)) throw new Error(`unbalanced ledger posting ${txnId}`);
  const test = mode === 'test';
  tx.set(ledgerRef(txnId), {
    kind,
    lines: lines.map((l) => ({ account: l.account, currency: l.currency, amountMinor: l.amountMinor, bucket: l.bucket ?? null })),
    ...meta,
    test,
    createdAt: FieldValue.serverTimestamp(),
  });
  // Mirror real money to the Postgres ledger (the source of truth) in the same transaction.
  if (!test) {
    ledgerOutbox(tx, `pay_${txnId}`, 'pay_posting', {
      kind, lines: lines.map((l) => ({ account: l.account, currency: l.currency, amountMinor: l.amountMinor, bucket: l.bucket ?? null })),
    });
  }
  for (const l of lines) {
    const uid = userOf(l.account);
    const biz = businessOf(l.account);
    if ((!uid && !biz) || l.amountMinor === 0) continue;
    tx.set(uid ? balanceRef(uid, mode) : businessBalanceRef(biz!, mode), {
      [l.currency]: { [l.bucket ?? 'available']: FieldValue.increment(l.amountMinor) },
      updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
  }
  return true;
}

/** A user's bucket balance from a `pay_balances` snapshot (0 when absent). */
export function bucketOf(data: FirebaseFirestore.DocumentData | undefined, currency: string, bucket: 'available' | 'pending' | 'locked'): number {
  const v = data?.[currency]?.[bucket];
  return typeof v === 'number' && Number.isFinite(v) ? v : 0;
}
