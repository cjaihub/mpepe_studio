/**
 * Admin team and audit log for oneova.site/admin.
 *
 *   staff/{uid}  { roles: ['money'|'moderation'|'support'], name, email, addedBy, updatedAt }
 *                Owners are the existing admins (users/{uid}.role == 'admin' or the admin
 *                claim) and can do everything. Staff roles open only their own pages, and
 *                Firestore rules check them too (hasStaffRole in firestore.rules).
 *
 *   adminStaffList     owners: everyone with a role
 *   adminSetStaff      owners: give or take roles (by email or phone), logged
 *   adminMyAccess      anyone signed in: am I an owner, which roles do I have
 *   adminAuditList     owners: the latest admin actions, newest first
 *   auditAppConfig     every change to app_config/* (prices, lists) goes to admin_audit
 */
import { onCall, HttpsError } from 'firebase-functions/v2/https';
import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { getFirestore, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { getAuth } from 'firebase-admin/auth';
import { isAdmin, requireAdmin } from '../guard/protect';

const db = () => getFirestore();
export const STAFF_ROLES = ['money', 'moderation', 'support'] as const;

/** Keeps only known roles, once each, in a fixed order. */
export function cleanRoles(raw: unknown): string[] {
  const set = new Set(Array.isArray(raw) ? raw.map(String) : []);
  return STAFF_ROLES.filter((r) => set.has(r));
}

async function audit(actorUid: string, action: string, targetId: string, details: Record<string, unknown>) {
  await db().collection('admin_audit').add({ actorUid, action, targetType: action.split('.')[0], targetId, details, via: 'dashboard', at: FieldValue.serverTimestamp() });
}

export const adminMyAccess = onCall(async (req) => {
  const uid = req.auth?.uid;
  if (!uid) throw new HttpsError('unauthenticated', 'Sign in first.');
  const owner = await isAdmin(uid, req.auth?.token as Record<string, unknown>);
  const staff = await db().doc(`staff/${uid}`).get();
  return { owner, roles: owner ? [...STAFF_ROLES] : cleanRoles(staff.get('roles')) };
});

export const adminStaffList = onCall(async (req) => {
  await requireAdmin(req);
  const snap = await db().collection('staff').limit(200).get();
  return {
    roles: STAFF_ROLES,
    staff: snap.docs.map((d) => ({
      uid: d.id, name: d.get('name') ?? '', contact: d.get('email') ?? d.get('phone') ?? '', roles: cleanRoles(d.get('roles')),
      updatedAtMs: (d.get('updatedAt') as Timestamp | undefined)?.toMillis() ?? null,
    })).filter((s) => s.roles.length),
  };
});

export const adminSetStaff = onCall(async (req) => {
  const actor = await requireAdmin(req);
  const who = String(req.data?.who ?? '').trim();
  const roles = cleanRoles(req.data?.roles);
  if (!who) throw new HttpsError('invalid-argument', 'Enter their email or phone number.');
  let user;
  try {
    user = who.includes('@') ? await getAuth().getUserByEmail(who.toLowerCase())
      : /^[0-9a-zA-Z]{20,40}$/.test(who) ? await getAuth().getUser(who)
        : await getAuth().getUserByPhoneNumber(who.replace(/\s+/g, ''));
  } catch {
    throw new HttpsError('not-found', 'No Oneova account uses that. They need to sign up in the app first.');
  }
  const ref = db().doc(`staff/${user.uid}`);
  const before = cleanRoles((await ref.get()).get('roles'));
  if (roles.length) {
    await ref.set({
      roles, name: user.displayName ?? '', email: user.email ?? null, phone: user.phoneNumber ?? null,
      addedBy: actor, updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
  } else {
    await ref.delete();
  }
  await audit(actor, 'staff.roles', user.uid, { before, after: roles });
  return { uid: user.uid, roles };
});

export const adminAuditList = onCall(async (req) => {
  await requireAdmin(req);
  const snap = await db().collection('admin_audit').orderBy('at', 'desc').limit(Math.min(200, Math.max(10, Number(req.data?.limit) || 100))).get();
  const actors = [...new Set(snap.docs.map((d) => String(d.get('actorUid') ?? '')).filter(Boolean))];
  const names: Record<string, string> = {};
  await Promise.all(actors.map(async (u) => {
    const s = await db().doc(`users/${u}`).get();
    names[u] = String(s.get('displayName') ?? s.get('username') ?? u);
  }));
  return {
    entries: snap.docs.map((d) => ({
      id: d.id,
      atMs: (d.get('at') as Timestamp | undefined)?.toMillis() ?? null,
      actor: names[String(d.get('actorUid'))] ?? String(d.get('actorUid') ?? ''),
      action: String(d.get('action') ?? ''),
      targetId: String(d.get('targetId') ?? ''),
      reason: d.get('reason') ?? null,
      details: JSON.stringify(d.get('details') ?? {}).slice(0, 400),
    })),
  };
});

/** Changes to app_config (prices, lists, switches) are logged with who saved them. */
export const auditAppConfig = onDocumentWritten('app_config/{docId}', async (event) => {
  const after = event.data?.after?.data();
  const before = event.data?.before?.data();
  const changed = Object.keys({ ...(before ?? {}), ...(after ?? {}) })
    .filter((k) => k !== 'updatedAt' && JSON.stringify(before?.[k]) !== JSON.stringify(after?.[k]));
  if (!changed.length) return;
  await db().collection('admin_audit').add({
    actorUid: String(after?.updatedBy ?? before?.updatedBy ?? ''), action: `config.${after ? 'save' : 'delete'}`, targetType: 'config',
    targetId: event.params.docId, details: { changed }, via: 'dashboard', at: FieldValue.serverTimestamp(),
  });
});
